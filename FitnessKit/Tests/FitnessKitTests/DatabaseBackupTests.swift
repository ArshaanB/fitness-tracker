import Foundation
import GRDB
import Testing
@testable import FitnessKit

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

@Suite struct DatabaseBackupTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private func makeDatabase(_ file: String, workouts: [String]) throws -> DatabaseQueue {
        let db = try AppDatabase.open(at: url(file).path)
        try db.write { d in
            let exercise = ExerciseRecord(name: "Bench Press (Barbell)", kind: .barbell)
            try exercise.insert(d)
            for (index, name) in workouts.enumerated() {
                let start = t0.addingTimeInterval(Double(index) * 86_400)
                let workout = WorkoutRecord(name: name, startedAt: start,
                                            finishedAt: start.addingTimeInterval(3600))
                try workout.insert(d)
                let item = WorkoutItemRecord(workoutId: workout.id, exerciseId: exercise.id, position: 1)
                try item.insert(d)
                try WorkoutSetRecord(workoutItemId: item.id, position: 1, isWarmup: false,
                                     weight: 185, reps: 5, completedAt: start).insert(d)
            }
        }
        try BodyWeightStore.log(weight: 180, in: db)
        try SettingsStore.setWeeklyGoal(5, in: db)
        return db
    }

    private func names(_ db: DatabaseQueue) throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT name FROM workout ORDER BY startedAt") }
    }

    @Test func exportThenRestoreBringsEverythingBack() throws {
        let old = try makeDatabase("old.sqlite", workouts: ["Push", "Pull"])
        try DatabaseBackup.export(from: old, to: url("backup.sqlite"))

        let fresh = try AppDatabase.open(at: url("fresh.sqlite").path)
        let summary = try DatabaseBackup.restore(from: url("backup.sqlite"), into: fresh,
                                                 safetyCopy: url("safety.sqlite"))
        #expect(summary.workoutCount == 2)
        #expect(summary.latestWorkout == t0.addingTimeInterval(86_400))
        #expect(try names(fresh) == ["Push", "Pull"])
        #expect(try fresh.read { try WorkoutSetRecord.fetchCount($0) } == 2)
        #expect(try BodyWeightStore.all(from: fresh).map(\.weight) == [180])
        #expect(try SettingsStore.load(from: fresh).weeklyGoal == 5)

        // Still writable, and on disk rather than only in this connection.
        try SettingsStore.setWeeklyGoal(4, in: fresh)
        try fresh.close()
        let reopened = try AppDatabase.open(at: url("fresh.sqlite").path)
        #expect(try names(reopened) == ["Push", "Pull"])
        #expect(try SettingsStore.load(from: reopened).weeklyGoal == 4)
    }

    @Test func restoreSavesTheDataItReplaces() throws {
        let backup = try makeDatabase("a.sqlite", workouts: ["Old"])
        try DatabaseBackup.export(from: backup, to: url("backup.sqlite"))
        let live = try makeDatabase("live.sqlite", workouts: ["New 1", "New 2"])

        try DatabaseBackup.restore(from: url("backup.sqlite"), into: live, safetyCopy: url("safety.sqlite"))
        #expect(try names(live) == ["Old"])
        #expect(try names(try AppDatabase.open(at: url("safety.sqlite").path)) == ["New 1", "New 2"])
    }

    @Test func restoresABackupFromAnOlderSchema() throws {
        let old = try DatabaseQueue(path: url("v2.sqlite").path)
        try AppDatabase.makeMigrator().migrate(old, upTo: "v2-outbox")
        try old.write {
            try WorkoutRecord(name: "Legacy", startedAt: t0, finishedAt: t0.addingTimeInterval(60)).insert($0)
        }
        try old.close()

        let live = try AppDatabase.open(at: url("live.sqlite").path)
        try DatabaseBackup.restore(from: url("v2.sqlite"), into: live, safetyCopy: url("safety.sqlite"))
        #expect(try names(live) == ["Legacy"])
        #expect(try live.read { try $0.columns(in: "workoutSet").contains { $0.name == "restSeconds" } })
    }

    @Test func rejectedFilesLeaveTheLiveDataAlone() throws {
        let live = try makeDatabase("live.sqlite", workouts: ["Keep me"])

        try Data("Date,Workout Name\n".utf8).write(to: url("strong.csv"))
        try Data().write(to: url("empty.sqlite"))
        try AppDatabase.open(at: url("blank.sqlite").path).close()
        let newer = try makeDatabase("newer.sqlite", workouts: ["Future"])
        try newer.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99-future')") }
        try newer.close()

        let cases: [(String, DatabaseBackup.BackupError)] = [
            ("strong.csv", .notABackup), ("empty.sqlite", .notABackup),
            ("blank.sqlite", .noWorkouts), ("newer.sqlite", .fromNewerApp),
        ]
        for (file, expected) in cases {
            #expect(throws: expected) {
                try DatabaseBackup.restore(from: url(file), into: live, safetyCopy: url("safety.sqlite"))
            }
            #expect(try names(live) == ["Keep me"])
        }
    }

    @Test func inspectLeavesTheBackupFileUnchanged() throws {
        let db = try makeDatabase("a.sqlite", workouts: ["Push"])
        try DatabaseBackup.export(from: db, to: url("backup.sqlite"))
        try FileManager.default.setAttributes([.posixPermissions: 0o400],
                                              ofItemAtPath: url("backup.sqlite").path)
        let before = try Data(contentsOf: url("backup.sqlite"))
        #expect(try DatabaseBackup.inspect(url("backup.sqlite")).workoutCount == 1)
        #expect(try Data(contentsOf: url("backup.sqlite")) == before)
    }
}
