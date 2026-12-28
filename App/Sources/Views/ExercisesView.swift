import FitnessKit
import SwiftUI

struct ExercisesView: View {
    @Environment(AppModel.self) private var model
    @Environment(WorkoutSessionModel.self) private var session
    @State private var search = ""
    @State private var path = NavigationPath()
    @State private var searching = false
    @State private var alphabetical = false
    @State private var touchingIndex = false
    @State private var showCreate = false
    @State private var created: ExerciseRecord?

    private var filtered: [ExerciseHistory] {
        let list = model.listedExercises  // already sorted by recency
        guard !search.isEmpty else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let sections = alphabetical ? ExerciseSection.alphabetical(filtered) : []
        let rows = alphabetical ? ListRow.rows(for: sections) : filtered.map(ListRow.exercise)
        // The keyboard leaves no room for the letters, and results are short.
        let showIndex = sections.count > 1 && !searching && search.isEmpty

        NavigationStack(path: $path) {
            ScrollViewReader { scroller in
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
                        // One flat list, headings included: scrolling to a letter
                        // that isn't on screen yet only works for direct rows.
                        ForEach(rows) { row in
                            switch row {
                            case .heading(let letter):
                                LetterHeading(letter: letter)
                            case .exercise(let exercise):
                                NavigationLink(value: ExerciseRoute(exercise: exercise)) {
                                    ExerciseRow(exercise: exercise)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, showIndex ? 28 : 14)
                    .padding(.bottom, 24)
                }
                // Stops a list still coasting from a flick, which would slide on
                // past the letter.
                .scrollDisabled(touchingIndex)
                // The scroll bar would run through the letters.
                .scrollIndicators(showIndex ? .hidden : .automatic)
                .overlay(alignment: .trailing) {
                    if showIndex {
                        LetterIndex(letters: sections.map(\.letter), isTouched: $touchingIndex) { letter in
                            scroller.scrollTo(ListRow.headingId(letter), anchor: .top)
                        }
                        .padding(.top, 8)
                        // Clear of the bar for a minimized workout.
                        .padding(.bottom, session.isActive && !session.isPresented ? 64 : 8)
                    }
                }
            }
            .appBackground()
            .navigationTitle("Exercises")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("New") { showCreate = true }
                        .tint(Theme.accent)
                        .disabled(!model.isReady)
                        .accessibilityLabel("New exercise")
                }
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
            .searchable(text: $search, isPresented: $searching, prompt: "Search exercises")
            // Opens the new exercise's page, since the Recent order puts one
            // that was never logged at the very end. Waits for the sheet to go.
            .sheet(isPresented: $showCreate, onDismiss: openCreated) {
                CreateExerciseSheet(initialName: "", listShowsBuiltIns: false) { created = $0 }
            }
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

    private func openCreated() {
        guard let record = created else { return }
        created = nil
        path.append(ExerciseRoute(exercise: ExerciseHistory(unlogged: record)))
    }
}

/// A row of the list: an exercise, or in A to Z order a letter above its own.
private enum ListRow: Identifiable {
    case heading(String)
    case exercise(ExerciseHistory)

    var id: String {
        switch self {
        case .heading(let letter): Self.headingId(letter)
        case .exercise(let exercise): exercise.id
        }
    }

    static func headingId(_ letter: String) -> String { "heading:\(letter)" }

    static func rows(for sections: [ExerciseSection]) -> [ListRow] {
        sections.flatMap { [.heading($0.letter)] + $0.exercises.map(ListRow.exercise) }
    }
}

private struct LetterHeading: View {
    let letter: String

    var body: some View {
        Text(letter)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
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
            if let axis = exercise.leadingAxis, let best = exercise.bests.value(on: axis) {
                Text(Format.recordSummary(best, on: axis))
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
