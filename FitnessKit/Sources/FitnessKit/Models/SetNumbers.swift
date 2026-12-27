import Foundation

/// The numbers typed into one set. Weight is stored in pounds, distance in miles.
public struct SetNumbers: Equatable, Sendable {
    public var weight: Double?
    public var reps: Int?
    public var seconds: Double?
    public var distance: Double?

    public init(weight: Double? = nil, reps: Int? = nil,
                seconds: Double? = nil, distance: Double? = nil) {
        self.weight = weight
        self.reps = reps
        self.seconds = seconds
        self.distance = distance
    }

    public var isEmpty: Bool {
        weight == nil && reps == nil && seconds == nil && distance == nil
    }

    /// Has a time or a distance and no reps, so the clock is what counts.
    public var isTimed: Bool {
        (reps ?? 0) <= 0 && ((seconds ?? 0) > 0 || (distance ?? 0) > 0)
    }

    /// Only what this kind of exercise has fields for. Used when copying an old
    /// set into a new one, so a run once logged as reps can't pass on numbers
    /// nobody can see or change.
    public func kept(for kind: ExerciseKind) -> SetNumbers {
        switch kind {
        case .cardio: SetNumbers(seconds: seconds, distance: distance)
        case .duration: SetNumbers(seconds: seconds)
        case .barbell, .dumbbell, .machine, .bodyweight: SetNumbers(weight: weight, reps: reps)
        }
    }

    /// The numbers after an edit. Values this kind has no field for, like the
    /// distance of a weighted carry, are kept, with one exception: a time or
    /// distance typed into a set once logged as reps replaces the reps, which
    /// would otherwise still count toward volume.
    public func edited(for kind: ExerciseKind, _ change: (inout SetNumbers) -> Void) -> SetNumbers {
        var new = self
        change(&new)
        if new != self, kind.isTimed, !new.kept(for: kind).isEmpty { new.reps = nil }
        return new
    }
}
