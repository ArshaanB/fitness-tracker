import Foundation

/// What an exercise is done with, or for the last two, how it is measured.
/// Stored as text; an older build reads a kind it doesn't know as bodyweight.
public enum ExerciseKind: String, Codable, Sendable, CaseIterable {
    case barbell
    case dumbbell
    case machine
    case bodyweight
    /// Distance and time: runs, rides, rows.
    case cardio
    /// Time only: planks, stretching.
    case duration

    /// Logged by the clock rather than as weight × reps.
    public var isTimed: Bool { self == .cardio || self == .duration }

    /// Infers equipment from Strong's naming convention, e.g. "Bench Press (Barbell)",
    /// "Triceps Extension (Cable)", "Pull Up".
    public static func infer(fromStrongName name: String) -> ExerciseKind {
        if name.contains("(Barbell)") || name.contains("(Smith Machine)") { return .barbell }
        if name.contains("(Dumbbell)") { return .dumbbell }
        if name.contains("(Cable)") || name.contains("(Machine") || name.contains("(Band)")
            || name.contains("(Treadmill)") || name.contains("(Plate Loaded)") {
            return .machine
        }
        return .bodyweight
    }

    /// `.cardio` or `.duration` when the exercise is one: the built-in list
    /// says so, or most of its logged sets have a time or distance and no
    /// weight or reps. Nil for everything logged as weight and reps.
    static func inferTimed(name: String, loggedSets: some Collection<SetNumbers>) -> ExerciseKind? {
        let key = ExerciseStore.matchKey(name)
        if let entry = ExerciseCatalog.entries.first(where: { ExerciseStore.matchKey($0.name) == key }) {
            return entry.kind.isTimed ? entry.kind : nil
        }
        let filled = loggedSets.filter { !$0.isEmpty }
        let timed = filled.filter { $0.isTimed && ($0.weight ?? 0) <= 0 && ($0.reps ?? 0) <= 0 }
        guard timed.count * 2 > filled.count else { return nil }
        return timed.contains { ($0.distance ?? 0) > 0 } ? .cardio : .duration
    }
}
