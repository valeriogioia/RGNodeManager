import Foundation

/// Human-scale readings shared by the snapshot, history chart and CSV columns.
enum TelemetryMeasure: String, CaseIterable {
    case rssi = "lora_rssi_dbm"
    case snr = "lora_snr_db"
    case noise = "lora_noise_floor_dbm"
    case wifi = "wifi_rssi_dbm"
    case voltage = "battery_volts"
    case charge = "battery_percent"
    case airtime = "lora_airtime_percent"
    case channel = "channel_utilization_percent"
    case reply = "reply_seconds"

    var title: String {
        switch self {
        case .rssi: "LoRa RSSI"
        case .snr: "LoRa SNR"
        case .noise: "Noise floor"
        case .wifi: "Wi-Fi RSSI"
        case .voltage: "Battery voltage"
        case .charge: "Battery charge"
        case .airtime: "LoRa airtime"
        case .channel: "Channel utilization"
        case .reply: "Reply time"
        }
    }

    var unit: String {
        switch self {
        case .rssi, .noise, .wifi: "dBm"
        case .snr: "dB"
        case .voltage: "V"
        case .charge, .airtime, .channel: "%"
        case .reply: "s"
        }
    }

    /// Convert firmware millivolts, quarter-decibels and ten-thousandths exactly once.
    func value(in sample: TelemetrySample) -> Double? {
        guard sample.failure == nil else { return nil }
        switch self {
        case .rssi: return sample.values["10"].map(Double.init)
        case .snr: return sample.values["11"].map { Double($0) / 4 }
        case .noise: return sample.values["9"].map(Double.init)
        case .wifi: return sample.values["34"].map(Double.init)
        case .voltage: return sample.values["3"].map { Double($0) / 1000 }
        case .charge: return sample.batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        case .airtime: return sample.values["8"].map { Double($0) / 100 }
        case .channel: return sample.values["7"].map { Double($0) / 100 }
        case .reply: return sample.duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
    }

    /// Keep a missing measurement distinct from an observed zero.
    func text(in sample: TelemetrySample) -> String {
        value(in: sample).map(format) ?? "—"
    }

    /// Use the precision reported by the sensor and a sign for positive SNR.
    func format(_ value: Double) -> String {
        let digits: ClosedRange<Int>
        switch self {
        case .voltage: digits = 2...3
        case .snr, .reply: digits = 1...2
        case .airtime, .channel: digits = 0...2
        case .charge: digits = 0...1
        default: digits = 0...0
        }
        let number = value.formatted(.number.precision(.fractionLength(digits)))
        let sign = self == .snr && value > 0 ? "+" : ""
        return sign + number.replacingOccurrences(of: "-", with: "−") + (unit == "%" ? "%" : " " + unit)
    }
}

extension TelemetrySample {
    /// Preserve the unknown state when the node omitted its connection and power flags.
    func telemetryFlag(_ bit: Int) -> Bool? {
        values["4"].map { $0 & (1 << bit) != 0 }
    }

    /// Format an unscaled packet count or memory reading.
    func metricText(_ key: String, unit: String = "") -> String {
        values[key].map { $0.formatted() + unit } ?? "—"
    }

    var uptimeText: String {
        guard let seconds = values["2"], seconds >= 0 else { return "—" }
        let days = seconds / 86_400
        let hours = seconds / 3600 % 24
        let minutes = seconds / 60 % 60
        if days > 0 { return "\(days)d \(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(seconds % 60)s" }
        return "\(seconds)s"
    }

    var firmwareVersionText: String {
        if let n = values["48"], (0...0xFF_FFFF).contains(n) {
            return "\(n >> 16).\((n >> 8) & 255).\(n & 255)"
        }
        if let n = values["42"], (0...0xFFFF).contains(n) { return "\(n >> 8).0.\(n & 255)" }
        return "—"
    }

    var updateStateText: String {
        guard let code = values["44"] else { return "—" }
        switch code {
        case 0: return "Idle"
        case 3: return "Receiving"
        case 4: return "Building"
        case 5: return "Ready"
        case 7: return "On trial"
        case 8: return "Failed"
        default: return "Unknown (\(code))"
        }
    }

    var radioSettingsText: String {
        let parts = [
            values["37"].map { (Double($0) / 1e6).formatted(.number.precision(.fractionLength(3...6))) + " MHz" },
            values["38"].map { (Double($0) / 1000).formatted() + " kHz" },
            values["39"].map { "SF\($0)" },
            values["40"].map { "CR 4/\($0)" },
        ].compactMap { $0 }
        return parts.isEmpty ? "Radio settings unavailable" : parts.joined(separator: "   ·   ")
    }
}

/// Time windows shared by the overview and history menus.
enum TelemetryWindow: String, CaseIterable {
    case sixHours = "Last 6 hours"
    case day = "Last 24 hours"
    case week = "Last 7 days"
    case all = "All readings"

    /// Keep the fixed windows relative to the Mac's clock, including quiet periods.
    func domain(for samples: [TelemetrySample], now: Date) -> ClosedRange<Date> {
        switch self {
        case .sixHours: return now.addingTimeInterval(-6 * 3600)...now
        case .day: return now.addingTimeInterval(-24 * 3600)...now
        case .week: return now.addingTimeInterval(-7 * 24 * 3600)...now
        case .all:
            let end = samples.last?.date ?? now
            return min(samples.first?.date ?? end, end.addingTimeInterval(-60))...end
        }
    }
}

/// Divide the chosen series at failures, unavailable measurements and skipped intervals.
struct TelemetrySeries {
    struct Point: Identifiable {
        let id: UUID
        let date: Date
        let value: Double
        let segment: Int
    }

    let domain: ClosedRange<Date>
    var points = [Point]()
    var missed = 0
    var unavailable = 0

    /// Start a series with a fixed domain for hourly counter changes.
    init(domain: ClosedRange<Date>) {
        self.domain = domain
    }

    /// Allow some schedule jitter. Use an hour as a reference between two unscheduled reads.
    init(samples: [TelemetrySample], measure: TelemetryMeasure, window: TelemetryWindow, now: Date,
         counter: TelemetryCounter? = nil) {
        domain = window.domain(for: samples, now: now)
        var previous: TelemetrySample?
        var segment = 0
        for sample in samples where domain.contains(sample.date) {
            let reading: Double?
            if let counter { reading = counter.value(in: sample).map(Double.init) }
            else { reading = measure.value(in: sample) }
            guard let value = reading else {
                if sample.failure != nil { missed += 1 } else { unavailable += 1 }
                previous = nil
                segment += 1
                continue
            }
            if let previous {
                let interval = sample.interval ?? previous.interval ?? 3600
                let reset = counter != nil && (sample.startsNewRun(after: previous) || value < (points.last?.value ?? 0))
                if reset || sample.date.timeIntervalSince(previous.date) > Double(interval) * 1.5 { segment += 1 }
            }
            points.append(Point(id: sample.id, date: sample.date, value: value, segment: segment))
            previous = sample
        }
    }
}
