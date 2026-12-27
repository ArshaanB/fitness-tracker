import Foundation

/// A set that can be measured against an exercise's records. Shared by logged
/// history and the live session so both follow the same PR rule.
public protocol RecordScorable {
    var isWarmup: Bool { get }
    var weight: Double? { get }
    var reps: Int? { get }
    var seconds: Double? { get }
    var distance: Double? { get }
    var e1RM: Double? { get }
}

extension RecordScorable {
    /// The one axis this set competes on. With reps: estimated 1RM when
    /// weighted, else reps (weight empty or 0). Without: distance, else time.
    public var score: (axis: RecordAxis, value: Double)? {
        if (reps ?? 0) <= 0 {
            if let distance, distance > 0 { return (.distance, distance) }
            if let seconds, seconds > 0 { return (.seconds, seconds) }
        }
        if let weight, weight > 0 { return e1RM.map { (.e1RM, $0) } }
        return reps.map { (.reps, Double($0)) }
    }
}

/// A record one workout set for one exercise.
public enum PersonalRecord: Equatable, Sendable {
    case estimatedOneRepMax(Double, previous: Double?)
    case reps(Int, previous: Int?)
    /// Miles.
    case distance(Double, previous: Double?)
    case duration(seconds: Double, previous: Double?)

    /// The records `sets` (one exercise, one workout) set over the bests that
    /// stood before that workout. Same axes as the intensity ring, see
    /// `RecordScorable.score`: a bodyweight set needs the most reps ever done in
    /// any working set, and a set with only a time needs the longest time ever.
    /// Ties and warm-ups never count.
    ///
    /// A first-ever session counts, since it did set the record, but only
    /// once: its bodyweight sets add nothing if weighted sets already count,
    /// nor its time-only sets if ones with a distance do.
    public static func set(by sets: some Sequence<some RecordScorable>,
                           over bests: ExerciseBests) -> [PersonalRecord] {
        var top: [RecordAxis: Double] = [:]
        for set in sets where !set.isWarmup {
            guard let (axis, value) = set.score else { continue }
            top[axis] = max(top[axis] ?? 0, value)
        }

        /// The new best and the one it beat. A stored 0 is no record to beat.
        func beaten(_ axis: RecordAxis, unlessFirstWith other: RecordAxis? = nil) -> (Double, Double?)? {
            let previous = bests.value(on: axis).flatMap { $0 > 0 ? $0 : nil }
            guard let value = top[axis], value > previous ?? 0 else { return nil }
            if previous == nil, let other, top[other] != nil { return nil }
            return (value, previous)
        }

        var records: [PersonalRecord] = []
        if let (value, previous) = beaten(.e1RM) {
            records.append(.estimatedOneRepMax(value, previous: previous))
        }
        if let (value, previous) = beaten(.reps, unlessFirstWith: .e1RM) {
            records.append(.reps(Int(value), previous: previous.map { Int($0) }))
        }
        if let (value, previous) = beaten(.distance) {
            records.append(.distance(value, previous: previous))
        }
        if let (value, previous) = beaten(.seconds, unlessFirstWith: .distance) {
            records.append(.duration(seconds: value, previous: previous))
        }
        return records
    }
}
