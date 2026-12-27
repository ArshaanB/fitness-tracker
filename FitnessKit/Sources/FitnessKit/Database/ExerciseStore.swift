import Foundation
import GRDB

public enum ExerciseStore {
    public enum CreateError: Error, Equatable {
        case emptyName
        /// Carries the existing exercise's own spelling, for the message.
        case alreadyExists(String)
    }

    public static func all(from dbQueue: DatabaseQueue) throws -> [ExerciseRecord] {
        try dbQueue.read { try ExerciseRecord.fetchAll($0) }
    }

    /// Creates an exercise the user named themselves. Names are unique ignoring
    /// case, in the database and against the built-in catalog.
    @discardableResult
    public static func create(name: String, kind: ExerciseKind,
                              in dbQueue: DatabaseQueue) throws -> ExerciseRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CreateError.emptyName }
        return try dbQueue.write { db in
            if let existing = try find(trimmed, in: db) {
                throw CreateError.alreadyExists(existing.name)
            }
            if let entry = ExerciseCatalog.entries.first(where: { isSame($0.name, trimmed) }) {
                throw CreateError.alreadyExists(entry.name)
            }
            let record = ExerciseRecord(name: trimmed, kind: kind)
            try record.insert(db)
            return record
        }
    }

    /// The database row for a catalog exercise, written on first use.
    public static func resolve(name: String, kind: ExerciseKind,
                               in dbQueue: DatabaseQueue) throws -> ExerciseRecord {
        try dbQueue.write { db in
            if let existing = try find(name, in: db) { return existing }
            let record = ExerciseRecord(name: name, kind: kind)
            try record.insert(db)
            return record
        }
    }

    private static func find(_ name: String, in db: Database) throws -> ExerciseRecord? {
        let records = try ExerciseRecord.fetchAll(db)
        // An exact match wins: an imported library may hold two spellings.
        return records.first { $0.name == name } ?? records.first { isSame($0.name, name) }
    }

    static func isSame(_ a: String, _ b: String) -> Bool {
        matchKey(a) == matchKey(b)
    }

    /// Names compare ignoring case and the curly apostrophe iOS types.
    static func matchKey(_ name: String) -> String {
        name.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
    }
}

/// What the exercise picker lists.
public struct ExerciseChoice: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: ExerciseKind
    public let sessionCount: Int
    /// Nil for a catalog exercise that has no database row yet.
    public let exerciseId: String?

    public func matches(search: String) -> Bool {
        search.isEmpty || ExerciseStore.matchKey(name).contains(ExerciseStore.matchKey(search))
    }

    /// The user's own exercises: logged ones in the order given (most recent
    /// first), then any that exist but were never logged, A to Z.
    public static func yours(records: [ExerciseRecord],
                             histories: [ExerciseHistory]) -> [ExerciseChoice] {
        let logged = histories.map {
            ExerciseChoice(id: $0.id, name: $0.name, kind: $0.kind,
                           sessionCount: $0.sessionCount, exerciseId: $0.id)
        }
        let loggedIds = Set(histories.map(\.id))
        let unlogged = records
            .filter { !loggedIds.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map {
                ExerciseChoice(id: $0.id, name: $0.name,
                               kind: ExerciseKind(rawValue: $0.kind) ?? .bodyweight,
                               sessionCount: 0, exerciseId: $0.id)
            }
        return logged + unlogged
    }

    /// Catalog exercises the user doesn't already have.
    public static func catalog(excluding records: [ExerciseRecord]) -> [ExerciseChoice] {
        let taken = Set(records.map { ExerciseStore.matchKey($0.name) })
        return ExerciseCatalog.entries
            .filter { !taken.contains(ExerciseStore.matchKey($0.name)) }
            .map {
                ExerciseChoice(id: "catalog:\($0.name)", name: $0.name, kind: $0.kind,
                               sessionCount: 0, exerciseId: nil)
            }
    }
}
