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

/// Workouts "1", "2", … one day apart, scored for their PR counts.
private func prCounts(_ workouts: [LoadedExercise]...) -> [String: Int] {
    Stats.prCounts(workoutsAscending: workouts.enumerated().map { index, exercises in
        LoadedWorkout(id: "\(index + 1)", name: "Workout",
                      startedAt: Date(timeIntervalSince1970: Double(index) * 86_400),
                      finishedAt: nil, exercises: exercises)
    })
}

@Suite struct PersonalRecordTests {
    @Test func bodyweightSetBeatingRepBestIsARepRecord() {
        #expect(PersonalRecord.set(by: [set(nil, 10), set(nil, 12)], over: ExerciseBests(reps: 10))
                == [.reps(12, previous: 10)])
        // An explicit 0 is bodyweight too, even on a normally weighted exercise.
        #expect(PersonalRecord.set(by: [set(0, 12)], over: ExerciseBests(e1RM: 200, reps: 10))
                == [.reps(12, previous: 10)])
    }

    @Test func tiesWarmupsAndEmptySetsAreNotRecords() {
        let sets = [set(nil, 10), set(nil, 15, warmup: true), set(nil, nil), set(nil, 0)]
        #expect(PersonalRecord.set(by: sets, over: ExerciseBests(reps: 10)).isEmpty)
        #expect(PersonalRecord.set(by: [set(nil, 0)], over: ExerciseBests()).isEmpty)
        #expect(PersonalRecord.set(by: [set(90, 10)], over: ExerciseBests(e1RM: 120, reps: 10)).isEmpty)
    }

    @Test func weightedSetsCompeteOnE1RMNotReps() {
        // 30 light reps: more reps than ever, but a lower e1RM. Ring isn't rainbow.
        #expect(PersonalRecord.set(by: [set(45, 30)], over: ExerciseBests(e1RM: 200, reps: 10)).isEmpty)
        #expect(PersonalRecord.set(by: [set(180, 10)], over: ExerciseBests(e1RM: 200, reps: 10))
                == [.estimatedOneRepMax(240, previous: 200)])
    }

    @Test func oneWorkoutCanSetBothKinds() {
        #expect(PersonalRecord.set(by: [set(30, 10), set(nil, 13)], over: ExerciseBests(e1RM: 35, reps: 12))
                == [.estimatedOneRepMax(40, previous: 35), .reps(13, previous: 12)])
    }

    @Test func zeroRepBestIsNoPreviousRecord() {
        #expect(PersonalRecord.set(by: [set(nil, 8)], over: ExerciseBests(reps: 0))
                == [.reps(8, previous: nil)])
    }

    @Test func firstSessionCountsOnce() {
        #expect(PersonalRecord.set(by: [set(nil, 8)], over: ExerciseBests())
                == [.reps(8, previous: nil)])
        #expect(PersonalRecord.set(by: [set(90, 10), set(0, 12)], over: ExerciseBests())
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
