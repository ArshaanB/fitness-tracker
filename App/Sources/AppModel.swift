import Foundation
import FitnessKit
import GRDB
import Observation
import WidgetKit

@MainActor
@Observable
final class AppModel {
    enum LoadState {
        case loading
        case ready
        case failed(String)
    }

    struct MonthSection: Identifiable {
        let id: String
        let title: String
        let workoutCount: Int
        let totalSeconds: Int
        let workouts: [LoadedWorkout]
    }

    private(set) var state: LoadState = .loading
    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    private(set) var monthSections: [MonthSection] = []
    private(set) var recordsByWorkoutId: [String: WorkoutRecords] = [:]
    private(set) var exercises: [ExerciseHistory] = []  // sorted by last done, most recent first
    private(set) var bestsByExerciseId: [String: ExerciseBests] = [:]
    /// Every exercise in the database, logged or not. Includes deleted ones
    /// that past workouts still name.
    private(set) var exerciseRecords: [ExerciseRecord] = []
    /// Bumped by every exercise added or changed outside a reload.
    @ObservationIgnored private var exerciseWrites = 0
    /// What the Exercises tab shows.
    var listedExercises: [ExerciseHistory] {
        ExerciseHistory.listed(exercises, records: exerciseRecords)
    }
    var exerciseRecordsById: [String: ExerciseRecord] {
        Dictionary(uniqueKeysWithValues: exerciseRecords.map { ($0.id, $0) })
    }
    private(set) var lastRestByExerciseId: [String: Int] = [:]
    private(set) var templates: [TemplateSummary] = []
    private(set) var workoutsAscending: [LoadedWorkout] = []
    private(set) var workoutsById: [String: LoadedWorkout] = [:]
    private(set) var weeklyGoal = 3
    private(set) var unit: WeightUnit = .lbs
    private(set) var bodyWeights: [BodyWeightRecord] = []
    // Weekly consistency stats, computed once per reload instead of per render
    // (they walk all 736 workouts through Calendar math).
    private(set) var weekBuckets: [WeekBucket] = []
    private(set) var currentStreak = 0
    private(set) var weeklyAverage = 0.0
    private(set) var db: DatabaseQueue?
    /// True while a restore replaces the database. The whole app is disabled
    /// meanwhile, so nothing can be logged into data that's being replaced.
    private(set) var isRestoring = false

    func bootstrap() async {
        do {
            let start = Date()
            let db = try await Task.detached(priority: .userInitiated) {
                try Self.openAndSeed()
            }.value
            self.db = db
            #if DEBUG
            print("[boot] openAndSeed took \(Date().timeIntervalSince(start))s")
            #endif
            try await reload()
            #if DEBUG
            print("[boot] total bootstrap took \(Date().timeIntervalSince(start))s")
            #endif
        } catch {
            state = .failed("\(error)")
        }
    }

    /// Reloads history-derived state; call after finishing a workout or editing
    /// templates so records, rings, and lists reflect the database.
    func reload() async throws {
        guard let db else { return }
        // Before the slow part: the phone is often locked right after a
        // workout is finished, and the widget reads the database's data, not
        // this model's.
        publishWidgetSnapshot()
        let writesBefore = exerciseWrites
        let result = try await Task.detached(priority: .userInitiated) {
            try Self.loadEverything(db: db)
        }.value
        monthSections = result.sections
        recordsByWorkoutId = result.records
        exercises = result.exercises
        bestsByExerciseId = result.bests
        // An exercise changed while this load ran isn't right in its result.
        exerciseRecords = exerciseWrites == writesBefore
            ? result.exerciseRecords : try ExerciseStore.all(from: db)
        lastRestByExerciseId = result.lastRest
        templates = exerciseWrites == writesBefore
            ? result.templates : try TemplateStore.loadAll(from: db)
        workoutsAscending = result.workoutsAscending
        workoutsById = Dictionary(uniqueKeysWithValues: result.workoutsAscending.map { ($0.id, $0) })
        weeklyGoal = result.weeklyGoal
        unit = WeightUnit(rawValue: result.unit) ?? .lbs
        Format.unit = unit
        bodyWeights = result.bodyWeights
        weekBuckets = WeeklyStats.weekBuckets(workoutsAscending: result.workoutsAscending, weeks: 12)
        currentStreak = WeeklyStats.currentStreak(workoutsAscending: result.workoutsAscending,
                                                  goal: result.weeklyGoal)
        weeklyAverage = WeeklyStats.averagePerWeek(workoutsAscending: result.workoutsAscending, weeks: 12)
        state = .ready
    }

    /// The records a session has to beat: all of them when it is live, the ones
    /// that stood before it when it is a past workout being edited.
    func bests(for session: WorkoutSessionModel) -> [String: ExerciseBests] {
        guard session.isEditor, let id = session.workoutId else { return bestsByExerciseId }
        return Stats.bests(before: session.startedAt, excluding: id, workoutsAscending: workoutsAscending)
    }

    func setWeeklyGoal(_ goal: Int) {
        guard let db else { return }
        try? SettingsStore.setWeeklyGoal(goal, in: db)
        weeklyGoal = max(1, min(goal, 7))
        currentStreak = WeeklyStats.currentStreak(workoutsAscending: workoutsAscending, goal: weeklyGoal)
        publishWidgetSnapshot()
    }

    func setUnit(_ newUnit: WeightUnit) {
        guard let db else { return }
        try? SettingsStore.setUnit(newUnit.rawValue, in: db)
        unit = newUnit
        Format.unit = newUnit
        // Format.unit is a plain static, invisible to Observation; views on
        // other tabs keep stale labels until observed state changes.
        refresh()
    }

    func logBodyWeight(_ weight: Double) {
        guard let db else { return }
        try? BodyWeightStore.log(weight: weight, in: db)
        bodyWeights = (try? BodyWeightStore.all(from: db)) ?? bodyWeights
        publishWidgetSnapshot()
    }

    /// Deletes a logged workout and everything in it (items, sets), then
    /// recomputes records and stats.
    func deleteWorkout(id: String) {
        guard let db else { return }
        try? SessionStore.discard(workoutId: id, in: db)
        refresh()
    }

    func deleteBodyWeight(id: String) {
        guard let db else { return }
        try? BodyWeightStore.delete(id: id, in: db)
        bodyWeights.removeAll { $0.id == id }
        publishWidgetSnapshot()
    }

    // MARK: - Home Screen widget

    /// Nil when the build isn't signed with the App Group; the app then works
    /// as usual and the widget stays empty.
    @ObservationIgnored private let widgetSnapshotWriter = WidgetSnapshot.sharedFileURL
        .map(WidgetSnapshotWriter.init)

    /// Hands the widget the latest data, in the background. A failure only
    /// leaves the widget out of date; logging never waits for it.
    private func publishWidgetSnapshot() {
        guard let db, let widgetSnapshotWriter else { return }
        Task.detached(priority: .userInitiated) {
            do {
                if try await widgetSnapshotWriter.write(from: db) {
                    WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.widgetKind)
                }
            } catch {
                #if DEBUG
                print("[widget] snapshot failed: \(error)")
                #endif
            }
        }
    }

    /// Imports a Strong CSV chosen in the file picker. Idempotent — re-importing
    /// the same export skips existing workouts.
    func importStrongCSV(from url: URL) async -> String {
        guard let db else { return "Database not ready." }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let summary = try await Task.detached(priority: .userInitiated) {
                try StrongImporter.run(try StrongImport.parse(csv: text), into: db)
            }.value
            try? await reload()
            return "Imported \(summary.workoutsImported) workouts (\(summary.workoutsSkipped) already present)."
        } catch {
            return "Import failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Backup file

    func exportBackup() async throws -> Data {
        guard let db else { throw CocoaError(.fileNoSuchFile) }
        return try await Task.detached(priority: .userInitiated) {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("export-\(UUID().uuidString).sqlite")
            defer { try? FileManager.default.removeItem(at: file) }
            try DatabaseBackup.export(from: db, to: file)
            return try Data(contentsOf: file)
        }.value
    }

    /// Copies a picked file into the app (access to the original ends with
    /// the picker) and checks that it's a backup that can be restored.
    func openBackup(_ url: URL) async throws -> (copy: URL, summary: DatabaseBackup.Summary) {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-\(UUID().uuidString).sqlite")
            try FileManager.default.copyItem(at: url, to: copy)
            do {
                return (copy, try DatabaseBackup.inspect(copy))
            } catch {
                Self.discardPickedBackup(copy)
                throw error
            }
        }.value
    }

    nonisolated static func discardPickedBackup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Replaces all local data with a file from `openBackup`. What was here
    /// before is kept next to the database as before-restore-<time>.sqlite, a
    /// new file each time so a second restore can't destroy the first copy.
    func restoreBackup(from url: URL) async throws -> DatabaseBackup.Summary {
        guard let db else { throw CocoaError(.fileNoSuchFile) }
        isRestoring = true
        defer { isRestoring = false }
        let summary = try await Task.detached(priority: .userInitiated) {
            defer { Self.discardPickedBackup(url) }
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                      in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let time = Date().formatted(.verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                locale: Locale(identifier: "en_US_POSIX"), timeZone: .current,
                calendar: Calendar(identifier: .gregorian)))
            return try DatabaseBackup.restore(
                from: url, into: db,
                safetyCopy: support.appendingPathComponent("before-restore-\(time).sqlite"))
        }.value
        try await reload()
        return summary
    }

    /// Creates an exercise by name, or brings back a deleted one. Throws
    /// ExerciseStore.CreateError when the name is taken.
    func createExercise(name: String, kind: ExerciseKind) throws -> ExerciseRecord {
        guard let db else { throw CocoaError(.fileNoSuchFile) }
        let record = try ExerciseStore.create(name: name, kind: kind, in: db)
        let restored = exerciseRecords.contains { $0.id == record.id }
        exerciseRecords.removeAll { $0.id == record.id }
        exerciseRecords.append(record)
        exerciseWrites += 1
        // Past workouts show the spelling just typed.
        if restored { refresh() }
        return record
    }

    /// Renames one of the user's own exercises everywhere, past workouts
    /// included. Throws ExerciseStore.CreateError or EditError.
    func renameExercise(id: String, to name: String) throws -> ExerciseRecord {
        guard let db else { throw CocoaError(.fileNoSuchFile) }
        let record = try ExerciseStore.rename(id: id, to: name, in: db)
        if let index = exerciseRecords.firstIndex(where: { $0.id == id }) {
            exerciseRecords[index] = record
        }
        exerciseWrites += 1
        refresh()
        return record
    }

    /// Deletes one of the user's own exercises. Logged workouts keep it.
    func deleteExercise(id: String) throws {
        guard let db else { throw CocoaError(.fileNoSuchFile) }
        try ExerciseStore.delete(id: id, in: db)
        exerciseWrites += 1
        exerciseRecords = try ExerciseStore.all(from: db)
        // Right away, so a template can't be started with a deleted exercise.
        templates = try TemplateStore.loadAll(from: db)
        refresh()
    }

    /// Turns picker choices into database exercises, adding a row for any
    /// built-in exercise being used for the first time.
    func resolve(_ choices: [ExerciseChoice]) -> [ExerciseRecord] {
        guard let db else { return [] }
        return choices.compactMap { choice in
            if let id = choice.exerciseId {
                return ExerciseRecord(id: id, name: choice.name, kind: choice.kind)
            }
            guard let record = try? ExerciseStore.resolve(name: choice.name, kind: choice.kind,
                                                          in: db) else { return nil }
            if !exerciseRecords.contains(where: { $0.id == record.id }) {
                exerciseRecords.append(record)
                exerciseWrites += 1
            }
            return record
        }
    }

    func refresh() {
        Task { try? await reload() }
    }

    func previousWorkingSets(exerciseId: String) -> [LoadedSet] {
        guard let db else { return [] }
        return (try? db.read { try SessionStore.previousWorkingSets(exerciseId: exerciseId, in: $0) }) ?? []
    }

    // MARK: - Loading

    private nonisolated static func openAndSeed() throws -> DatabaseQueue {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let db = try AppDatabase.open(at: support.appendingPathComponent("fitness.sqlite").path)
        #if DEBUG
        // Dev-only, explicit opt-in seed (SIMCTL_CHILD_SEED_CSV=1). An
        // unconditional seed made every install "have data", which killed the
        // cloud-restore path for real users.
        if ProcessInfo.processInfo.environment["SEED_CSV"] != nil,
           try db.read({ try WorkoutRecord.fetchCount($0) }) == 0,
           let url = Bundle.main.url(forResource: "strong_workouts", withExtension: "csv") {
            let text = try String(contentsOf: url, encoding: .utf8)
            try StrongImporter.run(try StrongImport.parse(csv: text), into: db)
        }
        #endif
        return db
    }

    private struct Loaded: Sendable {
        let sections: [MonthSection]
        let records: [String: WorkoutRecords]
        let exercises: [ExerciseHistory]
        let bests: [String: ExerciseBests]
        let exerciseRecords: [ExerciseRecord]
        let lastRest: [String: Int]
        let templates: [TemplateSummary]
        let workoutsAscending: [LoadedWorkout]
        let weeklyGoal: Int
        let unit: String
        let bodyWeights: [BodyWeightRecord]
    }

    private nonisolated static func loadEverything(db: DatabaseQueue) throws -> Loaded {
        let workouts = try HistoryStore.loadAll(from: db)  // ascending, finished + active
            .filter { $0.finishedAt != nil }
        let records = Stats.records(workoutsAscending: workouts)
        let histories = Stats.exerciseHistories(workoutsAscending: workouts, records: records)
            .sorted { ($0.lastDone ?? .distantPast) > ($1.lastDone ?? .distantPast) }
        let bests = Dictionary(uniqueKeysWithValues: histories.map { ($0.id, $0.bests) })

        var lastRest: [String: Int] = [:]
        for workout in workouts {
            for exercise in workout.exercises {
                if let rest = exercise.restSeconds {
                    lastRest[exercise.exerciseId] = rest
                }
            }
        }

        let calendar = Calendar.current
        let monthTitle: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "MMMM yyyy"
            return f
        }()
        var sections: [MonthSection] = []
        var monthKey = ""
        var monthTitleText = ""
        var monthWorkouts: [LoadedWorkout] = []
        var monthSeconds = 0
        func flushMonth() {
            guard !monthWorkouts.isEmpty else { return }
            sections.append(MonthSection(id: monthKey, title: monthTitleText,
                                         workoutCount: monthWorkouts.count,
                                         totalSeconds: monthSeconds,
                                         workouts: monthWorkouts))
        }
        for workout in workouts.reversed() {
            let comps = calendar.dateComponents([.year, .month], from: workout.startedAt)
            let key = "\(comps.year ?? 0)-\(comps.month ?? 0)"
            if key != monthKey {
                flushMonth()
                monthKey = key
                monthTitleText = monthTitle.string(from: workout.startedAt)
                monthWorkouts = []
                monthSeconds = 0
            }
            monthWorkouts.append(workout)
            monthSeconds += workout.durationSeconds ?? 0
        }
        flushMonth()

        let settings = try SettingsStore.load(from: db)
        return Loaded(sections: sections, records: records,
                      exercises: histories, bests: bests,
                      exerciseRecords: try ExerciseStore.all(from: db), lastRest: lastRest,
                      templates: try TemplateStore.loadAll(from: db),
                      workoutsAscending: workouts,
                      weeklyGoal: settings.weeklyGoal,
                      unit: settings.unit,
                      bodyWeights: try BodyWeightStore.all(from: db))
    }
}
