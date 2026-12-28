import Foundation

/// Display unit for weights. Storage is ALWAYS pounds; conversion happens at
/// the display/entry boundary only, so records, rings, and 8 years of history
/// stay consistent whichever unit is shown.
public enum WeightUnit: String, Codable, Sendable {
    case lbs
    case kg

    public var label: String { rawValue }

    /// Stored pounds → display value.
    public func display(_ storedLbs: Double) -> Double {
        self == .kg ? storedLbs * 0.45359237 : storedLbs
    }

    /// Entered display value → stored pounds.
    public func toStorage(_ displayValue: Double) -> Double {
        self == .kg ? displayValue / 0.45359237 : displayValue
    }

    /// Converted display number, trimmed: "185", or "83.9" in kg.
    public func weightText(_ storedLbs: Double) -> String {
        let value = (display(storedLbs) * 10).rounded() / 10
        return value.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", value) : String(value)
    }

    // Distances follow the weight unit: miles with lbs, kilometers with kg.
    // Storage is always miles.
    public var distanceLabel: String { self == .kg ? "km" : "mi" }

    public func displayDistance(_ storedMiles: Double) -> Double {
        self == .kg ? storedMiles * 1.609344 : storedMiles
    }

    public func toStoredDistance(_ displayValue: Double) -> Double {
        self == .kg ? displayValue / 1.609344 : displayValue
    }
}
