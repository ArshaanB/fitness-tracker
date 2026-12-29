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
        /// Whether one of these sets holds a PR this workout set.
        public let setRecord: Bool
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

/// What one workout did for the records.
public struct WorkoutRecords: Equatable, Sendable {
    /// The sets that hold a PR (see `PersonalRecord`), at most one per PR.
    public var setIds: Set<String> = []
    /// The bests that stood before the workout, for the exercises in it.
    public var bestsBefore: [String: ExerciseBests] = [:]

    public init() {}

    public var prCount: Int { setIds.count }
}

public enum Stats {
    /// The PRs each workout set, keyed by workout id. The one source for PR
    /// counts and rainbow rings in history, so the two always agree.
    public static func records(workoutsAscending workouts: [LoadedWorkout]) -> [String: WorkoutRecords] {
        var bests: [String: ExerciseBests] = [:]
        var result: [String: WorkoutRecords] = [:]
        for workout in workouts {
            var records = WorkoutRecords()
            // An exercise can appear twice in one workout; score it once.
            for (id, items) in Dictionary(grouping: workout.exercises, by: \.exerciseId) {
                let sets = items.flatMap(\.sets)
                let before = bests[id] ?? ExerciseBests()
                records.bestsBefore[id] = before
                records.setIds.formUnion(PersonalRecord.held(by: sets, over: before).map(\.setId))
                bests[id, default: ExerciseBests()].merge(ExerciseBests(of: sets))
            }
            result[workout.id] = records
        }
        return result
    }

    /// The bests that stood before a workout that started at `date`, for every
    /// exercise. The workout itself is left out, wherever it is in history.
    public static func bests(before date: Date, excluding workoutId: String,
                             workoutsAscending workouts: [LoadedWorkout]) -> [String: ExerciseBests] {
        // At its own date, history's order decides between equal start times.
        let index = workouts.firstIndex { $0.id == workoutId && $0.startedAt == date }
        let earlier = index.map { workouts[..<$0] }
            ?? workouts.filter { $0.id != workoutId && $0.startedAt < date }[...]
        var bests: [String: ExerciseBests] = [:]
        for exercise in earlier.flatMap(\.exercises) {
            bests[exercise.exerciseId, default: ExerciseBests()].merge(exercise.bests)
        }
        return bests
    }

    /// Pass `records(workoutsAscending:)` of the same workouts if already computed.
    public static func exerciseHistories(workoutsAscending workouts: [LoadedWorkout],
                                         records: [String: WorkoutRecords]? = nil) -> [ExerciseHistory] {
        let records = records ?? Self.records(workoutsAscending: workouts)
        struct Builder {
            var name: String
            var kind: ExerciseKind
            var sessions: [ExerciseHistory.Session] = []
        }
        var builders: [String: Builder] = [:]
        var order: [String] = []

        for workout in workouts {
            let recordSetIds = records[workout.id]?.setIds ?? []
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
                                            heaviest: workingSets.compactMap(\.weight).max(),
                                            setRecord: exercise.sets.contains { recordSetIds.contains($0.id) }))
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
