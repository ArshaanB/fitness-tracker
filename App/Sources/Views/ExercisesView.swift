import FitnessKit
import SwiftUI

struct ExercisesView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var path = NavigationPath()
    @State private var alphabetical = false

    private var filtered: [ExerciseHistory] {
        var list = model.listedExercises  // already sorted by recency
        if alphabetical {
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        guard !search.isEmpty else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                switch model.state {
                case .loading:
                    ProgressView("Loading…")
                        .padding(.top, 120)
                case .failed(let message):
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .padding(.top, 120)
                        .padding(.horizontal, 30)
                case .ready where model.listedExercises.isEmpty:
                    VStack(spacing: 8) {
                        Image(systemName: "list.bullet")
                            .font(.title)
                            .foregroundStyle(Theme.inkTertiary)
                        Text("No exercises yet")
                            .font(.headline)
                            .foregroundStyle(Theme.ink)
                        Text("Exercises appear here once you create one or log it in a workout, or after a Strong CSV import from Profile.")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 280)
                    }
                    .padding(.top, 120)
                case .ready:
                    EmptyView()
                }
                LazyVStack(spacing: 8) {
                    ForEach(filtered) { exercise in
                        NavigationLink(value: ExerciseRoute(exercise: exercise)) {
                            ExerciseRow(exercise: exercise)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
            }
            .appBackground()
            .navigationTitle("Exercises")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy) { alphabetical.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(alphabetical ? "A–Z" : "Recent")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Theme.accent.opacity(0.09), in: Capsule())
                    }
                }
            }
            .searchable(text: $search, prompt: "Search exercises")
            .navigationDestination(for: ExerciseRoute.self) { route in
                ExerciseDetailView(exercise: route.exercise, canEdit: true)
            }
            #if DEBUG
            // Screenshot/dev hook: SIMCTL_CHILD_OPEN_EXERCISE="Bench Press".
            // Navigates a beat AFTER load settles: pushing during the launch
            // transaction sends NavigationStack into a ~30s preference storm.
            .task {
                guard let name = ProcessInfo.processInfo.environment["OPEN_EXERCISE"] else { return }
                while !model.isReady {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if let exercise = model.listedExercises.first(where: {
                    $0.name.localizedCaseInsensitiveContains(name)
                }) {
                    path.append(ExerciseRoute(exercise: exercise))
                }
            }
            #endif
        }
    }
}

/// Carries the exercise so its page still has something to show while it
/// closes after a delete.
private struct ExerciseRoute: Hashable {
    let exercise: ExerciseHistory

    static func == (a: Self, b: Self) -> Bool { a.exercise.id == b.exercise.id }
    func hash(into hasher: inout Hasher) { hasher.combine(exercise.id) }
}

private struct ExerciseRow: View {
    let exercise: ExerciseHistory

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkTertiary)
                    .monospacedDigit()
            }
            Spacer()
            if let best = exercise.bestE1RM {
                Text("\(Format.wholeWeight(best)) e1RM")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .monospacedDigit()
            } else if let bestReps = exercise.bestReps {
                // Bodyweight movements: the rep record is the headline number.
                Text("\(bestReps) reps")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .monospacedDigit()
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.inkTertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var subtitle: String {
        guard exercise.sessionCount > 0 else { return "Not logged yet" }
        var parts = ["\(exercise.sessionCount) sessions"]
        if let last = exercise.lastDone {
            parts.append("last \(last.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }
}
