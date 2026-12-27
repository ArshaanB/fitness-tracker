import FitnessKit
import SwiftUI

struct ExerciseDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(WorkoutSessionModel.self) private var session
    @Environment(\.dismiss) private var dismiss
    private let initial: ExerciseHistory
    /// Off when opened from inside a workout: `session` may then be the history
    /// editor's, and the exercise is in use on the screen behind.
    private let canEdit: Bool

    @State private var showRename = false
    @State private var showDeleteConfirm = false
    @State private var showDeleteFailed = false

    init(exercise: ExerciseHistory, canEdit: Bool = false) {
        initial = exercise
        self.canEdit = canEdit
    }

    /// Always the live copy, so a rename or a new session shows up here.
    private var exercise: ExerciseHistory {
        model.exercises.first { $0.id == initial.id }
            ?? record.map(ExerciseHistory.init(unlogged:)) ?? initial
    }
    private var record: ExerciseRecord? {
        model.exerciseRecords.first { $0.id == initial.id }
    }
    private var name: String { record?.name ?? exercise.name }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                recordsGrid
                if !exercise.sessions.isEmpty {
                    ExerciseChartCard(exercise: exercise)

                    Text("Sessions".uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.inkTertiary)
                        .kerning(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.top, 4)
                }

                ForEach(exercise.sessions.reversed()) { session in
                    SessionRow(session: session, bestE1RM: exercise.bestE1RM,
                               bestReps: exercise.bestReps)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .appBackground()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if canEdit, let record, record.isCustom {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showRename = true
                        } label: {
                            Label("Rename Exercise", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("Delete Exercise", systemImage: "trash")
                        }
                        .tint(.red)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    .accessibilityLabel("Options for \(name)")
                }
            }
        }
        .sheet(isPresented: $showRename) {
            RenameExerciseSheet(exerciseId: initial.id, currentName: name)
        }
        .alert("Delete \(name)?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .alert("Couldn't delete this exercise. Try again.", isPresented: $showDeleteFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private var deleteMessage: String {
        var parts: [String] = []
        let count = exercise.sessionCount
        let running = session.exercises.contains { $0.exerciseId == initial.id }
        if count > 0 {
            parts.append("\(count == 1 ? "The workout" : "The \(count) workouts") you logged it in won't change. "
                + "Create an exercise with the same name to bring it back.")
        } else if !running {
            parts.append("You haven't logged it yet.")
        }
        if running { parts.append("It stays in the workout you have running.") }
        let templateCount = model.templates.filter { template in
            template.items.contains { $0.exerciseId == initial.id }
        }.count
        if templateCount > 0 {
            parts.append("It will be removed from \(templateCount) template\(templateCount == 1 ? "" : "s").")
        }
        return parts.joined(separator: " ")
    }

    private func delete() {
        do {
            try model.deleteExercise(id: initial.id)
            dismiss()
        } catch {
            showDeleteFailed = true
        }
    }

    private var recordsGrid: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if let best = exercise.bestE1RM {
                        (Text("\(Format.wholeWeight(best)) ").font(.title.weight(.bold))
                            + Text(Format.unitLabel).font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.inkSecondary))
                            .foregroundStyle(Theme.ink)
                        Text("Best est. 1RM").font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else if let bestReps = exercise.bestReps {
                        (Text("\(bestReps) ").font(.title.weight(.bold))
                            + Text("reps").font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.inkSecondary))
                            .foregroundStyle(Theme.ink)
                        Text("Best set").font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("No sets yet")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                Spacer()
                if exercise.bestE1RM != nil || exercise.bestReps != nil {
                    IntensityRing(ratio: 1, size: 44)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()

            HStack(spacing: 10) {
                if exercise.isRepOnly {
                    recordTile("\(exercise.sessionCount)", "Sessions")
                    recordTile(exercise.lastDone.map {
                        $0.formatted(.relative(presentation: .named))
                    } ?? "Never", "Last done")
                } else {
                    recordTile(exercise.heaviestWeight.map { "\(Format.weight($0)) \(Format.unitLabel)" } ?? "None yet",
                               "Heaviest weight")
                    recordTile(exercise.bestSet.map { "\(Format.weight($0.weight)) × \($0.reps)" } ?? "None yet",
                               "Best set")
                }
            }
        }
    }

    private func recordTile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).foregroundStyle(Theme.ink).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(Theme.inkSecondary)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }
}

private struct SessionRow: View {
    let session: ExerciseHistory.Session
    let bestE1RM: Double?
    let bestReps: Int?

    var body: some View {
        HStack(spacing: 12) {
            IntensityRing(ratio: ratio, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.date.formatted(.dateTime.weekday(.wide).month().day()))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(session.sets.map(Format.set).joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(Theme.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer()
            if let e1RM = session.bestE1RM {
                Text("\(Format.wholeWeight(e1RM)) e1RM")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .monospacedDigit()
            } else if let reps = session.bestReps {
                Text("\(reps) reps")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var ratio: Double? {
        if let sessionBest = session.bestE1RM, let bestE1RM, bestE1RM > 0 {
            return sessionBest / bestE1RM
        }
        // Rep-only movements: the ring scores best reps against the record.
        if let sessionReps = session.bestReps, let bestReps, bestReps > 0 {
            return Double(sessionReps) / Double(bestReps)
        }
        return nil
    }
}
