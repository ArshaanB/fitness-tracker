import FitnessKit
import SwiftUI

struct ExerciseDetailView: View {
    let exercise: ExerciseHistory

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                recordsGrid
                ExerciseChartCard(exercise: exercise)

                Text("Sessions".uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.inkTertiary)
                    .kerning(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)

                ForEach(exercise.sessions.reversed()) { session in
                    SessionRow(session: session, kind: exercise.kind, bests: exercise.bests)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .appBackground()
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.large)
    }

    private var recordsGrid: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if let axis = exercise.leadingAxis, let best = exercise.bests.value(on: axis) {
                        let record = Format.record(best, on: axis)
                        (Text("\(record.value) ").font(.title.weight(.bold))
                            + Text(record.unit).font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.inkSecondary))
                            .foregroundStyle(Theme.ink)
                        Text(recordLabel(axis)).font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("No sets yet")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                Spacer()
                if exercise.leadingAxis != nil {
                    IntensityRing(ratio: 1, size: 44)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()

            HStack(spacing: 10) {
                if exercise.leadingAxis != .e1RM {
                    if exercise.leadingAxis == .distance, let seconds = exercise.bests.seconds {
                        recordTile(Format.duration(Int(seconds)), "Longest time")
                    } else {
                        recordTile("\(exercise.sessionCount)", "Sessions")
                    }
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

    private func recordLabel(_ axis: RecordAxis) -> String {
        switch axis {
        case .e1RM: "Best est. 1RM"
        case .reps: "Best set"
        case .seconds: "Longest time"
        case .distance: "Longest distance"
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
    let kind: ExerciseKind
    let bests: ExerciseBests

    var body: some View {
        HStack(spacing: 12) {
            IntensityRing(ratio: bests.ratio(of: session.bests, kind: kind), size: 26)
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
            if let axis = session.bests.leadingAxis(for: kind), let best = session.bests.value(on: axis) {
                Text(Format.recordSummary(best, on: axis))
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
}
