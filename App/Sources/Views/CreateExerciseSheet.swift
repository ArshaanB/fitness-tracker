import FitnessKit
import SwiftUI

/// Names a new exercise and picks its type, which decides what gets logged. Opened from the exercise
/// picker, prefilled with whatever was being searched for, and from the
/// Exercises tab.
struct CreateExerciseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// The picker lists built-in exercises; the Exercises tab only has the
    /// ones already used, so there a taken name may be nowhere to be found.
    private let listShowsBuiltIns: Bool
    private let onCreate: (ExerciseRecord) -> Void

    @State private var name: String
    @State private var kind: ExerciseKind = .barbell
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(initialName: String, listShowsBuiltIns: Bool = true,
         onCreate: @escaping (ExerciseRecord) -> Void) {
        self.listShowsBuiltIns = listShowsBuiltIns
        self.onCreate = onCreate
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Exercise name", text: $name)
                        .font(.body.weight(.semibold))
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($nameFocused)
                        .onChange(of: name) { errorMessage = nil }
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(Theme.ringLow)
                    }
                }

                Section("Type") {
                    Picker("Type", selection: $kind) {
                        ForEach(ExerciseKind.allCases, id: \.self) { kind in
                            Text(label(kind))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .tag(kind)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("New Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { nameFocused = true }
        }
    }

    private func label(_ kind: ExerciseKind) -> String {
        switch kind {
        case .barbell: "Barbell"
        case .dumbbell: "Dumbbell"
        case .machine: "Machine or cable"
        case .bodyweight: "Bodyweight"
        case .cardio: "Cardio (distance and time)"
        case .duration: "Timed (like a plank)"
        }
    }

    private func create() {
        do {
            let record = try model.createExercise(name: name, kind: kind)
            onCreate(record)
            dismiss()
        } catch ExerciseStore.CreateError.alreadyExists(let existing) {
            let listed = listShowsBuiltIns || model.listedExercises.contains { $0.name == existing }
            errorMessage = listed
                ? "\(existing) is already in your list. Search for it, or use a different name."
                : "\(existing) is built in. Add it to a workout and it will show up in your list."
        } catch {
            errorMessage = "Couldn't save this exercise. Try again."
        }
    }
}
