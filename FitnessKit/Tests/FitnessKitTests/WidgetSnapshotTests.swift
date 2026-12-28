import Foundation
import GRDB
import Testing
@testable import FitnessKit

/// All values here are made up.
private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

/// A Thursday.
private let now = date(2026, 1, 15)

private func addWorkout(startedAt: Date, finished: Bool = true, in db: DatabaseQueue) throws {
    let record = WorkoutRecord(name: "Workout", startedAt: startedAt,
                               finishedAt: finished ? startedAt.addingTimeInterval(3600) : nil)
    try db.write { try record.insert($0) }
}

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString).json")
}

@Suite struct WidgetSnapshotTests {
    @Test func emptyDatabaseGivesEmptyLists() throws {
        let snapshot = try WidgetSnapshot.load(from: AppDatabase.inMemory(), now: now, calendar: utc)
        #expect(snapshot.version == 1)
        #expect(snapshot.unit == .lbs)
        #expect(snapshot.weeklyGoal == 3)
        #expect(snapshot.bodyWeights.isEmpty)
        #expect(snapshot.workoutDates.isEmpty)
    }

    @Test func jsonMatchesTheAgreedFormat() throws {
        let db = try AppDatabase.inMemory()
        try BodyWeightStore.log(weight: 150.5, at: date(2026, 1, 14, 7).addingTimeInterval(0.75), in: db)
        try addWorkout(startedAt: date(2026, 1, 12, 17), in: db)
        let json = try WidgetSnapshot.load(from: db, now: now.addingTimeInterval(0.6), calendar: utc).json()
        #expect(String(decoding: json, as: UTF8.self) == """
            {"bodyWeights":[{"measuredAt":"2026-01-14T07:00:00Z","pounds":150.5}],\
            "generatedAt":"2026-01-15T12:00:00Z","unit":"lbs","version":1,"weeklyGoal":3,\
            "workoutDates":["2026-01-12T17:00:00Z"]}
            """)
    }

    @Test func survivesBeingWrittenAndReadBack() throws {
        let db = try AppDatabase.inMemory()
        try BodyWeightStore.log(weight: 150.5, at: now.addingTimeInterval(-0.123), in: db)
        try addWorkout(startedAt: now.addingTimeInterval(-7200.987), in: db)
        let snapshot = try WidgetSnapshot.load(from: db, now: now.addingTimeInterval(0.999), calendar: utc)
        #expect(try WidgetSnapshot(json: snapshot.json()) == snapshot)
    }

    @Test func leavesOutTheWorkoutInProgressAndSortsTheRest() throws {
        let db = try AppDatabase.inMemory()
        try addWorkout(startedAt: date(2026, 1, 12), in: db)
        try addWorkout(startedAt: date(2016, 3, 1), in: db)
        try addWorkout(startedAt: now, finished: false, in: db)
        let snapshot = try WidgetSnapshot.load(from: db, now: now, calendar: utc)
        #expect(snapshot.workoutDates == [date(2016, 3, 1), date(2026, 1, 12)])
    }

    @Test func sendsTheLast180DaysOfWeightsInPounds() throws {
        let db = try AppDatabase.inMemory()
        try SettingsStore.setUnit("kg", in: db)
        try BodyWeightStore.log(weight: 152, at: now, in: db)
        try BodyWeightStore.log(weight: 160, at: now.addingTimeInterval(-181 * 86_400), in: db)
        try BodyWeightStore.log(weight: 155, at: now.addingTimeInterval(-180 * 86_400), in: db)
        let snapshot = try WidgetSnapshot.load(from: db, now: now, calendar: utc)
        #expect(snapshot.unit == .kg)
        #expect(snapshot.bodyWeights.map(\.pounds) == [155, 152])
    }

    @Test func sendsOnlyTheLatestWeightWhenAllAreOld() throws {
        let db = try AppDatabase.inMemory()
        try BodyWeightStore.log(weight: 160, at: date(2024, 1, 1), in: db)
        try BodyWeightStore.log(weight: 158, at: date(2024, 2, 1), in: db)
        let snapshot = try WidgetSnapshot.load(from: db, now: now, calendar: utc)
        #expect(snapshot.bodyWeights.map(\.pounds) == [158])
    }
}

@Suite struct WidgetSnapshotWriterTests {
    @Test func reportsAChangeOnlyWhenTheContentChanged() async throws {
        let db = try AppDatabase.inMemory()
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = WidgetSnapshotWriter(fileURL: file)
        try BodyWeightStore.log(weight: 150, at: now.addingTimeInterval(-0.4), in: db)

        #expect(try await writer.write(from: db, now: now))
        #expect(try await !writer.write(from: db, now: now.addingTimeInterval(60)))
        // Still written, with the new time.
        #expect(try WidgetSnapshot(json: Data(contentsOf: file)).generatedAt == now.addingTimeInterval(60))

        try SettingsStore.setWeeklyGoal(5, in: db)
        #expect(try await writer.write(from: db, now: now))
        try addWorkout(startedAt: now, in: db)
        #expect(try await writer.write(from: db, now: now))
        #expect(try WidgetSnapshot(json: Data(contentsOf: file)).workoutDates == [now])
    }

    @Test func firstWriteAfterLaunchAlwaysAsksForAReload() async throws {
        let db = try AppDatabase.inMemory()
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try await WidgetSnapshotWriter(fileURL: file).write(from: db, now: now))
        #expect(try await WidgetSnapshotWriter(fileURL: file).write(from: db, now: now))
    }

    @Test func overlappingWritesLeaveTheNewestData() async throws {
        let db = try AppDatabase.inMemory()
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = WidgetSnapshotWriter(fileURL: file)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for goal in [1, 2, 3, 4, 5, 6, 7, 2] {
                try SettingsStore.setWeeklyGoal(goal, in: db)
                group.addTask { _ = try await writer.write(from: db, now: now) }
            }
            try await group.waitForAll()
        }
        #expect(try WidgetSnapshot(json: Data(contentsOf: file)).weeklyGoal == 2)
    }

    @Test func replacesAnUnreadableFile() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not json".utf8).write(to: file)
        #expect(try await WidgetSnapshotWriter(fileURL: file).write(from: AppDatabase.inMemory(), now: now))
        #expect(try WidgetSnapshot(json: Data(contentsOf: file)).workoutDates.isEmpty)
    }
}

@Suite struct WeightTextTests {
    @Test func trimsAndConverts() {
        #expect(WeightUnit.lbs.weightText(185) == "185")
        #expect(WeightUnit.lbs.weightText(150.46) == "150.5")
        #expect(WeightUnit.kg.weightText(185) == "83.9")
    }

    @Test func survivesAMistypedHugeWeight() {
        #expect(WeightUnit.lbs.weightText(1e20) == "100000000000000000000")
    }
}

@Suite struct WeekCountTests {
    @Test func weekRunsFromMondayMidnightToTheNext() {
        let dates = [date(2026, 1, 11, 23), date(2026, 1, 12, 0), date(2026, 1, 18, 23), date(2026, 1, 19, 0)]
        #expect(WeeklyStats.count(dates, inWeekOf: now, calendar: utc) == 2)
        #expect(WeeklyStats.count(dates, inWeekOf: date(2026, 1, 19, 0), calendar: utc) == 1)
    }
}
