import Foundation
import FitnessKit
import GRDB
import Observation
import UserNotifications

/// Live workout state. Kept in memory for instant UI, written through to the
/// database on every mutation so the session survives app termination.
@MainActor
@Observable
final class WorkoutSessionModel {
    struct SessionSet: Identifiable, RecordScorable {
        let id: String
        var position: Int
        var isWarmup: Bool
        var weight: Double?
        var reps: Int?
        var seconds: Double?
        /// Miles.
        var distance: Double?
        /// From a Strong import. Not shown here, but saving must keep it.
        var notes: String?
        var completedAt: Date?
        /// Per-set rest override; nil = the exercise's rest timer.
        var restSeconds: Int?
        var completed: Bool { completedAt != nil }

        var numbers: SetNumbers {
            get { SetNumbers(weight: weight, reps: reps, seconds: seconds, distance: distance) }
            set { (weight, reps, seconds, distance)
                = (newValue.weight, newValue.reps, newValue.seconds, newValue.distance) }
        }

        var e1RM: Double? {
            guard let weight, let reps else { return nil }
            return Strength.estimatedOneRepMax(weight: weight, reps: reps)
        }
    }

    struct SessionExercise: Identifiable {
        let id: String  // workoutItem id
        let exerciseId: String
        var name: String
        let kind: ExerciseKind
        var position: Int
        var restSeconds: Int?
        var previous: [LoadedSet]
        var sets: [SessionSet]
        /// The records that stood before this workout.
        var bests: ExerciseBests

        var completedCount: Int { sets.filter(\.completed).count }
    }

    struct RestState {
        var exerciseName: String
        var endDate: Date
        var totalSeconds: Int
        /// "Incline Bench Press set 2 · 155 lbs × 3" — what to do when rest
        /// ends, shown in the pill and the notification.
        var nextText: String?
    }

    struct FinishPR: Identifiable {
        let exerciseId: String
        let name: String
        let record: PersonalRecord
        var id: String {
            switch record {
            case .estimatedOneRepMax: "\(exerciseId)-e1rm"
            case .reps: "\(exerciseId)-reps"
            case .distance: "\(exerciseId)-distance"
            case .duration: "\(exerciseId)-duration"
            }
        }
    }

    /// Editor mode: the same session machinery pointed at a FINISHED workout
    /// from History. Write-through edits, but no rest timers, no completion
    /// toggling, no finish/discard — and header fields become editable.
    let isEditor: Bool

    init(isEditor: Bool = false) {
        self.isEditor = isEditor
    }

    private(set) var workoutId: String?
    private(set) var name = ""
    private(set) var startedAt = Date()
    private(set) var finishedAt: Date?
    var durationSeconds: Int {
        Int((finishedAt ?? Date()).timeIntervalSince(startedAt))
    }
    var exercises: [SessionExercise] = []
    var expandedExerciseIds: Set<String> = []
    var rest: RestState?
    /// Whether the full-screen workout UI is showing. False while a live
    /// session is minimized to the floating bar so the rest of the app can be
    /// browsed. RootTabView owns the single fullScreenCover driven by this.
    var isPresented = false

    var isActive: Bool { workoutId != nil }
    var totalSets: Int { exercises.reduce(0) { $0 + $1.sets.count } }
    var completedSets: Int { exercises.reduce(0) { $0 + $1.completedCount } }
    var completedVolume: Double {
        var total: Double = 0
        for exercise in exercises {
            for set in exercise.sets where set.completed {
                let weight: Double = set.weight ?? 0
                let reps: Double = Double(set.reps ?? 0)
                total += weight * reps
            }
        }
        return total
    }

    /// One set scored against its exercise's record: e1RM for weighted sets;
    /// reps against the rep record for bodyweight sets (weight empty OR an
    /// explicit 0 — "just the machine / just me" still deserves a color);
    /// distance or time for cardio and timed ones.
    static func setRatio(_ set: SessionSet, in exercise: SessionExercise) -> Double? {
        exercise.bests.ratio(of: set)
    }

    /// Overall session intensity for the header ring: a live PROJECTION over
    /// every working set as planned — the ring assumes the entered weights and
    /// reps are what you'll lift, so it's colored from the first second and
    /// moves up or down as numbers are edited. The ring shows the mean of the
    /// per-set ratios: red < 70% — coasting below your records; yellow 70–90%
    /// — honest working weight; green ≥ 90% — pushing at your limits.
    /// Cardio stays out: a short warm-up run would drag a hard lifting session
    /// down to red.
    var sessionIntensity: Double? {
        var ratios: [Double] = []
        for exercise in exercises where exercise.kind != .cardio {
            for set in exercise.sets where !set.isWarmup {
                if let ratio = Self.setRatio(set, in: exercise) { ratios.append(ratio) }
            }
        }
        guard !ratios.isEmpty else { return nil }
        return ratios.reduce(0, +) / Double(ratios.count)
    }

    /// The PRs held by an exercise's completed sets, wherever it is listed in
    /// the workout. `planned` counts as completed too.
    private func records(for exercise: SessionExercise, planned: String? = nil) -> [SetRecord] {
        let sets = exercises.filter { $0.exerciseId == exercise.exerciseId }
            .flatMap(\.sets).filter { $0.completed || $0.id == planned }
        return PersonalRecord.held(by: sets, over: exercise.bests)
    }

    /// Whether a set holds a PR, or would once completed.
    func isRecord(_ set: SessionSet, in exercise: SessionExercise) -> Bool {
        records(for: exercise, planned: set.id).contains { $0.setId == set.id }
    }

    /// True once a COMPLETED working set holds a PR — never a tie, never
    /// merely planned numbers. For the overall ring only, so cardio stays out,
    /// as it does from the ring's average.
    var sessionHasPR: Bool {
        exercises.contains { $0.kind != .cardio && !records(for: $0).isEmpty }
    }

    /// Intensity over COMPLETED working sets only — the finish sheet's score,
    /// since uncompleted planned sets are discarded at finish and shouldn't
    /// drag the number down.
    var completedIntensity: Double? {
        var ratios: [Double] = []
        for exercise in exercises where exercise.kind != .cardio {
            for set in exercise.sets where !set.isWarmup && set.completed {
                if let ratio = Self.setRatio(set, in: exercise) { ratios.append(ratio) }
            }
        }
        guard !ratios.isEmpty else { return nil }
        return ratios.reduce(0, +) / Double(ratios.count)
    }

    /// The session ring wears rainbow only when a PR actually happened AND the
    /// session as a whole is in the green zone. One PR inside an otherwise-red
    /// workout stays a per-set celebration; the overall ring keeps telling the
    /// honest average. With only first-time exercises there is no average, and
    /// a PR alone decides.
    var sessionIsRecord: Bool {
        sessionHasPR && (sessionIntensity ?? 1) >= 0.9
    }

    /// True when the session has sat idle long enough that the app should offer
    /// to finish or discard it instead of silently resuming (PRD auto-timeout).
    var isStale: Bool {
        let lastActivity = exercises.flatMap(\.sets).compactMap(\.completedAt).max() ?? startedAt
        return Date().timeIntervalSince(lastActivity) > 6 * 3600
    }

    private var db: DatabaseQueue?
    private var pendingSaves: [String: Task<Void, Never>] = [:]

    func configure(db: DatabaseQueue) {
        self.db = db
    }

    // MARK: - Lifecycle

    func start(template: TemplateSummary?, name: String,
               bests: [String: ExerciseBests],
               exercises records: [String: ExerciseRecord]) {
        guard let db else { return }
        do {
            let started = try SessionStore.start(template: template, name: name, into: db)
            load(started, bests: bests, exercises: records)
        } catch {
            assertionFailure("start failed: \(error)")
        }
    }

    /// Re-performs a past workout: same exercises, sets prefilled with its
    /// lifts. Any in-progress session is replaced (callers confirm first).
    /// A repeat is a new day's work, so it gets a fresh name of its own.
    func startRepeating(_ workout: LoadedWorkout, name: String,
                        bests: [String: ExerciseBests],
                        exercises records: [String: ExerciseRecord]) {
        guard let db else { return }
        pendingSaves.values.forEach { $0.cancel() }
        pendingSaves = [:]
        clearRest()
        do {
            let started = try SessionStore.start(repeating: workout, name: name, into: db)
            load(started, bests: bests, exercises: records)
        } catch {
            assertionFailure("start repeating failed: \(error)")
        }
    }

    /// Returns true if an unfinished workout was found and loaded.
    @discardableResult
    func resumeIfNeeded(bests: [String: ExerciseBests],
                        exercises records: [String: ExerciseRecord]) -> Bool {
        guard let db, workoutId == nil else { return isActive }
        do {
            guard let id = try SessionStore.activeWorkoutId(in: db),
                  let started = try SessionStore.resume(workoutId: id, from: db) else { return false }
            load(started, bests: bests, exercises: records)
            return true
        } catch {
            return false
        }
    }

    private func load(_ started: SessionStore.StartedWorkout,
                      bests: [String: ExerciseBests],
                      exercises records: [String: ExerciseRecord]) {
        workoutId = started.workout.id
        name = started.workout.name
        startedAt = started.workout.startedAt
        finishedAt = started.workout.finishedAt
        exercises = started.exercises.map { exercise in
            SessionExercise(id: exercise.item.id,
                            exerciseId: exercise.item.exerciseId,
                            name: records[exercise.item.exerciseId]?.name ?? "Exercise",
                            kind: records[exercise.item.exerciseId]?.exerciseKind ?? .bodyweight,
                            position: exercise.item.position,
                            restSeconds: exercise.item.restSeconds,
                            // "Previous" is meaningless when editing history
                            // (it would often be this very workout).
                            previous: isEditor ? [] : exercise.previous,
                            sets: exercise.sets.map {
                                SessionSet(id: $0.id, position: $0.position, isWarmup: $0.isWarmup,
                                           weight: $0.weight, reps: $0.reps, seconds: $0.seconds,
                                           distance: $0.distance, notes: $0.notes,
                                           completedAt: $0.completedAt,
                                           restSeconds: $0.restSeconds)
                            },
                            bests: bests[exercise.item.exerciseId] ?? ExerciseBests())
        }
        if isEditor {
            // Editing: everything open, ready to change.
            expandedExerciseIds = Set(exercises.map(\.id))
            return
        }
        // Open on the first unfinished exercise; the user can expand more.
        if let focus = exercises.first(where: { $0.completedCount < $0.sets.count })?.id
            ?? exercises.first?.id {
            expandedExerciseIds = [focus]
        }
        restoreRestTimer()
    }

    // MARK: - History editor

    /// Loads a finished workout for editing. Returns false if it no longer exists.
    @discardableResult
    func loadForEditing(workoutId id: String,
                        bests: [String: ExerciseBests],
                        exercises records: [String: ExerciseRecord]) -> Bool {
        guard let db, isEditor else { return false }
        do {
            guard let started = try SessionStore.resume(workoutId: id, from: db) else { return false }
            load(started, bests: bests, exercises: records)
            return true
        } catch {
            return false
        }
    }

    /// Moving the workout to another date changes which records it had to beat.
    func setBests(_ bests: [String: ExerciseBests]) {
        for index in exercises.indices {
            exercises[index].bests = bests[exercises[index].exerciseId] ?? ExerciseBests()
        }
    }

    /// Set when a header edit could not be saved (shown as an alert).
    var editError: String?

    func rename(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEditor, !trimmed.isEmpty, trimmed != name else { return }
        let previous = name
        name = trimmed
        if !persistMeta() { name = previous }
    }

    /// Moves the workout in time and/or changes how long it lasted.
    func setTiming(startedAt newStart: Date, durationSeconds: Int) {
        guard isEditor else { return }
        let previous = (startedAt, finishedAt)
        startedAt = newStart
        finishedAt = newStart.addingTimeInterval(TimeInterval(max(durationSeconds, 60)))
        if !persistMeta() { (startedAt, finishedAt) = previous }
    }

    func toggleWarmup(exerciseId: String, setId: String) {
        guard let e = exercises.firstIndex(where: { $0.id == exerciseId }),
              let s = exercises[e].sets.firstIndex(where: { $0.id == setId }) else { return }
        exercises[e].sets[s].isWarmup.toggle()
        pendingSaves[setId]?.cancel()
        pendingSaves[setId] = nil
        persist(exercises[e].sets[s], itemId: exerciseId)
    }

    /// Returns false (and sets `editError`) when the change can't be saved.
    /// The one realistic cause: the schema keeps (startedAt, name) unique for
    /// import de-duplication, so an edit can't collide with another workout.
    private func persistMeta() -> Bool {
        guard let db, let workoutId else { return false }
        do {
            try SessionStore.updateWorkoutMeta(id: workoutId, name: name, startedAt: startedAt,
                                               finishedAt: finishedAt, in: db)
            return true
        } catch {
            editError = "Another workout already has this name and start time. Change one of them."
            return false
        }
    }

    /// Sets created while editing history are logged sets, not plans: they
    /// carry a completion time so finishing logic and stats treat them as real.
    /// One with no numbers yet isn't logged until some are typed.
    private func newSetCompletion(_ numbers: SetNumbers) -> Date? {
        guard isEditor, !numbers.isEmpty else { return nil }
        return finishedAt ?? startedAt
    }

    /// Sets added since the history editor opened. Erasing their numbers makes
    /// them unlogged again; sets that were already in history stay logged.
    @ObservationIgnored private var addedWhileEditing: Set<String> = []

    /// Closes the history editor: saves what is still debounced and drops sets
    /// that never got any numbers.
    func finishEditing() {
        guard isEditor, let db, let workoutId else { return }
        flushPendingSaves()
        try? SessionStore.removeUnloggedSets(workoutId: workoutId, in: db)
    }

    func finishSummary() -> (duration: Int, volume: Double, sets: Int, prs: [FinishPR]) {
        // An exercise can appear twice in one workout; score it once, in the
        // order it was first performed.
        var seen: Set<String> = []
        let prs = exercises.filter { seen.insert($0.exerciseId).inserted }.flatMap { exercise in
            records(for: exercise)
                .map { FinishPR(exerciseId: exercise.exerciseId, name: exercise.name, record: $0.record) }
        }
        return (Int(Date().timeIntervalSince(startedAt)), completedVolume, completedSets, prs)
    }

    func finish() {
        guard let db, let workoutId else { return }
        flushPendingSaves()
        try? SessionStore.finish(workoutId: workoutId, in: db)
        clearRest()
        reset()
    }

    func discard() {
        guard let db, let workoutId else { return }
        pendingSaves.values.forEach { $0.cancel() }
        pendingSaves = [:]
        try? SessionStore.discard(workoutId: workoutId, in: db)
        clearRest()
        reset()
    }

    private func reset() {
        workoutId = nil
        exercises = []
        expandedExerciseIds = []
        rest = nil
    }

    // MARK: - Set mutations (write-through)

    private func persist(_ set: SessionSet, itemId: String) {
        guard let db else { return }
        try? SessionStore.upsertSet(
            WorkoutSetRecord(id: set.id, workoutItemId: itemId, position: set.position,
                             isWarmup: set.isWarmup, weight: set.weight, reps: set.reps,
                             seconds: set.seconds, distance: set.distance, notes: set.notes,
                             completedAt: set.completedAt, restSeconds: set.restSeconds),
            in: db)
    }

    /// Keystrokes persist debounced (writing SQLite per keystroke
    /// on the main actor is wasteful); everything structural stays immediate.
    private func schedulePersist(setId: String, itemId: String) {
        pendingSaves[setId]?.cancel()
        pendingSaves[setId] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            self.pendingSaves[setId] = nil
            if let exercise = self.exercises.first(where: { $0.id == itemId }),
               let set = exercise.sets.first(where: { $0.id == setId }) {
                self.persist(set, itemId: itemId)
            }
        }
    }

    /// Persists any debounced edits immediately (finish, app backgrounding).
    func flushPendingSaves() {
        let pending = pendingSaves
        pendingSaves = [:]
        for (setId, task) in pending {
            task.cancel()
            for exercise in exercises {
                if let set = exercise.sets.first(where: { $0.id == setId }) {
                    persist(set, itemId: exercise.id)
                    break
                }
            }
        }
    }

    func updateSet(exerciseId: String, setId: String, _ change: (inout SetNumbers) -> Void) {
        guard let e = exercises.firstIndex(where: { $0.id == exerciseId }),
              let s = exercises[e].sets.firstIndex(where: { $0.id == setId }) else { return }
        let old = exercises[e].sets[s].numbers
        let new = old.edited(for: exercises[e].kind, change)
        // Fields also report the value they were filled with on opening.
        guard new != old else { return }
        exercises[e].sets[s].numbers = new
        if isEditor, !exercises[e].sets[s].completed || addedWhileEditing.contains(setId) {
            exercises[e].sets[s].completedAt = newSetCompletion(exercises[e].sets[s].numbers)
        }
        schedulePersist(setId: setId, itemId: exerciseId)
    }

    func toggleComplete(exerciseId: String, setId: String) {
        guard let e = exercises.firstIndex(where: { $0.id == exerciseId }),
              let s = exercises[e].sets.firstIndex(where: { $0.id == setId }) else { return }
        let wasCompleted = exercises[e].sets[s].completed
        exercises[e].sets[s].completedAt = wasCompleted ? nil : Date()
        pendingSaves[setId]?.cancel()
        pendingSaves[setId] = nil
        persist(exercises[e].sets[s], itemId: exerciseId)
        if !wasCompleted && !isEditor {
            startRest(for: exercises[e], after: exercises[e].sets[s])
        }
    }

    func addSet(exerciseId: String, warmup: Bool = false) {
        guard let e = exercises.firstIndex(where: { $0.id == exerciseId }) else { return }
        let last = exercises[e].sets.last
        var set = SessionSet(id: UUID().uuidString,
                             position: (last?.position ?? 0) + 1,
                             isWarmup: warmup,
                             restSeconds: last?.restSeconds)
        set.numbers = last?.numbers.kept(for: exercises[e].kind) ?? SetNumbers()
        set.completedAt = newSetCompletion(set.numbers)
        exercises[e].sets.append(set)
        if isEditor { addedWhileEditing.insert(set.id) }
        persist(set, itemId: exerciseId)
    }

    func deleteSet(exerciseId: String, setId: String) {
        guard let db,
              let e = exercises.firstIndex(where: { $0.id == exerciseId }) else { return }
        pendingSaves[setId]?.cancel()
        pendingSaves[setId] = nil
        exercises[e].sets.removeAll { $0.id == setId }
        try? SessionStore.deleteSet(id: setId, in: db)
        // Renumber so the visible set numbers stay 1…n after a deletion.
        for i in exercises[e].sets.indices where exercises[e].sets[i].position != i + 1 {
            exercises[e].sets[i].position = i + 1
            persist(exercises[e].sets[i], itemId: exerciseId)
        }
    }

    func addExercise(_ exercise: ExerciseRecord, restSeconds: Int?, bests: ExerciseBests?,
                     previous: [LoadedSet]) {
        guard let db, let workoutId else { return }
        let position = (exercises.map(\.position).max() ?? 0) + 1
        let item = WorkoutItemRecord(workoutId: workoutId, exerciseId: exercise.id,
                                     position: position, restSeconds: restSeconds)
        try? SessionStore.insertItem(item, in: db)
        exercises.append(SessionExercise(id: item.id, exerciseId: exercise.id, name: exercise.name,
                                         kind: exercise.exerciseKind,
                                         position: position,
                                         restSeconds: restSeconds,
                                         previous: isEditor ? [] : previous,
                                         sets: plannedSets(itemId: item.id, kind: exercise.exerciseKind,
                                                           previous: previous),
                                         bests: bests ?? ExerciseBests()))
        expandedExerciseIds.insert(item.id)
    }

    /// Planned sets prefilled from the previous session, exactly like a
    /// template start, and saved. At least one.
    private func plannedSets(itemId: String, kind: ExerciseKind, previous: [LoadedSet]) -> [SessionSet] {
        (1...max(previous.count, 1)).map { position in
            var set = SessionSet(id: UUID().uuidString, position: position, isWarmup: false)
            if position <= previous.count { set.numbers = previous[position - 1].numbers.kept(for: kind) }
            set.completedAt = newSetCompletion(set.numbers)
            if isEditor { addedWhileEditing.insert(set.id) }
            persist(set, itemId: itemId)
            return set
        }
    }

    // MARK: - Rest timer settings

    func setRest(itemId: String, seconds: Int?) {
        guard let db, let index = exercises.firstIndex(where: { $0.id == itemId }) else { return }
        exercises[index].restSeconds = seconds
        try? SessionStore.updateItemRest(id: itemId, seconds: seconds, in: db)
    }

    /// Per-set override of the rest started when THIS set is checked off.
    func setSetRest(exerciseId: String, setId: String, seconds: Int?) {
        guard let e = exercises.firstIndex(where: { $0.id == exerciseId }),
              let i = exercises[e].sets.firstIndex(where: { $0.id == setId }) else { return }
        exercises[e].sets[i].restSeconds = seconds
        persist(exercises[e].sets[i], itemId: exerciseId)
    }

    /// Swaps an exercise for another in place: same slot in the workout, new
    /// exercise with planned sets prefilled from ITS previous session. Any
    /// sets logged under the old exercise are removed (callers confirm).
    func replaceExercise(itemId: String, with exercise: ExerciseRecord, restSeconds: Int?,
                         bests: ExerciseBests?, previous: [LoadedSet]) {
        guard let db, let index = exercises.firstIndex(where: { $0.id == itemId }) else { return }
        for set in exercises[index].sets {
            pendingSaves[set.id]?.cancel()
            pendingSaves[set.id] = nil
            try? SessionStore.deleteSet(id: set.id, in: db)
        }
        try? SessionStore.updateItemExercise(id: itemId, exerciseId: exercise.id,
                                             restSeconds: restSeconds, in: db)
        exercises[index] = SessionExercise(id: itemId, exerciseId: exercise.id, name: exercise.name,
                                           kind: exercise.exerciseKind,
                                           position: exercises[index].position,
                                           restSeconds: restSeconds,
                                           previous: isEditor ? [] : previous,
                                           sets: plannedSets(itemId: itemId, kind: exercise.exerciseKind,
                                                             previous: previous),
                                           bests: bests ?? ExerciseBests())
        expandedExerciseIds.insert(itemId)
    }

    /// List .onMove commit: reorder, renumber, persist.
    func moveExercises(fromOffsets source: IndexSet, toOffset destination: Int) {
        exercises.move(fromOffsets: source, toOffset: destination)
        guard let db else { return }
        var changed: [(id: String, position: Int)] = []
        for i in exercises.indices where exercises[i].position != i + 1 {
            exercises[i].position = i + 1
            changed.append((exercises[i].id, i + 1))
        }
        if !changed.isEmpty { try? SessionStore.updateItemPositions(changed, in: db) }
    }

    /// Shows an exercise's new name in the running workout and its rest timer.
    func exerciseRenamed(exerciseId: String, to newName: String) {
        guard let old = exercises.first(where: { $0.exerciseId == exerciseId })?.name else { return }
        for i in exercises.indices where exercises[i].exerciseId == exerciseId {
            exercises[i].name = newName
        }
        guard var rest else { return }
        if rest.exerciseName == old { rest.exerciseName = newName }
        // nextSetText's two forms: "Bench" must not match "Bench Press set 2".
        if let text = rest.nextText,
           text.hasPrefix(old + " set ") || text.hasPrefix(old + " warm-up") {
            rest.nextText = newName + text.dropFirst(old.count)
        }
        self.rest = rest
        persistRestTimer()
        scheduleRestNotification()
    }

    func removeExercise(exerciseId: String) {
        guard let db else { return }
        exercises.removeAll { $0.id == exerciseId }
        try? SessionStore.deleteItem(id: exerciseId, in: db)
    }

    // MARK: - Rest timer

    /// Ends the rest at its end date while the app is in the foreground. Lives
    /// here rather than in a view so it runs whether the workout is on screen
    /// or minimized.
    @ObservationIgnored private var restEndTask: Task<Void, Never>?
    @ObservationIgnored private var isInBackground = false

    private func scheduleRestEnd() {
        restEndTask?.cancel()
        restEndTask = nil
        guard let rest, !isInBackground else { return }
        let interval = rest.endDate.timeIntervalSinceNow
        restEndTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(interval, 0))) } catch { return }
            // A cancel can land after the sleep finishes but before this runs.
            guard let self, !Task.isCancelled else { return }
            // Chime here: the scheduled notification stays silent in-foreground.
            RestChime.play()
            self.clearRest()
        }
    }

    /// In the background the notification is the only alert. The in-app
    /// countdown stops there, so it can neither chime late on return nor
    /// cancel the notification just before it is delivered.
    func setInBackground(_ inBackground: Bool) {
        guard inBackground != isInBackground else { return }
        isInBackground = inBackground
        if !inBackground, let rest, rest.endDate <= Date() {
            clearRest()
        } else {
            scheduleRestEnd()
        }
    }

    private func startRest(for exercise: SessionExercise, after set: SessionSet) {
        guard let seconds = set.restSeconds ?? exercise.restSeconds, seconds > 0 else { return }
        rest = RestState(exerciseName: exercise.name,
                         endDate: Date().addingTimeInterval(TimeInterval(seconds)),
                         totalSeconds: seconds,
                         nextText: nextSetText(startingAt: exercise.id))
        persistRestTimer()
        scheduleRestEnd()
        scheduleRestNotification()
    }

    /// The first uncompleted set, scanning from the current exercise forward
    /// (then wrapping to skipped-over exercises), formatted for display.
    private func nextSetText(startingAt exerciseId: String) -> String? {
        guard let start = exercises.firstIndex(where: { $0.id == exerciseId }) else { return nil }
        let ordered = Array(exercises[start...]) + Array(exercises[..<start])
        for exercise in ordered {
            guard let next = exercise.sets.first(where: { !$0.completed }) else { continue }
            var text = next.isWarmup ? "\(exercise.name) warm-up" : "\(exercise.name) set \(next.position)"
            if next.numbers.isTimed {
                text += " · \(Format.numbers(next.numbers))"
            } else if let weight = next.weight, weight > 0, let reps = next.reps {
                text += " · \(Format.weight(weight)) \(Format.unitLabel) × \(reps)"
            } else if let reps = next.reps {
                text += " · \(reps) reps"
            }
            return text
        }
        return nil
    }

    /// The rest timer survives app termination like the rest of the session.
    private func persistRestTimer() {
        let defaults = UserDefaults.standard
        if let rest {
            defaults.set(rest.endDate, forKey: "restEndDate")
            defaults.set(rest.totalSeconds, forKey: "restTotalSeconds")
            defaults.set(rest.nextText, forKey: "restNextText")
        } else {
            defaults.removeObject(forKey: "restEndDate")
            defaults.removeObject(forKey: "restTotalSeconds")
            defaults.removeObject(forKey: "restNextText")
        }
    }

    private func restoreRestTimer() {
        let defaults = UserDefaults.standard
        guard let end = defaults.object(forKey: "restEndDate") as? Date, end > Date() else {
            persistRestTimer()
            return
        }
        rest = RestState(exerciseName: "",
                         endDate: end,
                         totalSeconds: max(defaults.integer(forKey: "restTotalSeconds"), 1),
                         nextText: defaults.string(forKey: "restNextText"))
        scheduleRestEnd()
    }

    func adjustRest(by delta: Int) {
        guard var rest else { return }
        rest.endDate = rest.endDate.addingTimeInterval(TimeInterval(delta))
        rest.totalSeconds = max(rest.totalSeconds, Int(rest.endDate.timeIntervalSinceNow.rounded()))
        if rest.endDate.timeIntervalSinceNow <= 0 {
            clearRest()
        } else {
            self.rest = rest
            persistRestTimer()
            scheduleRestEnd()
            scheduleRestNotification()
        }
    }

    func clearRest() {
        restEndTask?.cancel()
        restEndTask = nil
        rest = nil
        persistRestTimer()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
    }

    private func scheduleRestNotification() {
        guard rest != nil else { return }
        #if DEBUG
        // Screenshot runs: skip the permission prompt (it covers the UI).
        if ProcessInfo.processInfo.environment["SKIP_NOTIF"] != nil { return }
        #endif
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["rest"])
        // iOS drops requests added before permission is granted, so on the
        // first rest after install wait for the answer to the prompt.
        center.requestAuthorization(options: [.alert, .sound]) { @Sendable [weak self] granted, _ in
            guard granted else { return }
            Task { @MainActor [weak self] in self?.addRestNotification() }
        }
    }

    private func addRestNotification() {
        // The rest may have been skipped, adjusted or ended in the meantime.
        guard let rest, rest.endDate > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rest over"
        content.body = rest.nextText.map { "Up next: \($0)" } ?? "Back to \(rest.exerciseName)"
        // Bundled chime: longer and near-full amplitude — the default
        // tri-tone was too easy to miss on a gym floor.
        content.sound = UNNotificationSound(named: UNNotificationSoundName("rest_done.caf"))
        // Time-sensitive so the alert breaks through Focus/DND mid-workout —
        // a silently-delivered rest timer defeats its purpose. Requires the
        // matching entitlement (project.yml), and the user can still turn
        // Time Sensitive delivery off per-Focus in Settings.
        content.interruptionLevel = .timeSensitive
        let interval = max(rest.endDate.timeIntervalSinceNow, 1)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: "rest", content: content, trigger: trigger))
    }
}
