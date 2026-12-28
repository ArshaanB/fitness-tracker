import SwiftUI

/// The column of letters down the right edge of an A to Z list. Tapping a
/// letter or sliding a finger over them jumps the list there.
struct LetterIndex: View {
    let letters: [String]
    /// Whether a finger is on the letters.
    @Binding var isTouched: Bool
    let onSelect: (String) -> Void

    /// The last letter jumped to by this touch; nil when not touching.
    @State private var touched: String?
    /// The room there was when the touch began. The first jump shrinks the
    /// title, and the letters must not move under the finger. Unlike onEnded,
    /// this also resets when the system interrupts a touch.
    @GestureState private var heldHeight: CGFloat?
    /// The last letter jumped to, which VoiceOver's swipe up and down step from.
    @State private var current: String?

    var body: some View {
        GeometryReader { room in
            column(room: room.size.height)
                .frame(height: heldHeight ?? room.size.height)
                .frame(height: room.size.height, alignment: .bottom)
        }
        .frame(width: 26)
        .onChange(of: heldHeight) { _, held in
            isTouched = held != nil
            if held == nil { touched = nil }
        }
        .onDisappear { isTouched = false }
    }

    private func column(room: CGFloat) -> some View {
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
                            .updating($heldHeight) { _, held, _ in held = held ?? room }
                            .onChanged { select(at: $0.location.y, height: proxy.size.height) }
                            .onEnded { _ in touched = nil })
            }
        }
        .sensoryFeedback(.selection, trigger: touched) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Letter index")
        .accessibilityValue(current ?? "")
        .accessibilityAdjustableAction { direction in
            var next = 0
            if let current, let index = letters.firstIndex(of: current) {
                next = direction == .increment ? index + 1 : index - 1
            }
            guard letters.indices.contains(next) else { return }
            current = letters[next]
            onSelect(letters[next])
        }
    }

    private func select(at y: CGFloat, height: CGFloat) {
        guard height > 0, !letters.isEmpty else { return }
        let index = Int(y / height * CGFloat(letters.count))
        let letter = letters[min(max(index, 0), letters.count - 1)]
        guard letter != touched else { return }
        touched = letter
        current = letter
        onSelect(letter)
    }
}
