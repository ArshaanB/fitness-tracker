import Foundation
import GRDB
import Testing
@testable import FitnessKit

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

private func outboxCount(_ db: DatabaseQueue) throws -> Int {
    try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM outbox") ?? 0 }
}

@Suite struct ExerciseStoreTests {
    @Test func createTrimsAndPersists() throws {
        let db = try AppDatabase.inMemory()
        let record = try ExerciseStore.create(name: "  Sled Push \n", kind: .machine, in: db)
        #expect(record.name == "Sled Push")
        let stored = try ExerciseStore.all(from: db)
        #expect(stored.map(\.name) == ["Sled Push"])
        #expect(stored.map(\.kind) == ["machine"])
    }

    @Test func createRejectsEmptyAndTakenNames() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: ExerciseStore.CreateError.emptyName) {
            try ExerciseStore.create(name: "   ", kind: .barbell, in: db)
        }
        try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        #expect(throws: ExerciseStore.CreateError.alreadyExists("Sled Push")) {
            try ExerciseStore.create(name: "sled push", kind: .barbell, in: db)
        }
        // Taken by the built-in library, though it has no row yet.
        #expect(throws: ExerciseStore.CreateError.alreadyExists("Bench Press (Barbell)")) {
            try ExerciseStore.create(name: "bench press (barbell)", kind: .barbell, in: db)
        }
        #expect(try ExerciseStore.all(from: db).count == 1)
    }

    @Test func resolveWritesOneRowHoweverOftenItIsPicked() throws {
        let db = try AppDatabase.inMemory()
        let first = try ExerciseStore.resolve(name: "Leg Press", kind: .machine, in: db)
        let second = try ExerciseStore.resolve(name: "Leg Press", kind: .machine, in: db)
        #expect(first.id == second.id)
        #expect(try ExerciseStore.all(from: db).count == 1)
    }

    /// The done condition: from an empty database, create an exercise, log sets
    /// with it, finish, and see it in history with records.
    @Test func emptyAppCanLogACreatedExercise() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        let started = try SessionStore.start(template: nil, name: "Day one", at: t0, into: db)
        let item = WorkoutItemRecord(workoutId: started.workout.id, exerciseId: exercise.id, position: 1)
        try SessionStore.insertItem(item, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: item.id, position: 1, weight: 90,
                                                    reps: 10, completedAt: t0), in: db)
        #expect(try SessionStore.finish(workoutId: started.workout.id, at: t0, in: db))

        let histories = Stats.exerciseHistories(workoutsAscending: try HistoryStore.loadAll(from: db))
        #expect(histories.map(\.name) == ["Sled Push"])
        #expect(histories.first?.heaviestWeight == 90)
        let previous = try db.read { try SessionStore.previousWorkingSets(exerciseId: exercise.id, in: $0) }
        #expect(previous.count == 1)
    }

    /// A template can be built and started from exercises never logged before.
    @Test func templateFromNeverLoggedExercise() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.resolve(name: "Leg Press", kind: .machine, in: db)
        try TemplateStore.save(name: "Legs", items: [
            .init(exerciseId: exercise.id, restSeconds: 90, targetSetCount: 3),
        ], into: db)
        let template = try #require(try TemplateStore.loadAll(from: db).first)
        #expect(template.items.map(\.exerciseName) == ["Leg Press"])
        let started = try SessionStore.start(template: template, name: "Legs", at: t0, into: db)
        #expect(started.exercises.first?.sets.count == 3)
    }

    @Test func importReusesAPickedLibraryExercise() throws {
        let db = try AppDatabase.inMemory()
        let picked = try ExerciseStore.resolve(name: "Bench Press (Barbell)", kind: .barbell, in: db)
        let csv = """
        Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
        2026-01-05 10:00:00,"A",45m,"Bench Press (Barbell)",1,135,8.0,0,0.0
        """
        let summary = try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
        #expect(summary.exercisesCreated == 0)
        #expect(try ExerciseStore.all(from: db).map(\.id) == [picked.id])
    }

    @Test func importReusesACreatedExerciseIgnoringCase() throws {
        let db = try AppDatabase.inMemory()
        let created = try ExerciseStore.create(name: "sled push", kind: .machine, in: db)
        let csv = """
        Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
        2026-01-05 10:00:00,"A",45m,"Sled Push",1,135,8.0,0,0.0
        """
        try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
        #expect(try ExerciseStore.all(from: db).map(\.id) == [created.id])
    }

    @Test func searchAndDuplicatesIgnoreCurlyApostrophes() throws {
        let db = try AppDatabase.inMemory()
        let found = ExerciseChoice.catalog(excluding: []).filter { $0.matches(search: "captain\u{2019}s") }
        #expect(!found.isEmpty)
        #expect(throws: ExerciseStore.CreateError.self) {
            try ExerciseStore.create(name: found[0].name.replacingOccurrences(of: "'", with: "\u{2019}"),
                                     kind: .bodyweight, in: db)
        }
    }

    /// Blank sets added next to logged ones go; an added exercise with nothing
    /// typed (a run, a plank) stays, once.
    @Test func blankSetsAddedToAPastWorkoutAreDropped() throws {
        let db = try AppDatabase.inMemory()
        let logged = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        let blank = try ExerciseStore.create(name: "Sled Pull", kind: .machine, in: db)
        let id = try SessionStore.start(template: nil, name: "A", at: t0, into: db).workout.id
        let kept = WorkoutItemRecord(workoutId: id, exerciseId: logged.id, position: 1)
        try SessionStore.insertItem(kept, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: kept.id, position: 1, weight: 90,
                                                    reps: 10, completedAt: t0), in: db)
        // Unfinished: planned blank sets are left alone.
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: kept.id, position: 2), in: db)
        #expect(try !SessionStore.removeUnloggedSets(workoutId: id, in: db))
        #expect(try SessionStore.finish(workoutId: id, at: t0, in: db))

        let added = WorkoutItemRecord(workoutId: id, exerciseId: blank.id, position: 2)
        try SessionStore.insertItem(added, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: added.id, position: 1), in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: added.id, position: 2), in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: kept.id, position: 2), in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: kept.id, position: 3, weight: 95,
                                                    reps: 8, completedAt: t0), in: db)
        #expect(try SessionStore.removeUnloggedSets(workoutId: id, in: db))
        let exercises = try #require(try HistoryStore.loadAll(from: db).first).exercises
        #expect(exercises.map(\.name) == ["Sled Push", "Sled Pull"])
        #expect(exercises.first?.sets.map(\.position) == [1, 2])
        #expect(exercises.first?.sets.map(\.weight) == [90, 95])
        #expect(exercises.last?.sets.count == 1)
        #expect(try !SessionStore.removeUnloggedSets(workoutId: id, in: db))
    }
}

@Suite struct ExerciseCatalogTests {
    @Test func namesAreUniqueAndClean() {
        let names = ExerciseCatalog.entries.map(\.name)
        #expect(Set(names.map { $0.lowercased() }).count == names.count)
        #expect(names.allSatisfy { $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && !$0.isEmpty })
    }

    @Test func kindsFollowEquipment() {
        let kinds = Dictionary(uniqueKeysWithValues: ExerciseCatalog.entries.map { ($0.name, $0.kind) })
        #expect(kinds["Bench Press (Barbell)"] == .barbell)
        #expect(kinds["Leg Press"] == .machine)
        #expect(kinds["Trap Bar Deadlift"] == .barbell)
        #expect(kinds["Pull Up"] == .bodyweight)
    }

    /// Showing the library must not write anything: rows would sync.
    @Test func catalogStaysOutOfTheDatabaseUntilPicked() throws {
        let db = try AppDatabase.inMemory()
        let before = try outboxCount(db)
        let choices = ExerciseChoice.catalog(excluding: try ExerciseStore.all(from: db))
        #expect(choices.count == ExerciseCatalog.entries.count)
        #expect(try ExerciseStore.all(from: db).isEmpty)
        #expect(try outboxCount(db) == before)
    }

    @Test func pickerSplitsOwnedAndLibraryWithoutOverlap() throws {
        let db = try AppDatabase.inMemory()
        let logged = try ExerciseStore.resolve(name: "Leg Press", kind: .machine, in: db)
        let started = try SessionStore.start(template: nil, name: "Legs", at: t0, into: db)
        let item = WorkoutItemRecord(workoutId: started.workout.id, exerciseId: logged.id, position: 1)
        try SessionStore.insertItem(item, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: item.id, position: 1, weight: 200,
                                                    reps: 5, completedAt: t0), in: db)
        try SessionStore.finish(workoutId: started.workout.id, at: t0, in: db)
        try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)

        let records = try ExerciseStore.all(from: db)
        let histories = Stats.exerciseHistories(workoutsAscending: try HistoryStore.loadAll(from: db))
        let yours = ExerciseChoice.yours(records: records, histories: histories)
        #expect(yours.map(\.name) == ["Leg Press", "Sled Push"])
        #expect(yours.map(\.sessionCount) == [1, 0])

        let catalog = ExerciseChoice.catalog(excluding: records)
        #expect(!catalog.contains { $0.name == "Leg Press" })
        #expect(catalog.count == ExerciseCatalog.entries.count - 1)
    }
}

@Suite struct ExerciseEditTests {
    /// One finished workout of 90 x 10 with the given exercise.
    @discardableResult
    private func log(_ exerciseId: String, at date: Date = t0, in db: DatabaseQueue) throws -> String {
        let id = try SessionStore.start(template: nil, name: "Day", at: date, into: db).workout.id
        let item = WorkoutItemRecord(workoutId: id, exerciseId: exerciseId, position: 1)
        try SessionStore.insertItem(item, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: item.id, position: 1, weight: 90,
                                                    reps: 10, completedAt: date), in: db)
        try SessionStore.finish(workoutId: id, at: date, in: db)
        return id
    }

    private func histories(_ db: DatabaseQueue) throws -> [ExerciseHistory] {
        Stats.exerciseHistories(workoutsAscending: try HistoryStore.loadAll(from: db))
    }

    @Test func renameReachesHistoryAndTemplates() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Psuh", kind: .machine, in: db)
        try log(exercise.id, in: db)
        try TemplateStore.save(name: "Legs", items: [
            .init(exerciseId: exercise.id, restSeconds: nil, targetSetCount: 3),
        ], into: db)

        let renamed = try ExerciseStore.rename(id: exercise.id, to: " Sled Push ", in: db)
        #expect(renamed.id == exercise.id)
        #expect(renamed.name == "Sled Push")
        #expect(try histories(db).map(\.name) == ["Sled Push"])
        #expect(try histories(db).first?.heaviestWeight == 90)
        #expect(try TemplateStore.loadAll(from: db).first?.items.map(\.exerciseName) == ["Sled Push"])
    }

    @Test func renameRejectsTakenEmptyAndBuiltIn() throws {
        let db = try AppDatabase.inMemory()
        let push = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        try ExerciseStore.create(name: "Sled Pull", kind: .machine, in: db)
        #expect(throws: ExerciseStore.CreateError.emptyName) {
            try ExerciseStore.rename(id: push.id, to: "  ", in: db)
        }
        #expect(throws: ExerciseStore.CreateError.alreadyExists("Sled Pull")) {
            try ExerciseStore.rename(id: push.id, to: "sled pull", in: db)
        }
        #expect(throws: ExerciseStore.CreateError.alreadyExists("Leg Press")) {
            try ExerciseStore.rename(id: push.id, to: "leg press", in: db)
        }
        // Its own name in another case is not a clash.
        #expect(try ExerciseStore.rename(id: push.id, to: "SLED push", in: db).name == "SLED push")

        let builtIn = try ExerciseStore.resolve(name: "Leg Press", kind: .machine, in: db)
        #expect(throws: ExerciseStore.EditError.builtIn) {
            try ExerciseStore.rename(id: builtIn.id, to: "My Press", in: db)
        }
        #expect(throws: ExerciseStore.EditError.builtIn) {
            try ExerciseStore.delete(id: builtIn.id, in: db)
        }
    }

    @Test func deletingALoggedExerciseLeavesEveryWorkoutAlone() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        let other = try ExerciseStore.create(name: "Sled Pull", kind: .machine, in: db)
        try log(exercise.id, in: db)
        try log(exercise.id, at: t0.addingTimeInterval(86400), in: db)
        try TemplateStore.save(name: "Legs", items: [
            .init(exerciseId: exercise.id, restSeconds: nil, targetSetCount: 3),
            .init(exerciseId: other.id, restSeconds: nil, targetSetCount: 3),
        ], into: db)
        let before = try HistoryStore.loadAll(from: db)

        #expect(try ExerciseStore.delete(id: exercise.id, in: db) == .archived)

        let after = try HistoryStore.loadAll(from: db)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.flatMap(\.exercises).map(\.name) == ["Sled Push", "Sled Push"])
        #expect(after.flatMap(\.exercises).flatMap(\.sets).map(\.id)
            == before.flatMap(\.exercises).flatMap(\.sets).map(\.id))
        #expect(Stats.records(workoutsAscending: after).mapValues(\.prCount)
            == Stats.records(workoutsAscending: before).mapValues(\.prCount))
        #expect(try TemplateStore.loadAll(from: db).first?.items.map(\.exerciseName) == ["Sled Pull"])

        // Gone from both lists.
        let records = try ExerciseStore.all(from: db)
        let histories = try self.histories(db)
        #expect(ExerciseChoice.yours(records: records, histories: histories).map(\.name) == ["Sled Pull"])
        #expect(ExerciseHistory.listed(histories, records: records).map(\.name) == ["Sled Pull"])
    }

    @Test func deletingAnUnloggedExerciseRemovesTheRow() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        try TemplateStore.save(name: "Legs", items: [
            .init(exerciseId: exercise.id, restSeconds: nil, targetSetCount: 3),
        ], into: db)
        #expect(try ExerciseStore.delete(id: exercise.id, in: db) == .removed)
        #expect(try ExerciseStore.all(from: db).isEmpty)
        #expect(throws: ExerciseStore.EditError.notFound) {
            try ExerciseStore.delete(id: exercise.id, in: db)
        }
    }

    @Test func recreatingADeletedExerciseBringsItsHistoryBack() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        let other = try ExerciseStore.create(name: "Sled Pull", kind: .machine, in: db)
        try log(exercise.id, in: db)
        try ExerciseStore.delete(id: exercise.id, in: db)
        // Another exercise can't take the name: history would show two of them.
        #expect(throws: ExerciseStore.EditError.usedByDeleted("Sled Push")) {
            try ExerciseStore.rename(id: other.id, to: "sled push", in: db)
        }

        let again = try ExerciseStore.create(name: "sled push", kind: .barbell, in: db)
        #expect(again.id == exercise.id)
        #expect(again.archivedAt == nil)
        let listed = ExerciseHistory.listed(try histories(db), records: try ExerciseStore.all(from: db))
        #expect(listed.map(\.name) == ["sled push", "Sled Pull"])
        #expect(listed.map(\.sessionCount) == [1, 0])
    }

    @Test func recreatingADeletedRunKeepsItARun() throws {
        let db = try AppDatabase.inMemory()
        let run = try ExerciseStore.create(name: "Trail Run", kind: .cardio, in: db)
        try log(run.id, in: db)
        try ExerciseStore.delete(id: run.id, in: db)
        // The sheet starts on Barbell.
        let again = try ExerciseStore.create(name: "Trail Run", kind: .barbell, in: db)
        #expect(again.id == run.id)
        #expect(again.exerciseKind == .cardio)
    }

    @Test func importFindsARenamedExerciseByItsOldName() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Bayesian Curl", kind: .machine, in: db)
        try ExerciseStore.rename(id: exercise.id, to: "Cable Curl", in: db)
        try ExerciseStore.rename(id: exercise.id, to: "Behind Back Curl", in: db)
        let csv = """
        Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
        2026-01-05 10:00:00,"A",45m,"Bayesian Curl",1,35,8.0,0,0.0
        """
        let summary = try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
        #expect(summary.exercisesCreated == 0)
        #expect(try histories(db).map(\.name) == ["Behind Back Curl"])
    }

    @Test func deletedNameIsFreeOnceNoWorkoutUsesIt() throws {
        let db = try AppDatabase.inMemory()
        let old = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        let typo = try ExerciseStore.create(name: "Sled Psuh", kind: .machine, in: db)
        let workout = try log(old.id, in: db)
        #expect(try ExerciseStore.delete(id: old.id, in: db) == .archived)
        try SessionStore.discard(workoutId: workout, in: db)
        try ExerciseStore.rename(id: typo.id, to: "Sled Push", in: db)
        #expect(try ExerciseStore.all(from: db).map(\.id) == [typo.id])
    }

    @Test func doingADeletedExerciseAgainBringsItBack() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        func isArchived() throws -> Bool { try ExerciseStore.all(from: db).first?.archivedAt != nil }
        try log(exercise.id, in: db)

        // Deleted during a workout: finishing that one doesn't undo it.
        let running = try SessionStore.start(template: nil, name: "Run", at: t0.addingTimeInterval(1000), into: db)
        let item = WorkoutItemRecord(workoutId: running.workout.id, exerciseId: exercise.id, position: 1)
        try SessionStore.insertItem(item, in: db)
        try SessionStore.upsertSet(WorkoutSetRecord(workoutItemId: item.id, position: 1, reps: 5,
                                                    completedAt: t0.addingTimeInterval(1500)), in: db)
        try ExerciseStore.delete(id: exercise.id, at: t0.addingTimeInterval(2000), in: db)
        try SessionStore.finish(workoutId: running.workout.id, at: t0.addingTimeInterval(2500), in: db)
        #expect(try isArchived())

        // Logged in a later workout: it's back.
        try log(exercise.id, at: t0.addingTimeInterval(9000), in: db)
        #expect(try !isArchived())
    }

    @Test func importRestoresOnlyForWorkoutsAfterTheDelete() throws {
        let db = try AppDatabase.inMemory()
        let exercise = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        try log(exercise.id, in: db)
        try ExerciseStore.delete(id: exercise.id, at: t0, in: db)  // June 2025
        func run(_ date: String) throws -> Bool {
            let csv = """
            Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
            \(date) 10:00:00,"A",45m,"Sled Push",1,135,8.0,0,0.0
            """
            try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
            return try ExerciseStore.all(from: db).map(\.archivedAt) == [nil]
        }
        #expect(try !run("2025-01-05"))
        #expect(try run("2026-01-05"))
    }

    @Test func importPrefersARenamedExerciseOverADeletedOne() throws {
        let db = try AppDatabase.inMemory()
        let renamed = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        try ExerciseStore.rename(id: renamed.id, to: "Heavy Sled", in: db)
        let deleted = try ExerciseStore.create(name: "Sled Push", kind: .machine, in: db)
        try log(deleted.id, in: db)
        try ExerciseStore.delete(id: deleted.id, at: t0, in: db)
        let csv = """
        Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
        2026-01-05 10:00:00,"A",45m,"Sled Push",1,135,8.0,0,0.0
        """
        try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
        let listed = ExerciseHistory.listed(try histories(db), records: try ExerciseStore.all(from: db))
        #expect(listed.map(\.name) == ["Heavy Sled"])
        #expect(listed.map(\.sessionCount) == [1])
    }

    /// A Strong export can hold two spellings of one exercise.
    @Test func deletedSpellingStaysOutOfTheWay() throws {
        let db = try AppDatabase.inMemory()
        let deleted = ExerciseRecord(name: "sled push", kind: .machine)
        let kept = ExerciseRecord(name: "Sled Push", kind: .machine)
        try db.write { try deleted.insert($0); try kept.insert($0) }
        try log(deleted.id, in: db)
        try ExerciseStore.delete(id: deleted.id, in: db)
        #expect(throws: ExerciseStore.CreateError.alreadyExists("Sled Push")) {
            try ExerciseStore.create(name: "sled push", kind: .machine, in: db)
        }
        #expect(try ExerciseStore.rename(id: kept.id, to: "SLED PUSH", in: db).name == "SLED PUSH")
        // Doing the deleted one again doesn't list it twice.
        try log(deleted.id, at: Date().addingTimeInterval(60), in: db)
        #expect(try ExerciseStore.all(from: db).filter { $0.archivedAt == nil }.map(\.id) == [kept.id])
    }

    /// The server only clears a column it is sent.
    @Test func restoredExerciseSyncsAnExplicitNull() throws {
        let json = try JSONEncoder().encode(ExerciseRecord(name: "Sled Push", kind: .machine))
        #expect(String(decoding: json, as: UTF8.self).contains("\"archivedAt\":null"))
    }

    /// The upgrade on a phone that already has workouts.
    @Test func archiveMigrationKeepsExistingData() throws {
        let db = try DatabaseQueue()
        let migrator = AppDatabase.makeMigrator()
        try migrator.migrate(db, upTo: "v3-set-rest")
        try db.write { db in
            try db.execute(sql: "INSERT INTO exercise (id, name, kind) VALUES ('e', 'Sled Push', 'machine')")
            try db.execute(sql: "INSERT INTO workout (id, name, startedAt, finishedAt) VALUES ('w', 'A', ?, ?)",
                           arguments: [t0, t0])
            try db.execute(sql: "INSERT INTO workoutItem (id, workoutId, exerciseId, position) VALUES ('i', 'w', 'e', 1)")
            try db.execute(sql: "INSERT INTO workoutSet (id, workoutItemId, position, weight, reps) VALUES ('s', 'i', 1, 90, 10)")
        }
        try migrator.migrate(db)
        #expect(try ExerciseStore.all(from: db).map(\.archivedAt) == [nil])
        #expect(try histories(db).first?.heaviestWeight == 90)
    }
}
