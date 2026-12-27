import FitnessKit
import SwiftUI
import UIKit

/// A time typed on the number pad, digits filling in from the right.
///
/// UIKit rather than a SwiftUI TextField, because every key changes the whole
/// text ("1:30" then 5 is "13:05"). SwiftUI can only rewrite it after the key
/// has landed, and fast typing got digits in the wrong order. Here each key is
/// turned into the new text before the field changes.
struct TimeEntryField: UIViewRepresentable {
    let seconds: Double?
    let onChange: (Double?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = .numberPad
        field.textAlignment = .center
        let size = UIFont.preferredFont(forTextStyle: .body,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        field.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: size, weight: .semibold))
        field.adjustsFontForContentSizeCategory = true
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = 11
        field.accessibilityLabel = "Time"
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.text = Self.text(seconds)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.onChange = onChange
        // While typing, the field is the source of truth.
        if !field.isEditing, field.text != Self.text(seconds) { field.text = Self.text(seconds) }
    }

    private static func text(_ seconds: Double?) -> String {
        seconds.map { Format.duration(Int($0)) } ?? ""
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var onChange: (Double?) -> Void

        init(onChange: @escaping (Double?) -> Void) { self.onChange = onChange }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            let old = field.text ?? ""
            let replacesAll = range.length > 1 && range.length == (old as NSString).length
            let new = DurationEntry.edit(old, typing: string, replacingAll: replacesAll)
            if new != old {
                field.text = new
                field.sendActions(for: .editingChanged)
                onChange(DurationEntry.seconds(from: new))
            }
            return false
        }

        /// Digits always go in at the end, so the cursor stays there.
        func textFieldDidChangeSelection(_ field: UITextField) {
            let end = field.endOfDocument
            guard let selection = field.selectedTextRange, selection.isEmpty, selection.start != end else { return }
            field.selectedTextRange = field.textRange(from: end, to: end)
        }

        /// 0:90 becomes 1:30 once typing is over.
        func textFieldDidEndEditing(_ field: UITextField) {
            field.text = TimeEntryField.text(DurationEntry.seconds(from: field.text ?? ""))
        }
    }
}
