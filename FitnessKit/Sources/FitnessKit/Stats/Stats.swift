import Foundation

/// One exercise's complete story, derived from workout history.
public struct ExerciseHistory: Identifiable, Sendable {
    public struct Session: Identifiable, Sendable {
        public let id: String  // workout id
        public let date: Date
        public let sets: [LoadedSet]
        public let bests: ExerciseBests
        public let volume: Double
        public let heaviest: Double?
    }

    public let id: String  // exercise id
    public let name: String
    public let kind: ExerciseKind
    public let sessions: [Session]  // ascending by date

    public let bests: ExerciseBests
    public let heaviestWeight: Double?
    /// The set behind the best estimated 1RM.
    public let bestSet: (weight: Double, reps: Int)?

    public var leadingAxis: RecordAxis? { bests.leadingAxis(for: kind) }

    public var lastDone: Date? { sessions.last?.date }
    public var sessionCount: Int { sessions.count }

    /// What the Exercises tab lists: logged exercises in the order given, then
    /// the user's own never-logged ones, A to Z. Deleted ones are left out.
    public static func listed(_ histories: [ExerciseHistory],
                              records: [ExerciseRecord]) -> [ExerciseHistory] {
        let archivedIds = Set(records.filter { $0.archivedAt != nil }.map(\.id))
        let loggedIds = Set(histories.map(\.id))
        let unlogged = records
            .filter { $0.archivedAt == nil && !loggedIds.contains($0.id) && $0.isCustom }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(ExerciseHistory.init(unlogged:))
        return histories.filter { !archivedIds.contains($0.id) } + unlogged
    }
}

extension ExerciseHistory {
    public init(unlogged record: ExerciseRecord) {
        self.init(id: record.id, name: record.name,
                  kind: record.exerciseKind,
                  sessions: [], bests: ExerciseBests(), heaviestWeight: nil, bestSet: nil)
    }
}

public enum Stats {
    /// Number of PRs (see `PersonalRecord`) each workout set, keyed by workout id.
    public static func prCounts(workoutsAscending workouts: [LoadedWorkout]) -> [String: Int] {
        var bests: [String: ExerciseBests] = [:]
        var counts: [String: Int] = [:]
        for workout in workouts {
            // An exercise can appear twice in one workout; score it once.
            for (id, items) in Dictionary(grouping: workout.exercises, by: \.exerciseId) {
                let sets = items.flatMap(\.sets)
                let records = PersonalRecord.set(by: sets, over: bests[id] ?? ExerciseBests())
                if !records.isEmpty { counts[workout.id, default: 0] += records.count }
                bests[id, default: ExerciseBests()].merge(ExerciseBests(of: sets))
            }
        }
        return counts
    }

    public static func exerciseHistories(workoutsAscending workouts: [LoadedWorkout]) -> [ExerciseHistory] {
        struct Builder {
            var name: String
            var kind: ExerciseKind
            var sessions: [ExerciseHistory.Session] = []
        }
        var builders: [String: Builder] = [:]
        var order: [String] = []

        for workout in workouts {
            for exercise in workout.exercises {
                if builders[exercise.exerciseId] == nil {
                    builders[exercise.exerciseId] = Builder(name: exercise.name, kind: exercise.kind)
                    order.append(exercise.exerciseId)
                }
                let volume = exercise.sets.reduce(0) { $0 + ($1.weight ?? 0) * Double($1.reps ?? 0) }
                let workingSets = exercise.sets.filter { !$0.isWarmup }
                builders[exercise.exerciseId]?.sessions.append(
                    ExerciseHistory.Session(id: workout.id,
                                            date: workout.startedAt,
                                            sets: exercise.sets,
                                            bests: exercise.bests,
                                            volume: volume,
                                            heaviest: workingSets.compactMap(\.weight).max()))
            }
        }

        return order.compactMap { id in
            guard let builder = builders[id] else { return nil }
            // Records only ever come from working sets.
            let allSets = builder.sessions.flatMap(\.sets).filter { !$0.isWarmup }
            let bestSet = allSets
                .compactMap { set -> (Double, Int, Double)? in
                    guard let w = set.weight, let r = set.reps, let e = set.e1RM else { return nil }
                    return (w, r, e)
                }
                .max { $0.2 < $1.2 }
            return ExerciseHistory(
                id: id,
                name: builder.name,
                kind: builder.kind,
                sessions: builder.sessions,
                bests: ExerciseBests(of: allSets),
                heaviestWeight: allSets.compactMap(\.weight).max(),
                bestSet: bestSet.map { ($0.0, $0.1) })
        }
    }
}
