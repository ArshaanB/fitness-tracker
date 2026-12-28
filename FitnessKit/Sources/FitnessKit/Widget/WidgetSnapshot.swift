import Foundation
import GRDB

/// Everything the Home Screen widget knows. The app writes it as JSON to the
/// App Group container; the widget reads that file and never the database.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public struct BodyWeight: Codable, Sendable, Equatable {
        public let measuredAt: Date
        /// Always pounds, as stored. `unit` is only for display.
        public let pounds: Double

        public init(measuredAt: Date, pounds: Double) {
            self.measuredAt = measuredAt.wholeSecond
            self.pounds = pounds
        }
    }

    public static let appGroupId = "group.com.arshaanbhimani.fitnesstracker"
    public static let fileName = "widget-snapshot.json"
    public static let widgetKind = "WeightGymWidget"
    static let bodyWeightDays = 180

    public let version: Int
    public let generatedAt: Date
    public let unit: WeightUnit
    public let weeklyGoal: Int
    /// Ascending by date.
    public let bodyWeights: [BodyWeight]
    /// Start of every finished workout, ascending.
    public let workoutDates: [Date]

    /// The dates are cut to whole seconds, which is all the JSON holds, so a
    /// snapshot equals itself after being written and read back.
    init(generatedAt: Date, unit: WeightUnit, weeklyGoal: Int,
         bodyWeights: [BodyWeight], workoutDates: [Date]) {
        version = 1
        self.generatedAt = generatedAt.wholeSecond
        self.unit = unit
        self.weeklyGoal = weeklyGoal
        self.bodyWeights = bodyWeights
        self.workoutDates = workoutDates.map(\.wholeSecond)
    }

    /// Nil when the running target isn't signed with the App Group.
    public static var sharedFileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId)?
            .appendingPathComponent(fileName)
    }

    // MARK: - Building

    /// Reads the current data in one transaction, so the parts always match.
    public static func load(from dbQueue: DatabaseQueue, now: Date = Date(),
                            calendar: Calendar = .current) throws -> WidgetSnapshot {
        try dbQueue.read { db in
            let settings = try SettingsRecord.fetchOne(db, key: 1) ?? SettingsRecord()
            let workoutDates = try WorkoutRecord
                .filter(Column("finishedAt") != nil)
                .order(Column("startedAt"))
                .fetchAll(db).map(\.startedAt)
            let weights = try BodyWeightRecord.order(Column("measuredAt")).fetchAll(db)
            return WidgetSnapshot(
                generatedAt: now,
                unit: WeightUnit(rawValue: settings.unit) ?? .lbs,
                weeklyGoal: settings.weeklyGoal,
                bodyWeights: recent(weights, now: now, calendar: calendar)
                    .map { BodyWeight(measuredAt: $0.measuredAt, pounds: $0.weight) },
                workoutDates: workoutDates)
        }
    }

    /// The last 180 days, or just the latest weight when it's older than that.
    private static func recent(_ ascending: [BodyWeightRecord], now: Date,
                               calendar: Calendar) -> [BodyWeightRecord] {
        guard let cutoff = calendar.date(byAdding: .day, value: -bodyWeightDays, to: now) else {
            return ascending
        }
        let recent = ascending.filter { $0.measuredAt >= cutoff }
        return recent.isEmpty ? ascending.suffix(1) : recent
    }

    // MARK: - JSON

    public init(json: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self = try decoder.decode(WidgetSnapshot.self, from: json)
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }

    /// Equal in everything except `generatedAt`.
    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        version == other.version && unit == other.unit && weeklyGoal == other.weeklyGoal
            && bodyWeights == other.bodyWeights && workoutDates == other.workoutDates
    }
}

private extension Date {
    var wholeSecond: Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}

/// Writes the snapshot file. An actor, so writes take turns, and each one
/// reads the database when its turn comes: whichever runs last has the newest
/// data, in whatever order the writes were asked for.
public actor WidgetSnapshotWriter {
    private let fileURL: URL
    private var lastWritten: WidgetSnapshot?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Returns whether the widget should reload: anything but `generatedAt`
    /// changed, or this is the first write since launch. The app may have been
    /// stopped last time after the write but before the reload.
    public func write(from dbQueue: DatabaseQueue, now: Date = Date()) throws -> Bool {
        let snapshot = try WidgetSnapshot.load(from: dbQueue, now: now)
        try snapshot.json().write(to: fileURL, options: .atomic)
        defer { lastWritten = snapshot }
        return lastWritten.map { !snapshot.hasSameContent(as: $0) } ?? true
    }
}
