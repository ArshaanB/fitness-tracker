import FitnessKit
import SwiftUI

struct TemplateEditorView: View {
    let existing: TemplateSummary?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    struct Draft: Identifiable {
        let id = UUID()
        var exerciseId: String
        var name: String
        var sets: Int
        var restSeconds: Int?
    }

    @State private var name = ""
    @State private var items: [Draft] = []
    @State private var showPicker = false
    @State private var showDeleteConfirm = false
    @State private var loaded = false

    static let restOptions: [Int?] = [nil, 30, 45, 60, 75, 90, 120, 150, 180, 240, 300]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Template name", text: $name)
                        .font(.body.weight(.semibold))
                }

                Section {
                    ForEach($items) { $item in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                            HStack {
                                SetCountStepper(sets: $item.sets)
                                Spacer()
                                Menu {
                                    ForEach(Array(Self.restOptions.enumerated()), id: \.offset) { _, option in
                                        Button(restLabel(option)) { item.restSeconds = option }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "timer")
                                        Text(restLabel(item.restSeconds))
                                    }
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(Theme.accent.opacity(0.09), in: Capsule())
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { items.remove(atOffsets: $0) }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }

                    Button {
                        showPicker = true
                    } label: {
                        Label("Add exercise", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                } header: {
                    Text("Exercises")
                } footer: {
                    Text("Templates set the structure: swipe to remove, drag to reorder. Weights and reps aren't stored here; each workout starts from whatever you did last session.")
                }

                if existing != nil {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Text("Delete Template")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .confirmationDialog("Delete this template?", isPresented: $showDeleteConfirm,
                                titleVisibility: .visible) {
                Button("Delete Template", role: .destructive) {
                    if let existing, let db = model.db {
                        try? TemplateStore.delete(id: existing.id, from: db)
                        model.refresh()
                    }
                    dismiss()
                }
            } message: {
                Text("Your logged workouts keep their history. Only the template goes away.")
            }
            .navigationTitle(existing == nil ? "New Template" : "Edit Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || items.isEmpty)
                }
            }
            .sheet(isPresented: $showPicker) {
                ExercisePickerView { picked in
                    for exercise in picked {
                        let previousCount = model.previousWorkingSets(exerciseId: exercise.id).count
                        items.append(Draft(exerciseId: exercise.id,
                                           name: exercise.name,
                                           sets: previousCount > 0 ? previousCount : 3,
                                           restSeconds: model.lastRestByExerciseId[exercise.id] ?? 90))
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let existing {
                    name = existing.name
                    items = existing.items.map {
                        Draft(exerciseId: $0.exerciseId, name: $0.exerciseName,
                              sets: $0.targetSetCount, restSeconds: $0.restSeconds)
                    }
                }
            }
        }
    }

    private func restLabel(_ seconds: Int?) -> String {
        guard let seconds else { return "off" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private struct SetCountStepper: View {
        @Binding var sets: Int

        var body: some View {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    stepButton("minus", enabled: sets > 1) { sets -= 1 }
                    Text("\(sets)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                        .frame(width: 30)
                    stepButton("plus", enabled: sets < 10) { sets += 1 }
                }
                .background(Color(red: 234 / 255, green: 239 / 255, blue: 247 / 255), in: Capsule())
                Text("sets")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }

        private func stepButton(_ icon: String, enabled: Bool,
                                action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(enabled ? Theme.accent : Theme.inkTertiary.opacity(0.5))
                    .frame(width: 34, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!enabled)
        }
    }

    private func save() {
        guard let db = model.db else { return }
        let drafts = items.map {
            TemplateStore.ItemDraft(exerciseId: $0.exerciseId,
                                    restSeconds: $0.restSeconds,
                                    targetSetCount: $0.sets)
        }
        try? TemplateStore.save(id: existing?.id, name: name, items: drafts, into: db)
        model.refresh()
        dismiss()
    }
}

/// Searchable exercise chooser used by the template editor and mid-workout
/// add. Lists the user's own exercises, then the built-in ones they haven't
/// used, and creates new ones. Multi-select: tap rows to check any number of
/// exercises, then commit them all with one Add.
struct ExercisePickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var searching = false
    // Ordered: exercises are added in the order they were tapped.
    @State private var selectedIds: [String] = []
    @State private var showCreate = false
    /// Created from this picker, newest first; pinned to the top so the new
    /// row is visible even above a long history.
    @State private var createdIds: [String] = []

    /// Single-select (replace flows): tapping a row picks it immediately.
    var singleSelect = false
    var title = "Add Exercises"
    let onPick: ([ExerciseRecord]) -> Void

    private var addTitle: String {
        selectedIds.count > 1 ? "Add \(selectedIds.count)" : "Add"
    }

    private var trimmedSearch: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matching(_ choices: [ExerciseChoice]) -> [ExerciseChoice] {
        guard !trimmedSearch.isEmpty else { return choices }
        return choices.filter { $0.name.localizedCaseInsensitiveContains(trimmedSearch) }
    }

    var body: some View {
        let yours = ExerciseChoice.yours(records: model.exerciseRecords, histories: model.exercises)
        let catalog = ExerciseChoice.catalog(excluding: model.exerciseRecords)
        let created = createdIds.compactMap { id in yours.first { $0.id == id } }
        let shownYours = matching(created + yours.filter { !createdIds.contains($0.id) })
        let shownCatalog = matching(catalog)

        NavigationStack {
            List {
                Section {
                    Button {
                        showCreate = true
                    } label: {
                        Label(trimmedSearch.isEmpty ? "Create exercise" : "Create \u{201C}\(trimmedSearch)\u{201D}",
                              systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
                if !shownYours.isEmpty {
                    Section("Your exercises") {
                        ForEach(shownYours) { row($0, in: yours + catalog) }
                    }
                }
                if !shownCatalog.isEmpty {
                    Section("All exercises") {
                        ForEach(shownCatalog) { row($0, in: yours + catalog) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            // The workout list behind Replace passes its row spacing down.
            .listRowSpacing(0)
            .searchable(text: $search, isPresented: $searching, prompt: "Search exercises")
            .safeAreaInset(edge: .bottom) {
                // An open search field hides the toolbar, and Add with it.
                if searching, !singleSelect, !selectedIds.isEmpty {
                    Button {
                        commit(selectedIds, from: yours + catalog)
                    } label: {
                        Text(addTitle)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if !singleSelect {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(addTitle) {
                            commit(selectedIds, from: yours + catalog)
                        }
                        .fontWeight(.semibold)
                        .disabled(selectedIds.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showCreate, onDismiss: finishCreate) {
                CreateExerciseSheet(initialName: trimmedSearch) { record in
                    createdIds.insert(record.id, at: 0)
                    selectedIds.append(record.id)
                    search = ""
                    searching = false
                }
            }
        }
    }

    private func row(_ choice: ExerciseChoice, in all: [ExerciseChoice]) -> some View {
        let selected = selectedIds.contains(choice.id)
        return Button {
            if singleSelect {
                commit([choice.id], from: all)
            } else if selected {
                selectedIds.removeAll { $0 == choice.id }
            } else {
                selectedIds.append(choice.id)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    // Built-in rows stay one line: "not logged yet" on every
                    // one of them would only be noise.
                    if choice.exerciseId != nil {
                        Text(choice.sessionCount == 0 ? "Not logged yet"
                                                      : "\(choice.sessionCount) sessions")
                            .font(.caption)
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
                Spacer()
                if !singleSelect {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Theme.accent : Theme.inkTertiary.opacity(0.4))
                }
            }
        }
    }

    private func commit(_ ids: [String], from all: [ExerciseChoice]) {
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        onPick(model.resolve(ids.compactMap { byId[$0] }))
        dismiss()
    }

    /// Replacing an exercise takes one pick, so creating one is the pick. Runs
    /// after the create sheet is gone: dismissing both at once drops one.
    private func finishCreate() {
        guard singleSelect, let id = createdIds.first,
              let record = model.exerciseRecords.first(where: { $0.id == id }) else { return }
        onPick([record])
        dismiss()
    }
}
