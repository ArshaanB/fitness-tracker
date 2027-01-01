import SwiftUI

/// The app's signature element: a donut showing how a set (or session) compares
/// to the exercise's best estimated 1RM. Rainbow for a PR.
struct IntensityRing: View {
    /// e1RM ÷ best e1RM. Nil renders an empty track.
    let ratio: Double?
    var size: CGFloat = 26
    /// Whether this ring marks a PR (see `PersonalRecord`). Never inferred from
    /// the ratio: a tie is a full green ring, a first-ever set has no ratio,
    /// and only the best of several sets over the old record holds the new one.
    let isRecord: Bool

    private var lineWidth: CGFloat { size * 0.19 }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.ringTrack, lineWidth: lineWidth)
            if isRecord {
                Circle().stroke(
                    AngularGradient(colors: Theme.rainbow, center: .center),
                    lineWidth: lineWidth)
            } else if let ratio {
                Circle()
                    .trim(from: 0, to: min(max(0.06, ratio), 1))
                    .stroke(color(for: ratio),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(accessibilityDescription)
    }

    /// Rings encode intensity purely in color; VoiceOver gets it in words.
    private var accessibilityDescription: String {
        guard let ratio else { return isRecord ? "New record" : "No intensity data" }
        let percent = Int((ratio * 100).rounded())
        if isRecord { return ratio > 1 ? "New record, \(percent) percent of previous best" : "New record" }
        switch ratio {
        case ..<0.7: return "Intensity \(percent) percent of record, far from max"
        case ..<0.9: return "Intensity \(percent) percent of record, working weight"
        case ..<1.0: return "Intensity \(percent) percent of record, near your record"
        case 1.0: return "Intensity \(percent) percent, matching your record"
        default: return "Intensity \(percent) percent of your earlier record"
        }
    }

    private func color(for ratio: Double) -> Color {
        switch ratio {
        case ..<0.7: Theme.ringLow
        case ..<0.9: Theme.ringMid
        default: Theme.ringHigh
        }
    }
}
