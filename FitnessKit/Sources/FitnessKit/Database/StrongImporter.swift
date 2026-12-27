import Foundation
import GRDB

public struct ImportSummary: Equatable, Sendable {
    public var workoutsImported: Int
    public var workoutsSkipped: Int
    public var setsImported: Int
    public var exercisesCreated: Int
}

/// Writes parsed Strong workouts into the database. Idempotent: a workout whose
/// (startedAt, name) already exists is skipped, so re-running an import is safe.
public enum StrongImporter {
    @discardableResult
    public static func run(_ workouts: [ImportedWorkout], into dbQueue: DatabaseQueue) throws -> ImportSummary {
        try dbQueue.write { db in
            var summary = ImportSummary(workoutsImported: 0, workoutsSkipped: 0,
                                        setsImported: 0, exercisesCreated: 0)

            var exerciseIds: [String: String] = [:]
            // Exercises the user already had also match ignoring case, so
            // creating "sled push" and importing "Sled Push" gives one.
            var existingIdsIgnoringCase: [String: String] = [:]
            // First match wins: exercises in use before deleted ones, and
            // current names before the ones they had before a rename.
            let existing = try ExerciseRecord.fetchAll(db)
            let active = existing.filter { $0.archivedAt == nil }
            for exercise in active { exerciseIds[exercise.name] = exercise.id }
            for group in [active, existing.filter { $0.archivedAt != nil }] {
                let names = group.map { ($0.name, $0.id) }
                    + group.compactMap { exercise in exercise.originalName.map { ($0, exercise.id) } }
                for (name, id) in names {
                    let key = ExerciseStore.matchKey(name)
                    if existingIdsIgnoringCase[key] == nil { existingIdsIgnoringCase[key] = id }
                }
            }

            for workout in workouts {
                let exists = try WorkoutRecord
                    .filter(Column("startedAt") == workout.startedAt && Column("name") == workout.name)
                    .fetchCount(db) > 0
                if exists {
                    summary.workoutsSkipped += 1
                    continue
                }

                let finishedAt = workout.durationSeconds.map {
                    workout.startedAt.addingTimeInterval(TimeInterval($0))
                }
                let workoutRecord = WorkoutRecord(name: workout.name,
                                                  startedAt: workout.startedAt,
                                                  finishedAt: finishedAt,
                                                  notes: workout.notes)
                try workoutRecord.insert(db)
                summary.workoutsImported += 1

                for (index, exercise) in workout.exercises.enumerated() {
                    let exerciseId: String
                    if let id = exerciseIds[exercise.name]
                        ?? existingIdsIgnoringCase[ExerciseStore.matchKey(exercise.name)] {
                        exerciseId = id
                    } else {
                        let sets = workouts.flatMap(\.exercises).filter { $0.name == exercise.name }
                            .flatMap(\.sets)
                            .map { SetNumbers(weight: $0.weight, reps: $0.reps,
                                              seconds: $0.seconds, distance: $0.distance) }
                        let record = ExerciseRecord(
                            name: exercise.name,
                            kind: ExerciseKind.inferTimed(name: exercise.name, loggedSets: sets)
                                ?? ExerciseKind.infer(fromStrongName: exercise.name))
                        try record.insert(db)
                        exerciseIds[exercise.name] = record.id
                        exerciseId = record.id
                        summary.exercisesCreated += 1
                    }

                    let item = WorkoutItemRecord(workoutId: workoutRecord.id,
                                                 exerciseId: exerciseId,
                                                 position: index + 1,
                                                 restSeconds: exercise.restSeconds)
                    try item.insert(db)

                    for set in exercise.sets {
                        try WorkoutSetRecord(workoutItemId: item.id,
                                             position: set.position,
                                             isWarmup: set.isWarmup,
                                             weight: set.weight,
                                             reps: set.reps,
                                             seconds: set.seconds,
                                             distance: set.distance,
                                             notes: set.notes,
                                             completedAt: workout.startedAt).insert(db)
                        summary.setsImported += 1
                    }
                }
                try ExerciseStore.restoreLogged(in: workoutRecord, db: db)
            }
            return summary
        }
    }
}
