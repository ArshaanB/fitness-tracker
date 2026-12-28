import Testing
@testable import FitnessKit

private func exercise(_ name: String) -> ExerciseHistory {
    ExerciseHistory(unlogged: ExerciseRecord(name: name, kind: .barbell))
}

@Suite struct ExerciseSectionTests {
    @Test func groupsByLetterAndSortsWithin() {
        let sections = ExerciseSection.alphabetical(
            ["Squat", "bench press", "Arnold Press", "Bayesian Curl", "Ab Wheel"].map(exercise))
        #expect(sections.map(\.letter) == ["A", "B", "S"])
        #expect(sections.map { $0.exercises.map(\.name) }
            == [["Ab Wheel", "Arnold Press"], ["Bayesian Curl", "bench press"], ["Squat"]])
    }

    @Test func otherNamesGoLastUnderNumberSign() {
        let sections = ExerciseSection.alphabetical(["21s", "Zercher Squat", "(Old) Row"].map(exercise))
        #expect(sections.map(\.letter) == ["Z", "#"])
        #expect(sections.last?.exercises.count == 2)
    }

    @Test func accentsAndSpacesDoNotChangeTheLetter() {
        #expect(ExerciseSection.letter(for: "Élévation") == "E")
        #expect(ExerciseSection.letter(for: " curl") == "C")
        #expect(ExerciseSection.letter(for: "") == "#")
        #expect(ExerciseSection.letter(for: "深蹲") == "#")
    }

    @Test func nothingToListGivesNoSections() {
        #expect(ExerciseSection.alphabetical([]).isEmpty)
    }
}
