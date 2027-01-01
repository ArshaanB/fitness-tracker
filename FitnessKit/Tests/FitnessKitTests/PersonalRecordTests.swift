import Foundation
import Testing
@testable import FitnessKit

private func set(_ weight: Double?, _ reps: Int?, warmup: Bool = false) -> LoadedSet {
    LoadedSet(id: UUID().uuidString, position: 1, isWarmup: warmup,
              weight: weight, reps: reps, seconds: nil)
}

private func exercise(_ id: String, _ sets: [LoadedSet]) -> LoadedExercise {
    LoadedExercise(id: UUID().uuidString, exerciseId: id, name: id, kind: .bodyweight,
                   restSeconds: nil, sets: sets)
}

private func records(_ sets: [LoadedSet], over bests: ExerciseBests) -> [PersonalRecord] {
    PersonalRecord.held(by: sets, over: bests).map(\.record)
}

/// Workouts "1", "2", … one day apart, scored for their PR counts.
private func prCounts(_ workouts: [LoadedExercise]...) -> [String: Int] {
    Stats.records(workoutsAscending: history(workouts)).mapValues(\.prCount).filter { $0.value > 0 }
}

private func history(_ workouts: [[LoadedExercise]]) -> [LoadedWorkout] {
    workouts.enumerated().map { index, exercises in
        LoadedWorkout(id: "\(index + 1)", name: "Workout",
                      startedAt: day(index), finishedAt: nil, exercises: exercises)
    }
}

private func day(_ index: Int) -> Date { Date(timeIntervalSince1970: Double(index) * 86_400) }

@Suite struct PersonalRecordTests {
    @Test func bodyweightSetBeatingRepBestIsARepRecord() {
        #expect(records( [set(nil, 10), set(nil, 12)], over: ExerciseBests(reps: 10))
                == [.reps(12, previous: 10)])
        // An explicit 0 is bodyweight too, even on a normally weighted exercise.
        #expect(records( [set(0, 12)], over: ExerciseBests(e1RM: 200, reps: 10))
                == [.reps(12, previous: 10)])
    }

    @Test func tiesWarmupsAndEmptySetsAreNotRecords() {
        let sets = [set(nil, 10), set(nil, 15, warmup: true), set(nil, nil), set(nil, 0)]
        #expect(records( sets, over: ExerciseBests(reps: 10)).isEmpty)
        #expect(records( [set(nil, 0)], over: ExerciseBests()).isEmpty)
        #expect(records( [set(90, 10)], over: ExerciseBests(e1RM: 120, reps: 10)).isEmpty)
    }

    /// Both sets of each pair have the same estimated 1RM on paper, but not in
    /// plain floating-point math.
    @Test(arguments: [WeightUnit.lbs, .kg], [[(35.0, 10), (40.0, 5)], [(70, 10), (80, 5)]])
    func exactTiesAreNotRecordsInEitherOrder(unit: WeightUnit, pair: [(Double, Int)]) {
        let sets = pair.map { set(unit.toStorage($0.0), $0.1) }
        #expect(records([sets[0]], over: ExerciseBests(of: [sets[1]])).isEmpty)
        #expect(records([sets[1]], over: ExerciseBests(of: [sets[0]])).isEmpty)
        // Within one workout the first of them holds the record.
        #expect(PersonalRecord.held(by: sets, over: ExerciseBests()).map(\.setId) == [sets[0].id])
        #expect(PersonalRecord.held(by: sets.reversed(), over: ExerciseBests()).map(\.setId) == [sets[1].id])
    }

    @Test func theSmallestRealStepUpIsStillARecord() {
        #expect(records([set(100.25, 5)], over: ExerciseBests(of: [set(100, 5)])).count == 1)
        let kg = WeightUnit.kg
        #expect(records([set(kg.toStorage(50.1), 5)], over: ExerciseBests(of: [set(kg.toStorage(50), 5)])).count == 1)
    }

    @Test func weightedSetsCompeteOnE1RMNotReps() {
        // 30 light reps: more reps than ever, but a lower e1RM. Ring isn't rainbow.
        #expect(records( [set(45, 30)], over: ExerciseBests(e1RM: 200, reps: 10)).isEmpty)
        #expect(records( [set(180, 10)], over: ExerciseBests(e1RM: 200, reps: 10))
                == [.estimatedOneRepMax(240, previous: 200)])
    }

    @Test func oneWorkoutCanSetBothKinds() {
        #expect(records( [set(30, 10), set(nil, 13)], over: ExerciseBests(e1RM: 35, reps: 12))
                == [.estimatedOneRepMax(40, previous: 35), .reps(13, previous: 12)])
    }

    @Test func zeroRepBestIsNoPreviousRecord() {
        #expect(records( [set(nil, 8)], over: ExerciseBests(reps: 0))
                == [.reps(8, previous: nil)])
    }

    @Test func firstSessionCountsOnce() {
        #expect(records( [set(nil, 8)], over: ExerciseBests())
                == [.reps(8, previous: nil)])
        #expect(records( [set(90, 10), set(0, 12)], over: ExerciseBests())
                == [.estimatedOneRepMax(120, previous: nil)])
    }
}

@Suite struct PRCountTests {
    @Test func countsRepRecordsAcrossHistory() {
        let counts = prCounts([exercise("Pull Up", [set(nil, 8)])],
                              [exercise("Pull Up", [set(nil, 8)])],
                              [exercise("Pull Up", [set(nil, 10), set(nil, 9)])],
                              [exercise("Pull Up", [set(nil, 9)])])
        #expect(counts == ["1": 1, "3": 1])
    }

    @Test func repBestIncludesRepsDoneWithWeight() {
        let counts = prCounts([exercise("Dip", [set(25, 12)])],
                              [exercise("Dip", [set(nil, 11)])],
                              [exercise("Dip", [set(nil, 13)])])
        #expect(counts == ["1": 1, "3": 1])
    }

    @Test func exerciseListedTwiceInOneWorkoutCountsOnce() {
        let counts = prCounts([exercise("Pull Up", [set(nil, 8)])],
                              [exercise("Pull Up", [set(nil, 9)]),
                               exercise("Pull Up", [set(nil, 10)])])
        #expect(counts == ["1": 1, "2": 1])
    }
}

/// The same "random" numbers on every run.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64 = 1
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 32)
    }
}

/// Which sets get the rainbow ring in history.
@Suite struct RecordHolderTests {
    @Test func tieHoldsNothing() {
        // 100 x 6 and 90 x 10 both come to an estimated 120.
        let old = set(90, 10), tie = set(100, 6)
        let records = Stats.records(workoutsAscending: history([[exercise("Curl", [old])],
                                                                [exercise("Curl", [tie])]]))
        #expect(records["1"]?.setIds == [old.id])
        #expect(records["2"]?.setIds == [])
        #expect(records["2"]?.bestsBefore["Curl"]?.ratio(of: tie) == 1)
    }

    @Test func onlyTheBestOfSeveralSetsOverTheOldBestHoldsIt() {
        let sets = [set(100, 7), set(100, 9), set(100, 9), set(100, 8)]
        let held = PersonalRecord.held(by: sets, over: ExerciseBests(e1RM: 120))
        #expect(held.map(\.setId) == [sets[1].id])  // the first of the tied two
    }

    @Test func oldRecordKeepsItsHolderAfterBeingBeaten() {
        let old = set(100, 6), new = set(110, 6)
        let workouts = history([[exercise("Curl", [old])], [exercise("Curl", [new])],
                                [exercise("Curl", [old])]])
        let records = Stats.records(workoutsAscending: workouts)
        #expect(records["1"]?.setIds == [old.id])
        #expect(records["2"]?.setIds == [new.id])
        let sessions = Stats.exerciseHistories(workoutsAscending: workouts, records: records)[0].sessions
        #expect(sessions.map(\.setRecord) == [true, true, false])
    }

    @Test func exerciseListedTwiceHasOneHolder() {
        let first = set(nil, 9), second = set(nil, 10)
        let workouts = history([[exercise("Pull Up", [first]), exercise("Pull Up", [second])]])
        #expect(Stats.records(workoutsAscending: workouts)["1"]?.setIds == [second.id])
    }

    @Test func countEqualsHoldersOverAVariedHistory() {
        var random = SeededGenerator()
        for _ in 0..<20 {
            let workouts = history((0..<30).map { _ in
                (0..<4).map { _ in
                    exercise(["Dip", "Curl", "Row"].randomElement(using: &random)!, (0..<3).map { _ in
                        set([nil, 0, 25, 50, 60].randomElement(using: &random)!,
                            [nil, 0, 5, 8, 10, 12].randomElement(using: &random)!,
                            warmup: Int.random(in: 0..<5, using: &random) == 0)
                    })
                }
            })
            let records = Stats.records(workoutsAscending: workouts)
            for workout in workouts {
                // Counted from the rule itself, not from the set ids.
                let before = Stats.bests(before: workout.startedAt, excluding: workout.id,
                                         workoutsAscending: workouts)
                let expected = Dictionary(grouping: workout.exercises, by: \.exerciseId).map { id, items in
                    PersonalRecord.held(by: items.flatMap(\.sets), over: before[id] ?? ExerciseBests()).count
                }.reduce(0, +)
                let holders = workout.exercises.flatMap(\.sets)
                    .filter { records[workout.id]?.setIds.contains($0.id) == true }
                #expect(holders.count == expected)
                #expect(holders.allSatisfy { !$0.isWarmup })
            }
        }
    }

    @Test func bestsBeforeAMovedWorkoutFollowItsNewDate() {
        let workouts = history([[exercise("Curl", [set(100, 6)])], [exercise("Curl", [set(110, 6)])],
                                [exercise("Curl", [set(120, 6)])]])
        func best(_ date: Date) -> Double? {
            Stats.bests(before: date, excluding: "2", workoutsAscending: workouts)["Curl"]?.e1RM
        }
        #expect(best(day(1)) == 120)
        #expect(best(day(5)) == 144)
        #expect(best(day(-1)) == nil)
    }
}
