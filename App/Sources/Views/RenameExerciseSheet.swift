import FitnessKit
import SwiftUI

/// Renames one of the user's own exercises. Opened from its detail page.
struct RenameExerciseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WorkoutSessionModel.self) private var session
    @Environment(\.dismiss) private var dismiss

    let exerciseId: String

    @State private var name: String
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(exerciseId: String, currentName: String) {
        self.exerciseId = exerciseId
        _name = State(initialValue: currentName)
    }

    private var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                        .onSubmit { if !isBlank { save() } }
                        .onChange(of: name) { errorMessage = nil }
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(Theme.ringLow)
                    } else {
                        Text("Past workouts and templates will show the new name too.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("Rename Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(isBlank)
                }
            }
            .onAppear { nameFocused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        do {
            let record = try model.renameExercise(id: exerciseId, to: name)
            session.exerciseRenamed(exerciseId: exerciseId, to: record.name)
            dismiss()
        } catch ExerciseStore.CreateError.alreadyExists(let existing) {
            errorMessage = "\(existing) already exists. Use a different name."
        } catch ExerciseStore.EditError.usedByDeleted(let existing) {
            errorMessage = "Past workouts still use \(existing), which you deleted. Use a different name."
        } catch {
            errorMessage = "Couldn't rename this exercise. Try again."
        }
    }
}
