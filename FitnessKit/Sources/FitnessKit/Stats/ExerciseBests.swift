import Foundation

/// The number a set is judged by.
public enum RecordAxis: Sendable {
    case e1RM, reps, seconds, distance
}

/// The best working sets on each axis, for one exercise. Warm-ups never count.
public struct ExerciseBests: Equatable, Sendable {
    public var e1RM: Double?
    /// The most reps in any set, weighted ones included.
    public var reps: Int?
    /// The longest time of any set, ones with a distance included.
    public var seconds: Double?
    public var distance: Double?

    public init(e1RM: Double? = nil, reps: Int? = nil,
                seconds: Double? = nil, distance: Double? = nil) {
        self.e1RM = e1RM
        self.reps = reps
        self.seconds = seconds
        self.distance = distance
    }

    public init(of sets: some Sequence<some RecordScorable>) {
        for set in sets where !set.isWarmup {
            e1RM = Self.larger(e1RM, set.e1RM)
            reps = Self.larger(reps, set.reps)
            seconds = Self.larger(seconds, set.seconds)
            distance = Self.larger(distance, set.distance)
        }
    }

    public mutating func merge(_ other: ExerciseBests) {
        e1RM = Self.larger(e1RM, other.e1RM)
        reps = Self.larger(reps, other.reps)
        seconds = Self.larger(seconds, other.seconds)
        distance = Self.larger(distance, other.distance)
    }

    public func value(on axis: RecordAxis) -> Double? {
        switch axis {
        case .e1RM: e1RM
        case .reps: reps.map(Double.init)
        case .seconds: seconds
        case .distance: distance
        }
    }

    /// The axis that says the most about this kind of exercise, out of those
    /// with something logged.
    public func leadingAxis(for kind: ExerciseKind) -> RecordAxis? {
        let order: [RecordAxis] = switch kind {
        case .cardio: [.distance, .seconds, .e1RM, .reps]
        case .duration: [.seconds, .distance, .e1RM, .reps]
        case .barbell, .dumbbell, .machine, .bodyweight: [.e1RM, .reps, .seconds, .distance]
        }
        return order.first { (value(on: $0) ?? 0) > 0 }
    }

    /// One set against these bests, for the intensity ring. Nil without a best
    /// to compare with.
    public func ratio(of set: some RecordScorable) -> Double? {
        guard let (axis, value) = set.score, let best = self.value(on: axis), best > 0 else { return nil }
        return value / best
    }

    /// A whole session against these bests.
    public func ratio(of session: ExerciseBests, kind: ExerciseKind) -> Double? {
        guard let axis = session.leadingAxis(for: kind), let value = session.value(on: axis),
              let best = self.value(on: axis), best > 0 else { return nil }
        return value / best
    }

    private static func larger<T: Comparable>(_ a: T?, _ b: T?) -> T? {
        guard let a, let b else { return a ?? b }
        return max(a, b)
    }
}
