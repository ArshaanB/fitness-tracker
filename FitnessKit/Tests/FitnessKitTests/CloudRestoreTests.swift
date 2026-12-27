import Foundation
import GRDB
import Testing
@testable import FitnessKit

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

/// In-memory stand-in for an account's cloud tables, with optional faults.
private struct FakeCloud: CloudSource {
    var tables: [String: [any Codable & Sendable]] = [:]
    /// The connection drops on this table once `failAfterRows` were served.
    var failingTable: String?
    var failAfterRows = 0
    /// The server reports this table's real total but serves only some rows.
    var truncatedTable: String?
    /// Server-side cap on rows per response.
    var maxRows = 1000

    func page<T: Codable & Sendable>(of table: String, orderedBy key: String,
                                     from: Int, to: Int) async throws -> CloudPage<T> {
        // The server's settings table has no "id" column to order by.
        #expect(key == (table == "settings" ? "userId" : "id"))
        if table == failingTable, from >= failAfterRows {
            throw URLError(.networkConnectionLost)
        }
        let rows = (tables[table] ?? []).map { $0 as! T }
        let served = table == truncatedTable ? Array(rows.dropLast()) : rows
        let end = min(to + 1, from + maxRows, served.count)
        return CloudPage(rows: from < end ? Array(served[from..<end]) : [], total: rows.count)
    }

    /// One workout with `setCount` sets, and a row in every other table.
    static func account(setCount: Int = 3) -> FakeCloud {
        let exercise = ExerciseRecord(id: "cloud-ex", name: "Bench Press (Barbell)", kind: .barbell)
        let template = TemplateRecord(id: "cloud-t", name: "Push", position: 1)
        let workout = WorkoutRecord(id: "cloud-w", templateId: template.id, name: "Cloud Push",
                                    startedAt: t0, finishedAt: t0.addingTimeInterval(3600))
        let item = WorkoutItemRecord(id: "cloud-i", workoutId: workout.id,
                                     exerciseId: exercise.id, position: 1)
        return FakeCloud(tables: [
            "exercise": [exercise],
            "template": [template],
            "templateItem": [TemplateItemRecord(id: "cloud-ti", templateId: template.id,
                                                exerciseId: exercise.id, position: 1)],
            "workout": [workout],
            "workoutItem": [item],
            "workoutSet": (0..<setCount).map {
                WorkoutSetRecord(id: "cloud-s\($0)", workoutItemId: item.id, position: $0 + 1,
                                 weight: 135, reps: 5, completedAt: t0)
            },
            "bodyWeight": [BodyWeightRecord(id: "cloud-bw", measuredAt: t0, weight: 175)],
            "settings": [CloudSettings(weeklyGoal: 5, unit: "kg")],
        ])
    }
}

/// A phone with its own data in every table and changes waiting in the outbox.
/// Shares an exercise name with the cloud account, under a different id.
private func phoneWithData() throws -> DatabaseQueue {
    let db = try AppDatabase.inMemory()
    try db.write { d in
        try ExerciseRecord(id: "local-ex", name: "Bench Press (Barbell)", kind: .barbell).insert(d)
        try TemplateRecord(id: "local-t", name: "Mine", position: 1).insert(d)
        try TemplateItemRecord(id: "local-ti", templateId: "local-t", exerciseId: "local-ex",
                               position: 1).insert(d)
        try WorkoutRecord(id: "local-w", name: "Local Push", startedAt: t0).insert(d)
        try WorkoutItemRecord(id: "local-i", workoutId: "local-w", exerciseId: "local-ex",
                              position: 1).insert(d)
        try WorkoutSetRecord(id: "local-s", workoutItemId: "local-i", position: 1,
                             weight: 100, reps: 8).insert(d)
        try BodyWeightRecord(id: "local-bw", measuredAt: t0, weight: 180).insert(d)
        try SettingsRecord(weeklyGoal: 4, unit: "lbs").insert(d)
    }
    try SyncOwner.set("previous-user", in: db)
    return db
}

/// Every row of every synced table plus the outbox and the owner.
private func contents(of db: DatabaseQueue) throws -> [String: [Row]] {
    try db.read { d in
        var all: [String: [Row]] = [:]
        for table in AppDatabase.syncedTables + ["outbox", "syncOwner"] {
            all[table] = try Row.fetchAll(d, sql: "SELECT * FROM \(table) ORDER BY 1")
        }
        return all
    }
}

private func restore(_ cloud: FakeCloud, into db: DatabaseQueue, replacing: Bool = true) async throws {
    try await CloudSnapshot.download(from: cloud).store(in: db, replacingLocalData: replacing,
                                                                owner: "cloud-user")
}

@Suite struct CloudRestoreTests {
    /// Backed up by a version that filed runs under equipment.
    @Test func correctsTimedExercisesFromAnOldBackup() async throws {
        let db = try AppDatabase.inMemory()
        var cloud = FakeCloud.account()
        cloud.tables["exercise"]?.append(ExerciseRecord(id: "cloud-run", name: "Running", kind: .bodyweight))
        try await restore(cloud, into: db)
        let kinds = try ExerciseStore.all(from: db).reduce(into: [:]) { $0[$1.id] = $1.exerciseKind }
        #expect(kinds == ["cloud-ex": .barbell, "cloud-run": .cardio])
        #expect(try contents(of: db)["outbox"]?.map { $0["rowId"] as String } == ["cloud-run"])
    }

    @Test func replacesLocalDataWithTheWholeCloudCopy() async throws {
        let db = try phoneWithData()
        // More than two pages, with a server cap below the requested page size.
        var cloud = FakeCloud.account(setCount: 2100)
        cloud.maxRows = 700
        try await restore(cloud, into: db)

        let after = try contents(of: db)
        for table in AppDatabase.syncedTables {
            #expect(after[table]?.count == cloud.tables[table]?.count, "\(table)")
        }
        #expect(after["workout"]?.first?["id"] == "cloud-w")
        #expect(after["settings"]?.first?["weeklyGoal"] == 5)
        #expect(after["outbox"]?.isEmpty == true)
        #expect(try SyncOwner.load(from: db) == "cloud-user")
    }

    @Test(arguments: AppDatabase.syncedTables)
    func droppedConnectionLeavesLocalDataAlone(table: String) async throws {
        let db = try phoneWithData()
        let before = try contents(of: db)
        var cloud = FakeCloud.account()
        cloud.failingTable = table

        await #expect(throws: URLError.self) { try await restore(cloud, into: db) }
        #expect(try contents(of: db) == before)
    }

    @Test func connectionDroppedBetweenPagesLeavesLocalDataAlone() async throws {
        let db = try phoneWithData()
        let before = try contents(of: db)
        var cloud = FakeCloud.account(setCount: 1500)
        cloud.failingTable = "workoutSet"
        cloud.failAfterRows = 1000

        await #expect(throws: URLError.self) { try await restore(cloud, into: db) }
        #expect(try contents(of: db) == before)
    }

    @Test(arguments: AppDatabase.syncedTables)
    func missingRowsLeaveLocalDataAlone(table: String) async throws {
        let db = try phoneWithData()
        let before = try contents(of: db)
        var cloud = FakeCloud.account()
        cloud.truncatedTable = table

        await #expect(throws: CloudRestoreError.self) { try await restore(cloud, into: db) }
        #expect(try contents(of: db) == before)
    }

    /// A set whose workout item is absent fails the save after the wipe has
    /// already run inside the transaction.
    @Test func failureWhileSavingRollsBackTheWipe() async throws {
        let db = try phoneWithData()
        let before = try contents(of: db)
        var cloud = FakeCloud.account()
        cloud.tables["workoutItem"] = []

        await #expect(throws: DatabaseError.self) { try await restore(cloud, into: db) }
        #expect(try contents(of: db) == before)
    }

    /// The phone's template uses an exercise the account also has, under a
    /// different id. It keeps working and still gets backed up.
    @Test func restoreWithoutReplacingKeepsLocalRows() async throws {
        let db = try phoneWithData()
        _ = try await db.write { try WorkoutRecord.deleteAll($0) }
        let queuedBefore = try contents(of: db)["outbox"]
        try await restore(.account(), into: db, replacing: false)

        let after = try contents(of: db)
        #expect(after["bodyWeight"]?.count == 2)
        #expect(after["workout"]?.count == 1)
        #expect(after["exercise"]?.map { $0["id"] as String } == ["cloud-ex"])
        #expect(after["templateItem"]?.map { $0["exerciseId"] as String } == ["cloud-ex", "cloud-ex"])
        #expect(after["outbox"] == queuedBefore)
    }
}
