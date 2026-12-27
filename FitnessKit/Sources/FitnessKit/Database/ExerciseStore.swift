import Foundation
import GRDB

public enum ExerciseStore {
    public enum CreateError: Error, Equatable {
        case emptyName
        /// Carries the existing exercise's own spelling, for the message.
        case alreadyExists(String)
    }

    public enum EditError: Error, Equatable {
        case notFound
        /// Built-in exercises keep their names and can't be deleted.
        case builtIn
        /// The name belongs to an exercise the user deleted, whose past
        /// workouts still show it.
        case usedByDeleted(String)
    }

    public enum DeleteResult: Equatable, Sendable {
        /// Never logged, so the row is gone.
        case removed
        /// Logged workouts use it: hidden from lists, history untouched.
        case archived
    }

    public static func all(from dbQueue: DatabaseQueue) throws -> [ExerciseRecord] {
        try dbQueue.read { try ExerciseRecord.fetchAll($0) }
    }

    /// Creates an exercise the user named themselves. Names are unique ignoring
    /// case, in the database and against the built-in catalog. Reusing the name
    /// of a deleted exercise brings that one back, along with its history.
    @discardableResult
    public static func create(name: String, kind: ExerciseKind,
                              in dbQueue: DatabaseQueue) throws -> ExerciseRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CreateError.emptyName }
        return try dbQueue.write { db in
            if var existing = try find(trimmed, in: db) {
                guard existing.archivedAt != nil else {
                    throw CreateError.alreadyExists(existing.name)
                }
                existing.name = trimmed
                // The type decides which numbers a set shows and keeps, so a run
                // or plank with history stays one, whatever the sheet says.
                let staysTimed = existing.exerciseKind.isTimed || kind.isTimed
                if try !staysTimed || !isLogged(existing.id, in: db) {
                    existing.kind = kind.rawValue
                }
                existing.archivedAt = nil
                try existing.update(db)
                return existing
            }
            if let entry = ExerciseCatalog.entries.first(where: { isSame($0.name, trimmed) }) {
                throw CreateError.alreadyExists(entry.name)
            }
            let record = ExerciseRecord(name: trimmed, kind: kind)
            try record.insert(db)
            return record
        }
    }

    /// Renames one of the user's own exercises. Workouts and templates refer to
    /// it by id, so past ones show the new name too.
    @discardableResult
    public static func rename(id: String, to name: String,
                              in dbQueue: DatabaseQueue) throws -> ExerciseRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CreateError.emptyName }
        return try dbQueue.write { db in
            var record = try editable(id, in: db)
            guard record.name != trimmed else { return record }
            if let taken = try find(trimmed, excluding: id, in: db) {
                guard taken.archivedAt != nil else { throw CreateError.alreadyExists(taken.name) }
                if try !isLogged(taken.id, in: db) {
                    try taken.delete(db)  // its workouts have gone since
                } else if taken.name == trimmed || !isSame(record.name, trimmed) {
                    throw EditError.usedByDeleted(taken.name)
                }
                // Otherwise an import left two spellings, one since deleted,
                // and this only changes the case of the other.
            }
            if let entry = ExerciseCatalog.entries.first(where: { isSame($0.name, trimmed) }) {
                throw CreateError.alreadyExists(entry.name)
            }
            if record.originalName == nil { record.originalName = record.name }
            record.name = trimmed
            try record.update(db)
            return record
        }
    }

    /// Deletes one of the user's own exercises and takes it out of templates.
    /// No workout ever changes: if any uses it, the row is archived instead.
    @discardableResult
    public static func delete(id: String, at date: Date = Date(),
                              in dbQueue: DatabaseQueue) throws -> DeleteResult {
        try dbQueue.write { db in
            var record = try editable(id, in: db)
            try TemplateItemRecord.filter(Column("exerciseId") == id).deleteAll(db)
            if try isLogged(id, in: db) {
                record.archivedAt = date
                try record.update(db)
                return .archived
            }
            try record.delete(db)
            return .removed
        }
    }

    /// Doing a deleted exercise again (a repeated workout, a newer Strong
    /// import) brings it back to the lists. One deleted during or after the
    /// workout stays deleted.
    static func restoreLogged(in workout: WorkoutRecord, db: Database) throws {
        for var record in try ExerciseRecord.filter(Column("archivedAt") != nil).fetchAll(db) {
            guard let archivedAt = record.archivedAt, archivedAt < workout.startedAt,
                  try WorkoutItemRecord.filter(Column("workoutId") == workout.id
                      && Column("exerciseId") == record.id).fetchCount(db) > 0 else { continue }
            // Unless another spelling of it is in use: that would list two.
            if let twin = try find(record.name, excluding: record.id, in: db),
               twin.archivedAt == nil { continue }
            record.archivedAt = nil
            try record.update(db)
        }
    }

    private static func isLogged(_ id: String, in db: Database) throws -> Bool {
        try WorkoutItemRecord.filter(Column("exerciseId") == id).fetchCount(db) > 0
    }

    private static func editable(_ id: String, in db: Database) throws -> ExerciseRecord {
        guard let record = try ExerciseRecord.fetchOne(db, key: id) else { throw EditError.notFound }
        guard record.isCustom else { throw EditError.builtIn }
        return record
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

    private static func find(_ name: String, excluding id: String? = nil,
                             in db: Database) throws -> ExerciseRecord? {
        let matches = try ExerciseRecord.fetchAll(db).filter { $0.id != id && isSame($0.name, name) }
        // One still in use wins over a deleted one, then an exact match wins:
        // an imported library may hold two spellings.
        let active = matches.filter { $0.archivedAt == nil }
        return active.first { $0.name == name } ?? active.first
            ?? matches.first { $0.name == name } ?? matches.first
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
    /// first), then any that exist but were never logged, A to Z. Deleted
    /// ones are left out.
    public static func yours(records: [ExerciseRecord],
                             histories: [ExerciseHistory]) -> [ExerciseChoice] {
        let archivedIds = Set(records.filter { $0.archivedAt != nil }.map(\.id))
        let logged = histories.filter { !archivedIds.contains($0.id) }.map {
            ExerciseChoice(id: $0.id, name: $0.name, kind: $0.kind,
                           sessionCount: $0.sessionCount, exerciseId: $0.id)
        }
        let loggedIds = Set(histories.map(\.id))
        let unlogged = records
            .filter { !loggedIds.contains($0.id) && $0.archivedAt == nil }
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
