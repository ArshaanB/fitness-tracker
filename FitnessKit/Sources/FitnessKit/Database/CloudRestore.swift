import Foundation
import GRDB

/// Reads an account's cloud tables one page at a time. The app backs this with
/// Supabase; tests use an in-memory stand-in.
public protocol CloudSource: Sendable {
    /// Rows `from...to` (inclusive) of `table`, in the stable order of `key`,
    /// plus the table's exact total row count.
    func page<T: Codable & Sendable>(of table: String, orderedBy key: String,
                                     from: Int, to: Int) async throws -> CloudPage<T>
}

public struct CloudPage<T: Sendable>: Sendable {
    public let rows: [T]
    public let total: Int

    public init(rows: [T], total: Int) {
        self.rows = rows
        self.total = total
    }
}

public enum CloudRestoreError: Error, Equatable {
    case incomplete(table: String, expected: Int, received: Int)
}

/// The cloud account the local data belongs to; nil = never linked to one.
public enum SyncOwner {
    public static func load(from dbQueue: DatabaseQueue) throws -> String? {
        try dbQueue.read { try String.fetchOne($0, sql: "SELECT userId FROM syncOwner") }
    }

    public static func set(_ userId: String, in dbQueue: DatabaseQueue) throws {
        try dbQueue.write { try set(userId, $0) }
    }

    static func set(_ userId: String, _ db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO syncOwner(id, userId) VALUES(1, ?)", arguments: [userId])
    }
}

/// The server's settings row; it is keyed by account, so it has no local id.
public struct CloudSettings: Codable, Sendable {
    public let weeklyGoal: Int
    public let unit: String

    public init(weeklyGoal: Int, unit: String) {
        self.weeklyGoal = weeklyGoal
        self.unit = unit
    }
}

/// A complete copy of an account's cloud data, held in memory. Downloading and
/// storing are separate steps so that nothing local changes until every row
/// has arrived.
public struct CloudSnapshot: Sendable {
    let exercises: [ExerciseRecord]
    let templates: [TemplateRecord]
    let templateItems: [TemplateItemRecord]
    let workouts: [WorkoutRecord]
    let workoutItems: [WorkoutItemRecord]
    let workoutSets: [WorkoutSetRecord]
    let bodyWeights: [BodyWeightRecord]
    let settings: CloudSettings?

    /// Throws unless every table arrives in full.
    public static func download(from source: some CloudSource) async throws -> CloudSnapshot {
        let settings: [CloudSettings] = try await fetchAll("settings", orderedBy: "userId", from: source)
        return CloudSnapshot(
            exercises: try await fetchAll("exercise", from: source),
            templates: try await fetchAll("template", from: source),
            templateItems: try await fetchAll("templateItem", from: source),
            workouts: try await fetchAll("workout", from: source),
            workoutItems: try await fetchAll("workoutItem", from: source),
            workoutSets: try await fetchAll("workoutSet", from: source),
            bodyWeights: try await fetchAll("bodyWeight", from: source),
            settings: settings.first)
    }

    /// Saves the snapshot and its owner in one transaction: any failure rolls
    /// back to what was there before, outbox included.
    public func store(in dbQueue: DatabaseQueue, replacingLocalData: Bool, owner: String) throws {
        try dbQueue.write { db in
            if replacingLocalData { try AppDatabase.wipeAllData(db) }
            let lastQueued = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM outbox") ?? 0
            for record in exercises { try Self.save(record, db) }
            for record in templates { try record.save(db) }
            for record in templateItems { try record.save(db) }
            for record in workouts { try record.save(db) }
            for record in workoutItems { try record.save(db) }
            for record in workoutSets { try record.save(db) }
            for record in bodyWeights { try record.save(db) }
            if let settings {
                try SettingsRecord(weeklyGoal: settings.weeklyGoal, unit: settings.unit).save(db)
            }
            try SyncOwner.set(owner, db)
            // These writes re-triggered the outbox; the server already has the
            // rows. Local changes queued before them still need their backup.
            try db.execute(sql: "DELETE FROM outbox WHERE seq > ?", arguments: [lastQueued])
            // A backup from an older version still has runs filed under
            // equipment. After the cleanup, so the corrections get backed up.
            try AppDatabase.sortOutTimedKinds(db)
        }
    }

    /// Exercise names are unique, so a kept local exercise with the same name
    /// as a cloud one is folded into it.
    private static func save(_ exercise: ExerciseRecord, _ db: Database) throws {
        let clash = try ExerciseRecord
            .filter(Column("name") == exercise.name && Column("id") != exercise.id)
            .fetchOne(db)
        guard let clash else { return try exercise.save(db) }
        try db.execute(sql: "UPDATE exercise SET name = id WHERE id = ?", arguments: [clash.id])
        try exercise.save(db)
        for table in ["templateItem", "workoutItem"] {
            try db.execute(sql: "UPDATE \(table) SET exerciseId = ? WHERE exerciseId = ?",
                           arguments: [exercise.id, clash.id])
        }
        try clash.delete(db)
    }

    /// Paginates: PostgREST caps un-ranged selects at 1000 rows, which would
    /// silently truncate an 8-year history.
    private static func fetchAll<T: Codable & Sendable>(
        _ table: String, orderedBy key: String = "id", from source: some CloudSource) async throws -> [T] {
        var all: [T] = []
        let pageSize = 1000
        while true {
            let page: CloudPage<T> = try await source.page(of: table, orderedBy: key,
                                                           from: all.count, to: all.count + pageSize - 1)
            all += page.rows
            if all.count == page.total { return all }
            if page.rows.isEmpty || all.count > page.total {
                throw CloudRestoreError.incomplete(table: table, expected: page.total, received: all.count)
            }
        }
    }
}
