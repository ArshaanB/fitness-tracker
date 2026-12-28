import Foundation

/// The exercises under one letter of an A to Z list.
public struct ExerciseSection: Identifiable, Sendable {
    /// "A" to "Z", or "#" for a name starting with anything else.
    public let letter: String
    public let exercises: [ExerciseHistory]

    public var id: String { letter }

    /// Sorts exercises A to Z and splits them by first letter. Only letters in
    /// use get a section, and "#" goes last.
    public static func alphabetical(_ exercises: [ExerciseHistory]) -> [ExerciseSection] {
        let sorted = exercises.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return Dictionary(grouping: sorted) { letter(for: $0.name) }
            .map { ExerciseSection(letter: $0.key, exercises: $0.value) }
            .sorted { a, b in
                if (a.letter == "#") != (b.letter == "#") { return b.letter == "#" }
                return a.letter < b.letter
            }
    }

    /// Accents don't count: "Élévation" is under E.
    static func letter(for name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        let plain = String(first)
            .folding(options: .diacriticInsensitive, locale: nil)
            .uppercased()
        guard plain.count == 1, let letter = plain.first, ("A"..."Z").contains(letter) else { return "#" }
        return plain
    }
}
