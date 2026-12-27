import Foundation

/// A set that can be measured against an exercise's records. Shared by logged
/// history and the live session so both follow the same PR rule.
public protocol RecordScorable {
    var isWarmup: Bool { get }
    var weight: Double? { get }
    var reps: Int? { get }
    var e1RM: Double? { get }
}

/// A record one workout set for one exercise.
public enum PersonalRecord: Equatable, Sendable {
    case estimatedOneRepMax(Double, previous: Double?)
    case reps(Int, previous: Int?)

    /// The records `sets` (one exercise, one workout) set over the bests that
    /// stood before that workout. Same axes as the intensity ring: weighted
    /// sets compete on estimated 1RM; bodyweight sets (weight empty or 0)
    /// compete on reps against the most reps ever done in any working set.
    /// Ties and warm-ups never count.
    ///
    /// A first-ever session counts, since it did set the record, but only
    /// once: its bodyweight sets add nothing if weighted sets already count.
    public static func set(by sets: some Sequence<some RecordScorable>,
                           bestE1RM: Double?, bestReps: Int?) -> [PersonalRecord] {
        // Timed sets can be stored with 0 reps, which is no record to beat.
        let bestReps = bestReps.flatMap { $0 > 0 ? $0 : nil }
        var topE1RM: Double?
        var topReps: Int?
        for set in sets where !set.isWarmup {
            if let e1RM = set.e1RM {
                topE1RM = max(topE1RM ?? 0, e1RM)
            } else if (set.weight ?? 0) <= 0, let reps = set.reps, reps > 0 {
                topReps = max(topReps ?? 0, reps)
            }
        }

        var records: [PersonalRecord] = []
        if let topE1RM, topE1RM > (bestE1RM ?? 0) {
            records.append(.estimatedOneRepMax(topE1RM, previous: bestE1RM))
        }
        if let topReps, topReps > (bestReps ?? 0), bestReps != nil || topE1RM == nil {
            records.append(.reps(topReps, previous: bestReps))
        }
        return records
    }
}
