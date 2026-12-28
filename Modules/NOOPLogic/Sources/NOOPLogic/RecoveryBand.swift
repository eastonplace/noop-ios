/// Recovery is shown as a whole percent. Classify that reading so labels,
/// colors and Coach agree, including on half points from imported histories.
public enum RecoveryBand: String, Sendable {
    case low = "Low", moderate = "Moderate", high = "High"

    public static func percent(_ value: Double?) -> Int? {
        guard let value, (0...100).contains(value) else { return nil }
        return Int(value.rounded(.toNearestOrAwayFromZero))
    }

    public init?(_ value: Double?) {
        guard let percent = Self.percent(value) else { return nil }
        self = percent < 34 ? .low : percent < 67 ? .moderate : .high
    }
}
