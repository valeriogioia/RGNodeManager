import Foundation

/// Indicative signal categories, not a measure of packet loss or link reliability.
enum SignalRating: Int {
    case poor = 1, weak, fair, good, excellent

    var label: String {
        switch self {
        case .poor: "Poor"
        case .weak: "Weak"
        case .fair: "Fair"
        case .good: "Good"
        case .excellent: "Excellent"
        }
    }

    /// Approximate RSSI bands describe received strength, independent of receiver sensitivity.
    static func strength(_ value: Double?) -> SignalRating? {
        guard let value, value.isFinite else { return nil }
        if value >= -65 { return .excellent }
        if value >= -85 { return .good }
        if value >= -100 { return .fair }
        if value >= -115 { return .weak }
        return .poor
    }

    /// Parse only an SF value read from the node, never a draft or an unrelated USB setting.
    static func factor(_ value: String?) -> Int? {
        guard let value, value.hasPrefix("SF"), let number = Int(value.dropFirst(2)),
              (5...12).contains(number), value == "SF\(number)" else { return nil }
        return number
    }

    /// Rate margin against typical SX1261/2 demodulation SNR, which varies by spreading factor.
    static func snr(_ value: Double?, factor: String?) -> SignalRating? {
        guard let value, value.isFinite, let factor = Self.factor(factor) else { return nil }
        let margin = value - (-2.5 * Double(factor - 4))
        if margin >= 12 { return .excellent }
        if margin >= 6 { return .good }
        if margin >= 3 { return .fair }
        if margin >= 0 { return .weak }
        return .poor
    }

    /// Explain that the present configuration may differ from that used for an older reception.
    static func factorDescription(_ value: String?) -> String {
        guard let sf = factor(value) else {
            return "Read the node settings to assess SNR for its spreading factor."
        }
        return "SNR estimate uses current SF\(sf). The setting may have changed since this reception."
    }
}
