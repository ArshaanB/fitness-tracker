import Foundation

/// One exercise's complete story, derived from workout history.
public struct ExerciseHistory: Identifiable, Sendable {
    public struct Session: Identifiable, Sendable {
        public let id: String  // workout id
        public let date: Date
        public let sets: [LoadedSet]
        public let bestE1RM: Double?
        public let volume: Double
        public let heaviest: Double?
        /// Best working-set rep count — the record axis for bodyweight movements.
        public let bestReps: Int?
    }

    public let id: String  // exercise id
    public let name: String
    public let kind: ExerciseKind
    public let sessions: [Session]  // ascending by date

    public let bestE1RM: Double?
    public let heaviestWeight: Double?
    /// The set behind bestE1RM.
    public let bestSet: (weight: Double, reps: Int)?
    public let bestReps: Int?

    /// True when this exercise has no weighted history (pull-ups, push-ups…):
    /// records and rings run on reps instead of estimated 1RM.
    public var isRepOnly: Bool { bestE1RM == nil }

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
                  kind: ExerciseKind(rawValue: record.kind) ?? .bodyweight,
                  sessions: [], bestE1RM: nil, heaviestWeight: nil, bestSet: nil, bestReps: nil)
    }
}

public enum Stats {
    /// Number of PRs (see `PersonalRecord`) each workout set, keyed by workout id.
    public static func prCounts(workoutsAscending workouts: [LoadedWorkout]) -> [String: Int] {
        var bestE1RM: [String: Double] = [:]
        var bestReps: [String: Int] = [:]
        var counts: [String: Int] = [:]
        for workout in workouts {
            // An exercise can appear twice in one workout; score it once.
            for (id, items) in Dictionary(grouping: workout.exercises, by: \.exerciseId) {
                let sets = items.flatMap(\.sets).filter { !$0.isWarmup }
                let records = PersonalRecord.set(by: sets, bestE1RM: bestE1RM[id],
                                                 bestReps: bestReps[id])
                if !records.isEmpty { counts[workout.id, default: 0] += records.count }

                if let e1RM = sets.compactMap(\.e1RM).max() {
                    bestE1RM[id] = max(bestE1RM[id] ?? 0, e1RM)
                }
                if let reps = sets.compactMap(\.reps).max() {
                    bestReps[id] = max(bestReps[id] ?? 0, reps)
                }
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
                                            bestE1RM: exercise.bestE1RM,
                                            volume: volume,
                                            heaviest: workingSets.compactMap(\.weight).max(),
                                            bestReps: workingSets.compactMap(\.reps).max()))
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
                bestE1RM: allSets.compactMap(\.e1RM).max(),
                heaviestWeight: allSets.compactMap(\.weight).max(),
                bestSet: bestSet.map { ($0.0, $0.1) },
                bestReps: allSets.compactMap(\.reps).max())
        }
    }
}
