import Foundation
import GRDB

/// Whole-database export and restore. A backup is a plain copy of the SQLite
/// file, so it carries everything: workouts, templates, body weight, settings.
public enum DatabaseBackup {
    public enum BackupError: LocalizedError, Equatable {
        case notABackup
        case damaged
        case fromNewerApp
        case noWorkouts

        public var errorDescription: String? {
            switch self {
            case .notABackup: "This file isn't a Fitness Tracker backup."
            case .damaged: "This backup file is damaged."
            case .fromNewerApp: "This backup was made by a newer version of the app. Update the app, then try again."
            case .noWorkouts: "This backup has no workouts in it."
            }
        }
    }

    public struct Summary: Sendable, Equatable {
        public let workoutCount: Int
        public let latestWorkout: Date?
    }

    /// Writes a complete copy of the database to `url`, replacing any file there.
    public static func export(from dbQueue: DatabaseQueue, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let copy = try DatabaseQueue(path: url.path)
        try dbQueue.backup(to: copy)
        try copy.close()
    }

    /// Checks a backup without changing it or the live database.
    public static func inspect(_ url: URL) throws -> Summary {
        try withValidatedCopy(of: url) { _, summary in summary }
    }

    /// Replaces everything in `dbQueue` with the backup. The backup is fully
    /// checked and migrated on a scratch copy first, and the current data is
    /// saved to `safetyCopy`; if any of that throws, `dbQueue` is untouched.
    @discardableResult
    public static func restore(from url: URL, into dbQueue: DatabaseQueue,
                               safetyCopy: URL) throws -> Summary {
        try withValidatedCopy(of: url) { backup, summary in
            try export(from: dbQueue, to: safetyCopy)
            try backup.backup(to: dbQueue)
            return summary
        }
    }

    private static func withValidatedCopy<T>(of url: URL,
                                             _ body: (DatabaseQueue, Summary) throws -> T) throws -> T {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("backup.sqlite")
        try FileManager.default.copyItem(at: url, to: file)
        // Files copied from a read-only backup stay read-only, and the
        // scratch copy has to be migrated.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        do {
            let backup = try DatabaseQueue(path: file.path)
            let migrator = AppDatabase.makeMigrator()
            try backup.read { db in
                guard try db.tableExists("grdb_migrations"), try db.tableExists("workout") else {
                    throw BackupError.notABackup
                }
                guard try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok" else {
                    throw BackupError.damaged
                }
                guard try !migrator.hasBeenSuperseded(db) else { throw BackupError.fromNewerApp }
            }
            try migrator.migrate(backup)
            let summary = try backup.read { db in
                let finished = WorkoutRecord.filter(Column("finishedAt") != nil)
                return Summary(
                    workoutCount: try finished.fetchCount(db),
                    latestWorkout: try finished.order(Column("startedAt").desc).fetchOne(db)?.startedAt)
            }
            guard summary.workoutCount > 0 else { throw BackupError.noWorkouts }
            return try body(backup, summary)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            throw BackupError.notABackup
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT {
            throw BackupError.damaged
        }
    }
}
