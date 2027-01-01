import Foundation
import GRDB
import Testing
@testable import FitnessKit

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

private func timed(_ seconds: Double?, miles: Double? = nil, warmup: Bool = false) -> LoadedSet {
    LoadedSet(id: UUID().uuidString, position: 1, isWarmup: warmup,
              weight: nil, reps: nil, seconds: seconds, distance: miles)
}

/// A finished workout holding one exercise with these sets.
private func log(_ sets: [SetNumbers], exerciseId: String, at start: Date = t0,
                 in db: DatabaseQueue) throws {
    let workout = WorkoutRecord(name: "W", startedAt: start, finishedAt: start.addingTimeInterval(3600))
    let item = WorkoutItemRecord(workoutId: workout.id, exerciseId: exerciseId, position: 1)
    try db.write { d in
        try workout.insert(d)
        try item.insert(d)
        for (index, numbers) in sets.enumerated() {
            var set = WorkoutSetRecord(workoutItemId: item.id, position: index + 1, numbers: numbers)
            set.completedAt = start
            try set.insert(d)
        }
    }
}

@Suite struct DurationEntryTests {
    @Test func digitsFillFromTheRight() {
        #expect(DurationEntry.format("1") == "0:01")
        #expect(DurationEntry.format("0:013") == "0:13")
        #expect(DurationEntry.format("0:130") == "1:30")
        #expect(DurationEntry.format("12345") == "1:23:45")
        #expect(DurationEntry.format("12:34:567") == "12:34:56")
    }

    @Test func deletingWorksBackToEmpty() {
        #expect(DurationEntry.format("1:3") == "0:13")
        #expect(DurationEntry.format("0:0") == "")
        #expect(DurationEntry.seconds(from: "") == nil)
    }

    @Test func editsKeyByKey() {
        #expect("10530".reduce("") { DurationEntry.edit($0, typing: String($1)) } == "1:05:30")
        #expect(DurationEntry.edit("1:30", typing: "") == "0:13")
        #expect(DurationEntry.edit("1:30", typing: "4", replacingAll: true) == "0:04")
        #expect(DurationEntry.edit("1:30", typing: "", replacingAll: true) == "")
        #expect(DurationEntry.edit("12:34:56", typing: "7") == "12:34:56")
    }

    @Test func readsSeconds() {
        #expect(DurationEntry.seconds(from: "0:45") == 45)
        #expect(DurationEntry.seconds(from: "0:90") == 90)
        #expect(DurationEntry.seconds(from: "1:05:30") == 3930)
        #expect(DurationEntry.format("1:05:30") == "1:05:30")
    }
}

@Suite struct TimedRecordTests {
    @Test func longerTimeIsARecordAndATieIsNot() {
        let bests = ExerciseBests(seconds: 60)
        #expect(PersonalRecord.held(by: [timed(45), timed(75)], over: bests).map(\.record)
                == [.duration(seconds: 75, previous: 60)])
        #expect(PersonalRecord.held(by: [timed(60), timed(90, warmup: true)], over: bests).map(\.record).isEmpty)
    }

    @Test func aRunCompetesOnDistanceNotTime() {
        let bests = ExerciseBests(seconds: 1800, distance: 3)
        // Slower over the same distance is no record.
        #expect(PersonalRecord.held(by: [timed(2400, miles: 3)], over: bests).map(\.record).isEmpty)
        #expect(PersonalRecord.held(by: [timed(1700, miles: 3.5)], over: bests).map(\.record)
                == [.distance(3.5, previous: 3)])
    }

    @Test func firstSessionCountsOnce() {
        #expect(PersonalRecord.held(by: [timed(600), timed(1800, miles: 2)], over: ExerciseBests()).map(\.record)
                == [.distance(2, previous: nil)])
    }

    @Test func ringComparesOnTheSetsOwnAxis() {
        let bests = ExerciseBests(seconds: 1200, distance: 4)
        #expect(bests.ratio(of: timed(600)) == 0.5)
        #expect(bests.ratio(of: timed(600, miles: 1)) == 0.25)
        #expect(ExerciseBests().ratio(of: timed(600)) == nil)
    }

    /// Strong can export a stray time on a lifting set. It is still a lift.
    @Test func repsOutrankAStrayTime() {
        let set = LoadedSet(id: "1", position: 1, isWarmup: false, weight: 90, reps: 10, seconds: 30)
        #expect(PersonalRecord.held(by: [set], over: ExerciseBests(e1RM: 100)).map(\.record)
                == [.estimatedOneRepMax(120, previous: 100)])
        #expect(!set.numbers.isTimed)
    }

    @Test func leadingAxisFollowsKindThenData() {
        let both = ExerciseBests(seconds: 1200, distance: 4)
        #expect(both.leadingAxis(for: .cardio) == .distance)
        #expect(both.leadingAxis(for: .duration) == .seconds)
        #expect(ExerciseBests(seconds: 1200).leadingAxis(for: .cardio) == .seconds)
        // Logged as reps before there were time fields: still shows something.
        #expect(ExerciseBests(reps: 30).leadingAxis(for: .duration) == .reps)
    }
}

@Suite struct TimedSessionTests {
    @Test func nextWorkoutIsPrefilledWithTimeAndDistance() throws {
        let db = try AppDatabase.inMemory()
        let run = try ExerciseStore.create(name: "Trail Run", kind: .cardio, in: db)
        try log([SetNumbers(seconds: 1800, distance: 2.4)], exerciseId: run.id, in: db)
        try TemplateStore.save(name: "T", items: [
            .init(exerciseId: run.id, restSeconds: nil, targetSetCount: 1),
        ], into: db)
        let template = try #require(try TemplateStore.loadAll(from: db).first)
        let fromTemplate = try SessionStore.start(template: template, name: "A", into: db)
        #expect(fromTemplate.exercises[0].sets.map(\.seconds) == [1800])
        #expect(fromTemplate.exercises[0].sets.map(\.distance) == [2.4])
        #expect(fromTemplate.exercises[0].previous.map(\.distance) == [2.4])

        let past = try #require(try HistoryStore.loadAll(from: db).first { $0.finishedAt != nil })
        let repeated = try SessionStore.start(repeating: past, name: "B", into: db)
        #expect(repeated.exercises[0].sets.map(\.seconds) == [1800])
        #expect(repeated.exercises[0].sets.map(\.distance) == [2.4])
    }

    /// Reps have no field on a timed exercise, so a new set must not carry them.
    @Test func hiddenNumbersAreNotCopiedIntoNewSets() throws {
        let db = try AppDatabase.inMemory()
        let hold = try ExerciseStore.create(name: "Hollow Hold", kind: .duration, in: db)
        try log([SetNumbers(reps: 45)], exerciseId: hold.id, in: db)
        let past = try #require(try HistoryStore.loadAll(from: db).first)
        let started = try SessionStore.start(repeating: past, name: "B", into: db)
        #expect(started.exercises[0].sets.map(\.reps) == [nil])
        #expect(try HistoryStore.loadAll(from: db).first?.exercises[0].sets.map(\.reps) == [45])
    }
}

@Suite struct TimedKindTests {
    /// An existing phone database: kinds are corrected, every set stays as it was.
    @Test func upgradeSortsOutKindsWithoutTouchingSets() throws {
        let db = try DatabaseQueue()
        let migrator = AppDatabase.makeMigrator()
        try migrator.migrate(db, upTo: "v3-set-rest")
        func add(_ name: String, _ kind: String, _ sets: [SetNumbers], day: Double) throws {
            let id = name
            try db.write { try $0.execute(sql: "INSERT INTO exercise(id, name, kind) VALUES(?, ?, ?)",
                                          arguments: [id, name, kind]) }
            try log(sets, exerciseId: id, at: t0.addingTimeInterval(day * 86_400), in: db)
        }
        try add("Plank", "bodyweight", [SetNumbers(seconds: 45), SetNumbers(reps: 60)], day: 1)
        try add("Running (Treadmill)", "machine", [SetNumbers(seconds: 600)], day: 2)
        try add("Wall Sits", "bodyweight", [SetNumbers(seconds: 40)], day: 3)
        try add("Trail Run", "bodyweight", [SetNumbers(seconds: 1800, distance: 2.3)], day: 4)
        try add("Bench Press (Barbell)", "barbell", [SetNumbers(weight: 185, reps: 5)], day: 5)
        try add("Sled Push", "machine", [], day: 6)
        try add("Mountain Climber", "bodyweight", [SetNumbers(seconds: 60)], day: 7)
        let before = try db.read { try Row.fetchAll($0, sql: "SELECT * FROM workoutSet ORDER BY id") }

        try migrator.migrate(db)

        let kinds = try db.read { d in
            try Row.fetchAll(d, sql: "SELECT name, kind FROM exercise")
                .reduce(into: [String: String]()) { $0[$1["name"]] = $1["kind"] }
        }
        #expect(kinds == ["Plank": "duration", "Running (Treadmill)": "cardio", "Wall Sits": "duration",
                          "Trail Run": "cardio", "Bench Press (Barbell)": "barbell", "Sled Push": "machine",
                          "Mountain Climber": "duration"])
        let after = try db.read { try Row.fetchAll($0, sql: "SELECT * FROM workoutSet ORDER BY id") }
        #expect(before == after)
    }

    @Test func importRecognizesTimedExercises() throws {
        let db = try AppDatabase.inMemory()
        let csv = """
        Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds
        2026-01-05 10:00:00,"A",45m,"Plank",1,0,0,0,60.0
        2026-01-05 10:00:00,"A",45m,"Wall Sits",1,0,0,0,40.0
        2026-01-05 10:00:00,"A",45m,"Trail Run",1,0,0,2.3,1800.0
        2026-01-05 10:00:00,"A",45m,"Pull Up",1,0,8,0,0
        """
        try StrongImporter.run(try StrongImport.parse(csv: csv), into: db)
        let kinds = try ExerciseStore.all(from: db).reduce(into: [:]) { $0[$1.name] = $1.exerciseKind }
        #expect(kinds == ["Plank": .duration, "Wall Sits": .duration,
                          "Trail Run": .cardio, "Pull Up": .bodyweight])
        #expect(try HistoryStore.loadAll(from: db)[0].exercises[2].sets.map(\.distance) == [2.3])
    }
}

@Suite struct SetNumbersEditTests {
    private let carry = SetNumbers(weight: 100, reps: 1, seconds: 40, distance: 0.1)

    @Test func editingALiftKeepsItsTimeAndDistance() {
        #expect(carry.edited(for: .dumbbell) { $0.weight = 110 }
            == SetNumbers(weight: 110, reps: 1, seconds: 40, distance: 0.1))
        #expect(carry.edited(for: .dumbbell) { $0.reps = nil }
            == SetNumbers(weight: 100, seconds: 40, distance: 0.1))
    }

    @Test func fillingAFieldWithItsOwnValueChangesNothing() {
        #expect(carry.edited(for: .dumbbell) { $0.reps = 1 } == carry)
        #expect(carry.edited(for: .cardio) { $0.seconds = 40 } == carry)
    }

    @Test func typingATimeReplacesReps() {
        #expect(SetNumbers(reps: 45).edited(for: .duration) { $0.seconds = 50 } == SetNumbers(seconds: 50))
        #expect(SetNumbers(weight: 25, reps: 1, seconds: 45).edited(for: .duration) { $0.seconds = 50 }
            == SetNumbers(weight: 25, seconds: 50))
    }

    @Test func clearingTheOnlyTimeKeepsReps() {
        #expect(SetNumbers(reps: 45, seconds: 30).edited(for: .duration) { $0.seconds = nil }
            == SetNumbers(reps: 45))
    }
}
