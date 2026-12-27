import FitnessKit
import SwiftUI
import UniformTypeIdentifiers

/// "Export backup" and "Restore from backup" in the Profile settings card.
struct BackupRows: View {
    @Environment(AppModel.self) private var model
    @Environment(WorkoutSessionModel.self) private var session

    private struct PendingRestore {
        let url: URL
        let summary: DatabaseBackup.Summary
    }

    private static let activeWorkoutMessage = "Finish or discard your current workout first."

    @State private var document: BackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var pendingRestore: PendingRestore?
    @State private var isWorking = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            row("Export backup", "Saves all your workouts, templates and settings to a file you can keep.",
                action: startExport)
                .fileExporter(isPresented: $showExporter, document: document, contentType: .data,
                              defaultFilename: Self.fileName(for: Date())) { result in
                    document = nil
                    switch result {
                    case .success: message = "Backup saved."
                    case .failure(let error): message = "Export failed: \(error.localizedDescription)"
                    }
                }
            Divider().overlay(Theme.hairline).padding(.leading, 14)
            row("Restore from backup", "Replaces everything in the app with a backup file.") {
                if session.isActive {
                    message = Self.activeWorkoutMessage
                } else {
                    showImporter = true
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url): check(url)
                case .failure(let error): message = "Couldn't open the file: \(error.localizedDescription)"
                }
            }
        }
        .disabled(isWorking)
        .alert("Replace your workouts?", isPresented: .init(
            get: { pendingRestore != nil },
            set: { if !$0 { pendingRestore = nil } }), presenting: pendingRestore) { pending in
            Button("Replace", role: .destructive) { restore(pending.url) }
            Button("Cancel", role: .cancel) { AppModel.discardPickedBackup(pending.url) }
        } message: { pending in
            Text(confirmation(for: pending.summary))
        }
        .alert("Backup", isPresented: .init(
            get: { message != nil },
            set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                    Text(detail).font(.caption).foregroundStyle(Theme.inkTertiary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.inkTertiary)
                    .padding(.top, 4)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func confirmation(for summary: DatabaseBackup.Summary) -> String {
        let latest = summary.latestWorkout.map {
            ", the latest on \($0.formatted(date: .abbreviated, time: .omitted))"
        } ?? ""
        return "The backup has \(summary.workoutCount) workouts\(latest). It replaces the "
            + "\(model.workoutsAscending.count) workouts in the app now, along with templates, "
            + "body weight and settings."
    }

    private static func fileName(for date: Date) -> String {
        let day = date.formatted(.iso8601.year().month().day())
        return "FitnessTracker-\(day).sqlite"
    }

    private func startExport() {
        session.flushPendingSaves()
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                document = BackupDocument(data: try await model.exportBackup())
                showExporter = true
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func check(_ url: URL) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let (copy, summary) = try await model.openBackup(url)
                pendingRestore = PendingRestore(url: copy, summary: summary)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func restore(_ url: URL) {
        isWorking = true
        Task {
            defer { isWorking = false }
            // A workout may have been started while the file was being checked.
            guard !session.isActive else {
                AppModel.discardPickedBackup(url)
                message = Self.activeWorkoutMessage
                return
            }
            do {
                let summary = try await model.restoreBackup(from: url)
                // A backup made mid-workout brings that workout back.
                session.resumeIfNeeded(baselines: model.bestE1RMByExerciseId,
                                       repBaselines: model.bestRepsByExerciseId,
                                       exerciseNames: model.exerciseNames)
                message = "Restored \(summary.workoutCount) workouts."
            } catch {
                message = "Restore failed: \(error.localizedDescription)"
            }
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
