import Foundation

/// A time typed on a number pad: digits fill in from the right, so 1, 3, 0
/// reads 0:01, 0:13, 1:30.
public enum DurationEntry {
    public static func format(_ text: String) -> String {
        let digits = digits(in: text)
        guard !digits.isEmpty else { return "" }
        let padded = String(repeating: "0", count: max(0, 3 - digits.count)) + digits
        let seconds = padded.suffix(2)
        let rest = padded.dropLast(2)
        return rest.count > 2 ? "\(rest.dropLast(2)):\(rest.suffix(2)):\(seconds)" : "\(rest):\(seconds)"
    }

    /// The text after one key press, or a paste. Empty `string` is delete.
    public static func edit(_ text: String, typing string: String, replacingAll: Bool = false) -> String {
        if replacingAll { return format(string) }
        return format(string.isEmpty ? String(text.dropLast()) : text + string)
    }

    /// Nil when nothing but zeros has been typed. 0:90 is ninety seconds.
    public static func seconds(from text: String) -> Double? {
        guard let value = Int(digits(in: text)) else { return nil }
        return Double(value / 10_000 * 3600 + value / 100 % 100 * 60 + value % 100)
    }

    private static func digits(in text: String) -> String {
        String(text.filter { ("0"..."9").contains($0) }.drop { $0 == "0" }.prefix(6))
    }
}
