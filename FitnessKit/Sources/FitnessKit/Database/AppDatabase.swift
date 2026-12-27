import Foundation
import GRDB

/// Owns the SQLite schema. Local store is single-user; account scoping happens
/// server-side when rows sync to Supabase.
public enum AppDatabase {
    public static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "exercise") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull().unique()
                t.column("kind", .text).notNull()
            }

            try db.create(table: "template") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("position", .integer).notNull()
                t.column("archivedAt", .datetime)
            }

            try db.create(table: "templateItem") { t in
                t.primaryKey("id", .text)
                t.belongsTo("template", onDelete: .cascade).notNull()
                t.belongsTo("exercise").notNull()
                t.column("position", .integer).notNull()
                t.column("supersetGroup", .integer)  // unused in v1, kept for later
                t.column("restSeconds", .integer)
                t.column("targetSetCount", .integer)
            }

            try db.create(table: "workout") { t in
                t.primaryKey("id", .text)
                t.belongsTo("template", onDelete: .setNull)
                t.column("name", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("notes", .text)
            }
            try db.create(indexOn: "workout", columns: ["startedAt", "name"], options: .unique)

            try db.create(table: "workoutItem") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workout", onDelete: .cascade).notNull()
                t.belongsTo("exercise").notNull()
                t.column("position", .integer).notNull()
                t.column("supersetGroup", .integer)
                t.column("restSeconds", .integer)
            }
            try db.create(indexOn: "workoutItem", columns: ["exerciseId"])

            try db.create(table: "workoutSet") { t in
                t.primaryKey("id", .text)
                t.belongsTo("workoutItem", onDelete: .cascade).notNull()
                t.column("position", .integer).notNull()
                t.column("isWarmup", .boolean).notNull().defaults(to: false)
                t.column("weight", .double)
                t.column("reps", .integer)
                t.column("seconds", .double)    // imported timed history only in v1
                t.column("distance", .double)   // imported cardio history only in v1
                t.column("notes", .text)
                t.column("completedAt", .datetime)
            }

            try db.create(table: "bodyWeight") { t in
                t.primaryKey("id", .text)
                t.column("measuredAt", .datetime).notNull()
                t.column("weight", .double).notNull()
            }

            try db.create(table: "settings") { t in
                t.primaryKey("id", .integer)  // single row, id = 1
                t.column("weeklyGoal", .integer).notNull().defaults(to: 3)
                t.column("unit", .text).notNull().defaults(to: "lbs")
            }
        }

        migrator.registerMigration("v2-outbox") { db in
            // Sync outbox, fed entirely by SQLite triggers: every insert/update/
            // delete on a synced table queues here, no Swift plumbing at any
            // call site. SyncEngine drains it to Supabase when online.
            try db.create(table: "outbox") { t in
                t.autoIncrementedPrimaryKey("seq")
                t.column("tbl", .text).notNull()
                t.column("rowId", .text).notNull()
                t.column("op", .text).notNull()  // 'upsert' | 'delete'
            }
            for table in Self.syncedTables {
                try db.execute(sql: """
                    CREATE TRIGGER \(table)_outbox_i AFTER INSERT ON \(table) BEGIN
                      INSERT INTO outbox(tbl, rowId, op) VALUES('\(table)', NEW.id, 'upsert');
                    END;
                    CREATE TRIGGER \(table)_outbox_u AFTER UPDATE ON \(table) BEGIN
                      INSERT INTO outbox(tbl, rowId, op) VALUES('\(table)', NEW.id, 'upsert');
                    END;
                    CREATE TRIGGER \(table)_outbox_d AFTER DELETE ON \(table) BEGIN
                      INSERT INTO outbox(tbl, rowId, op) VALUES('\(table)', OLD.id, 'delete');
                    END;
                    """)
            }
            // Anything already in the database (e.g. an import that predates
            // this migration) still needs its first backup.
            for table in Self.syncedTables {
                try db.execute(sql:
                    "INSERT INTO outbox(tbl, rowId, op) SELECT '\(table)', id, 'upsert' FROM \(table)")
            }
        }

        migrator.registerMigration("v3-set-rest") { db in
            // Per-set rest override; nil = use the exercise's rest timer.
            try db.execute(sql: "ALTER TABLE workoutSet ADD COLUMN restSeconds INTEGER")
        }

        migrator.registerMigration("v4-sync-owner") { db in
            // The cloud account this data belongs to; no row = never linked.
            // Kept beside the data so both change in one transaction.
            try db.create(table: "syncOwner") { t in
                t.primaryKey("id", .integer)  // single row, id = 1
                t.column("userId", .text).notNull()
            }
        }

        migrator.registerMigration("v4-exercise-archive") { db in
            // Set when the user deletes an exercise their workouts still use:
            // hidden from lists, but the history keeps its row.
            try db.execute(sql: "ALTER TABLE exercise ADD COLUMN archivedAt DATETIME")
            // The name before the first rename, so later Strong imports still
            // find the exercise.
            try db.execute(sql: "ALTER TABLE exercise ADD COLUMN originalName TEXT")
        }

        migrator.registerMigration("v5-exercise-tracking") { db in
            try sortOutTimedKinds(db)
        }

        return migrator
    }

    /// Runs and planks used to be filed under equipment. Gives them the kind
    /// that logs by time. Only the exercise's kind changes; no set is touched,
    /// so ones saved as weight and reps stay as they are.
    static func sortOutTimedKinds(_ db: Database) throws {
        for exercise in try Row.fetchAll(db, sql: """
            SELECT id, name FROM exercise WHERE kind NOT IN ('cardio', 'duration')
            """) {
            let id: String = exercise["id"]
            let sets = try Row.fetchAll(db, sql: """
                SELECT s.weight, s.reps, s.seconds, s.distance FROM workoutSet s
                JOIN workoutItem i ON i.id = s.workoutItemId WHERE i.exerciseId = ?
                """, arguments: [id]).map {
                SetNumbers(weight: $0["weight"], reps: $0["reps"],
                           seconds: $0["seconds"], distance: $0["distance"])
            }
            guard let kind = ExerciseKind.inferTimed(name: exercise["name"], loggedSets: sets) else { continue }
            try db.execute(sql: "UPDATE exercise SET kind = ? WHERE id = ?", arguments: [kind.rawValue, id])
        }
    }

    /// Tables that sync to Supabase, in foreign-key dependency order —
    /// upserts push in this order, deletes in reverse.
    public static let syncedTables = [
        "exercise", "template", "templateItem", "workout",
        "workoutItem", "workoutSet", "bodyWeight", "settings",
    ]

    /// Deletes every row from every synced table, then empties the outbox —
    /// all in one transaction. The table deletes re-fire the outbox triggers,
    /// which is why the outbox is cleared LAST: a wipe (e.g. switching
    /// accounts) must leave nothing queued to push.
    public static func wipeAllData(in dbQueue: DatabaseQueue) throws {
        try dbQueue.write { try wipeAllData($0) }
    }

    /// Same wipe inside a caller's transaction, so it can roll back with it.
    static func wipeAllData(_ db: Database) throws {
        for table in syncedTables.reversed() {
            try db.execute(sql: "DELETE FROM \(table)")
        }
        try db.execute(sql: "DELETE FROM outbox")
    }

    public static func open(at path: String) throws -> DatabaseQueue {
        let dbQueue = try DatabaseQueue(path: path)
        try makeMigrator().migrate(dbQueue)
        return dbQueue
    }

    public static func inMemory() throws -> DatabaseQueue {
        let dbQueue = try DatabaseQueue()
        try makeMigrator().migrate(dbQueue)
        return dbQueue
    }
}
