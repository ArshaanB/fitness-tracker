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
