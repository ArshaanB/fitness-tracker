import Foundation

/// A set that can be measured against an exercise's records. Shared by logged
/// history and the live session so both follow the same PR rule.
public protocol RecordScorable {
    var id: String { get }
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

/// A record and the one set that holds it.
public struct SetRecord: Equatable, Sendable {
    public let setId: String
    public let record: PersonalRecord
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
    ///
    /// Each record is held by one set: the best on its axis, the first of them
    /// if tied. A set competes on one axis, so it never holds two, and a
    /// workout's PR count is always its number of record-holding sets.
    public static func held(by sets: some Sequence<some RecordScorable>,
                            over bests: ExerciseBests) -> [SetRecord] {
        var top: [RecordAxis: (value: Double, setId: String)] = [:]
        for set in sets where !set.isWarmup {
            guard let (axis, value) = set.score, value > top[axis]?.value ?? 0 else { continue }
            top[axis] = (value, set.id)
        }

        var records: [SetRecord] = []
        /// Adds the new best and the one it beat. A stored 0 is no record to beat.
        func add(_ axis: RecordAxis, unlessFirstWith other: RecordAxis? = nil,
                 _ record: (Double, Double?) -> PersonalRecord) {
            let previous = bests.value(on: axis).flatMap { $0 > 0 ? $0 : nil }
            guard let (value, setId) = top[axis], value > previous ?? 0 else { return }
            if previous == nil, let other, top[other] != nil { return }
            records.append(SetRecord(setId: setId, record: record(value, previous)))
        }

        add(.e1RM) { .estimatedOneRepMax($0, previous: $1) }
        add(.reps, unlessFirstWith: .e1RM) { .reps(Int($0), previous: $1.map { Int($0) }) }
        add(.distance) { .distance($0, previous: $1) }
        add(.seconds, unlessFirstWith: .distance) { .duration(seconds: $0, previous: $1) }
        return records
    }
}
