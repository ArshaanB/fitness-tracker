import Foundation
import FitnessKit
import GRDB
import Observation
import Supabase

/// Auth + backup sync against Supabase. Offline-first: the app only ever
/// writes locally; SQLite triggers queue every change into `outbox`, and this
/// engine drains it whenever we're signed in and online.
///
/// Account identity: the id of the account this device's data belongs to is
/// stored locally. Signing in as a DIFFERENT account wipes local data and
/// restores that account's cloud data — never uploads one person's history
/// into another person's account. Local data that predates any sign-in gets
/// an explicit user choice (upload it, or replace it with the account's cloud
/// data) instead of a silent guess.
@MainActor
@Observable
final class SyncModel {
    enum Status: Equatable {
        case signedOut
        case idle
        case syncing
        case error(String)
    }

    /// Set after verify() when the app can't safely decide what the local
    /// data means for this account. AuthSheet presents the choice.
    enum PendingDecision {
        /// Device has unowned local data AND the account has cloud data.
        case mergeConflict(localWorkouts: Int)
    }

    private(set) var status: Status = .signedOut
    private(set) var email: String?
    private(set) var pendingDecision: PendingDecision?
    private(set) var lastSyncedAt: Date? =
        UserDefaults.standard.object(forKey: "lastSyncedAt") as? Date

    /// The account id the local database belongs to (nil = never synced).
    private func ownerUserId() throws -> String? {
        try db.flatMap { try SyncOwner.load(from: $0) }
    }

    /// The owner used to live in UserDefaults; carry it over once.
    private func adoptLegacyOwner(in db: DatabaseQueue) {
        let key = "syncOwnerUserId"
        guard let legacy = UserDefaults.standard.string(forKey: key) else { return }
        do {
            if try SyncOwner.load(from: db) == nil { try SyncOwner.set(legacy, in: db) }
            UserDefaults.standard.removeObject(forKey: key)
        } catch {
            // Kept for the next launch.
        }
    }

    private let client = SupabaseClient(supabaseURL: SupabaseConfig.url,
                                        supabaseKey: SupabaseConfig.publishableKey)
    private var db: DatabaseQueue?
    private var pushTask: Task<Void, Never>?
    private var signOutTask: Task<Void, Never>?

    func configure(db: DatabaseQueue) async {
        self.db = db
        adoptLegacyOwner(in: db)
        // currentSession is the locally cached session: no network, so a dead
        // wifi moment at launch can't sign the user out of the UI. Token
        // refresh happens inside the SDK when requests are made.
        if let session = client.auth.currentSession {
            let userId = session.user.id.uuidString
            // An unreadable owner is no reason to sign out; push() checks again.
            guard (try? ownerUserId() == userId) ?? true else {
                // The app was closed before sign-in finished.
                signOut(scope: .local)
                return
            }
            email = session.user.email
            status = .idle
        }
    }

    // MARK: - Auth (email one-time code; no deep links needed)

    func sendCode(to email: String) async throws {
        try await client.auth.signInWithOTP(email: email, shouldCreateUser: true)
    }

    /// Verifies the emailed code, then decides how local and cloud data meet.
    /// Returns true when fully signed in; false when AuthSheet must present
    /// the merge choice first.
    @discardableResult
    func verify(email: String, code: String, appModel: AppModel) async throws -> Bool {
        signOutTask?.cancel()  // gives up on a server that isn't answering
        await signOutTask?.value
        let session = try await client.auth.verifyOTP(email: email, token: code, type: .email)
        self.email = session.user.email
        status = .idle
        let userId = session.user.id.uuidString

        guard let db else { return true }
        do {
            let owner = try ownerUserId()
            if owner == userId {
                // Same account as before: business as usual.
                pushSoon()
                return true
            }
            let localWorkouts = try await db.read { try WorkoutRecord.fetchCount($0) }
            let serverWorkouts = try await serverWorkoutCount(userId: userId)
            try Task.checkCancellation()  // the sheet was closed meanwhile

            switch (owner, localWorkouts) {
            case (.some, _):
                // Different account owns the local data. That data is theirs
                // (already in their cloud if they ever synced); this account
                // gets its own cloud state.
                try await restoreFromCloud(replacingLocalData: true, userId: userId, appModel: appModel)
            case (nil, 0) where serverWorkouts > 0:
                try await restoreFromCloud(replacingLocalData: false, userId: userId, appModel: appModel)
            case (nil, 0):
                try SyncOwner.set(userId, in: db)
                pushSoon()
            case (nil, _) where serverWorkouts == 0:
                // Their own first backup: claim the local data and push it.
                try SyncOwner.set(userId, in: db)
                pushSoon()  // its own task: closing the sheet must not cancel it
            case (nil, let count):
                // Unowned local data AND existing cloud data: only the user
                // knows which one is truth.
                pendingDecision = .mergeConflict(localWorkouts: count)
                return false
            }
        } catch {
            // The phone still holds what it held before. Staying signed in on
            // top of it would mix two accounts' workouts.
            signOut(scope: .local)
            throw RestoreFailure()
        }
        return true
    }

    /// Resolves the merge choice from AuthSheet. Throws with the choice still
    /// pending when the cloud data couldn't be downloaded, so it can be retried.
    func resolveDecision(uploadLocal: Bool, appModel: AppModel) async throws {
        guard let decision = pendingDecision else { return }
        guard let userId = client.auth.currentSession?.user.id.uuidString else {
            signOut(scope: .local)
            throw RestoreFailure()
        }
        if uploadLocal {
            if let db { try SyncOwner.set(userId, in: db) }
            pendingDecision = nil
            pushSoon()
            return
        }
        do {
            try await restoreFromCloud(replacingLocalData: true, userId: userId, appModel: appModel)
        } catch {
            if status == .signedOut {
                // Closing the sheet already signed out.
            } else if client.auth.currentSession == nil || Task.isCancelled {
                // The server ended the session, or the sheet is gone: only a
                // new sign-in can retry.
                signOut(scope: .local)
            } else {
                pendingDecision = decision
                status = .error(friendly(error))
            }
            throw RestoreFailure()
        }
    }

    /// The sheet closed. Without an answer the phone's data has no owner, so
    /// sign-in isn't finished; signing in again asks again.
    func abandonDecision() {
        if pendingDecision != nil { signOut(scope: .local) }
    }

    struct RestoreFailure: LocalizedError {
        var errorDescription: String? {
            "Couldn't load this account's data, so nothing on this phone was changed. Please try again."
        }
    }

    /// `.local` leaves the account's other devices signed in.
    func signOut(scope: SignOutScope = .global) {
        pushTask?.cancel()
        pushTask = nil
        pendingDecision = nil
        email = nil
        status = .signedOut
        // Not awaited, so a slow server doesn't hold up the app. verify() ends
        // it first, or it could remove the session of the next sign-in. The
        // local session goes at once, so a repeat call has nothing left to do.
        if client.auth.currentSession != nil {
            signOutTask = Task { try? await client.auth.signOut(scope: scope) }
        }
        // Local data and its owner marker stay: the same user signing back in
        // continues seamlessly; a different user triggers the wipe path.
    }

    // MARK: - Sync orchestration

    /// Debounced push — safe to call from anywhere, any number of times.
    func pushSoon() {
        guard status != .signedOut, pushTask == nil else { return }
        pushTask = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await push()
            pushTask = nil
        }
    }

    struct OutboxEntry {
        let seq: Int64
        let tbl: String
        let rowId: String
        let op: String
    }

    func push() async {
        guard let db, status != .signedOut, status != .syncing else { return }
        // Never upload data this account doesn't own, e.g. another account's
        // history that is still here because the switch failed to download.
        guard let owner = try? ownerUserId(), owner == client.auth.currentSession?.user.id.uuidString else {
            status = .error("This phone's data isn't linked to this account. Sign out, then sign in again.")
            return
        }
        status = .syncing
        do {
            let entries: [OutboxEntry] = try await db.read { d in
                try Row.fetchAll(d, sql: "SELECT seq, tbl, rowId, op FROM outbox ORDER BY seq").map {
                    OutboxEntry(seq: $0["seq"], tbl: $0["tbl"], rowId: $0["rowId"], op: $0["op"])
                }
            }
            guard !entries.isEmpty else {
                touchSyncDate()
                setStatusIfSignedIn(.idle)
                return
            }
            let maxSeq = entries.map(\.seq).max()!

            // Last op per row wins; a delete supersedes queued upserts.
            var finalOp: [String: OutboxEntry] = [:]
            for entry in entries { finalOp["\(entry.tbl)/\(entry.rowId)"] = entry }
            let ops = Array(finalOp.values)

            // Deletes first (reverse dependency order), so delete-then-recreate
            // under a server unique constraint doesn't collide with the ghost
            // of the deleted row.
            for table in AppDatabase.syncedTables.reversed() {
                let ids = ops.filter { $0.tbl == table && $0.op == "delete" }.map(\.rowId)
                guard !ids.isEmpty else { continue }
                for chunk in ids.chunked(400) {
                    try await client.from(table).delete().in("id", values: chunk).execute()
                }
            }
            for table in AppDatabase.syncedTables {
                let ids = ops.filter { $0.tbl == table && $0.op == "upsert" }.map(\.rowId)
                try await upsert(table: table, ids: ids, db: db)
            }

            try await db.write { try $0.execute(sql: "DELETE FROM outbox WHERE seq <= ?", arguments: [maxSeq]) }
            touchSyncDate()
            setStatusIfSignedIn(.idle)
        } catch {
            setStatusIfSignedIn(.error(friendly(error)))
        }
    }

    /// A sign-out during an in-flight push must stay signed out.
    private func setStatusIfSignedIn(_ new: Status) {
        guard status != .signedOut else { return }
        status = new
    }

    private func upsert(table: String, ids: [String], db: DatabaseQueue) async throws {
        guard !ids.isEmpty else { return }
        switch table {
        case "exercise":
            try await push(ExerciseRecord.self, table, ids, db)
        case "template":
            try await push(TemplateRecord.self, table, ids, db)
        case "templateItem":
            try await push(TemplateItemRecord.self, table, ids, db)
        case "workout":
            // A workout may reference a template deleted before this push ever
            // ran; null the reference rather than trip the server FK.
            var records = try await db.read { d in
                try WorkoutRecord.filter(ids.contains(Column("id"))).fetchAll(d)
            }
            let templateIds = Set(try await db.read { d in
                try String.fetchAll(d, sql: "SELECT id FROM template")
            })
            for i in records.indices where records[i].templateId.map({ !templateIds.contains($0) }) == true {
                records[i].templateId = nil
            }
            for chunk in records.chunked(400) {
                try await client.from(table).upsert(chunk).execute()
            }
        case "workoutItem":
            try await push(WorkoutItemRecord.self, table, ids, db)
        case "workoutSet":
            try await push(WorkoutSetRecord.self, table, ids, db)
        case "bodyWeight":
            try await push(BodyWeightRecord.self, table, ids, db)
        case "settings":
            let settings = try SettingsStore.load(from: db)
            try await client.from("settings")
                .upsert(CloudSettings(weeklyGoal: settings.weeklyGoal, unit: settings.unit))
                .execute()
        default:
            break
        }
    }

    private func push<T: FetchableRecord & PersistableRecord & Codable & Sendable>(
        _ type: T.Type, _ table: String, _ ids: [String], _ db: DatabaseQueue) async throws {
        let records = try await db.read { d in
            try T.filter(ids.contains(Column("id"))).fetchAll(d)
        }
        for chunk in records.chunked(400) {
            try await client.from(table).upsert(chunk).execute()
        }
    }

    // MARK: - Restore

    /// The Authorization header for `userId`'s rows; throws without a valid
    /// session. The SDK would send the request anyway, and row-level security
    /// answers those with empty tables instead of an error.
    private nonisolated static func bearer(_ client: SupabaseClient, userId: String) async throws -> String {
        let session = try await client.auth.session
        guard session.user.id.uuidString == userId else { throw AuthError.sessionMissing }
        return "Bearer \(session.accessToken)"
    }

    private func serverWorkoutCount(userId: String) async throws -> Int {
        let bearer = try await Self.bearer(client, userId: userId)
        guard let count = try await client.from("workout")
            .select("id", head: true, count: .exact)
            .setHeader(name: "Authorization", value: bearer)
            .execute().count else {
            throw URLError(.cannotParseResponse)
        }
        return count
    }

    /// Downloads this account's cloud state in full, and only then touches
    /// local data or its owner. On any failure both stay as they were.
    private func restoreFromCloud(replacingLocalData: Bool, userId: String,
                                  appModel: AppModel) async throws {
        guard let db else { return }
        status = .syncing  // holds off push() meanwhile
        let snapshot = try await CloudSnapshot.download(
            from: SupabaseSource(client: client, userId: userId))
        try Task.checkCancellation()  // the sheet was closed during the download
        pendingDecision = nil  // past this point, closing the sheet changes nothing
        try await Task.detached {
            try snapshot.store(in: db, replacingLocalData: replacingLocalData, owner: userId)
        }.value
        appModel.refresh()
        touchSyncDate()
        setStatusIfSignedIn(.idle)
        pushSoon()  // local rows that were kept still need their backup
    }

    private struct SupabaseSource: CloudSource {
        let client: SupabaseClient
        let userId: String

        func page<T: Codable & Sendable>(of table: String, orderedBy key: String,
                                         from: Int, to: Int) async throws -> CloudPage<T> {
            let bearer = try await SyncModel.bearer(client, userId: userId)
            let response: PostgrestResponse<[T]> = try await client.from(table)
                .select(count: .exact)
                .order(key)
                .range(from: from, to: to)
                .setHeader(name: "Authorization", value: bearer)
                .execute()
            guard let total = response.count else {
                throw URLError(.cannotParseResponse)
            }
            return CloudPage(rows: response.value, total: total)
        }
    }

    private func touchSyncDate() {
        lastSyncedAt = Date()
        UserDefaults.standard.set(lastSyncedAt, forKey: "lastSyncedAt")
    }

    private func friendly(_ error: Error) -> String {
        let text = "\(error)"
        return text.count > 140 ? String(text.prefix(140)) + "…" : text
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
