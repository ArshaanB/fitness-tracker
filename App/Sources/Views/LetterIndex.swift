import SwiftUI

/// The column of letters down the right edge of an A to Z list. Tapping a
/// letter or sliding a finger over them jumps the list there.
struct LetterIndex: View {
    let letters: [String]
    let onSelect: (String) -> Void

    /// The letter under the finger; nil when not touching.
    @State private var touched: String?
    /// Where VoiceOver's swipe up and down has got to.
    @State private var spoken = 0

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters, id: \.self) { letter in
                Text(letter)
                    .font(.system(size: 11, weight: .semibold))
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(Theme.accent)
                    // Letters squeeze together when the screen is short.
                    .frame(width: 26)
                    .frame(minHeight: 0, maxHeight: 17)
            }
        }
        .overlay {
            GeometryReader { proxy in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { select(at: $0.location.y, height: proxy.size.height) }
                            .onEnded { _ in touched = nil })
            }
        }
        .sensoryFeedback(.selection, trigger: touched) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Letter index")
        .accessibilityValue(letters.indices.contains(spoken) ? letters[spoken] : "")
        .accessibilityAdjustableAction { direction in
            let next = direction == .increment ? spoken + 1 : spoken - 1
            guard letters.indices.contains(next) else { return }
            spoken = next
            onSelect(letters[next])
        }
    }

    private func select(at y: CGFloat, height: CGFloat) {
        guard height > 0, !letters.isEmpty else { return }
        let index = Int(y / height * CGFloat(letters.count))
        let letter = letters[min(max(index, 0), letters.count - 1)]
        guard letter != touched else { return }
        touched = letter
        onSelect(letter)
    }
}
