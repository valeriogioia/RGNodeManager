import Foundation

/// Monotonic counts from the node. Routing gauges and transfer progress are snapshots, not counters.
enum TelemetryCounter: Int, CaseIterable {
    case unacknowledged = 54, doubts
    case announces = 59, rebroadcast, keptOffLoRa, rejected
    case requests, answered, forwarded, learned, changes
    case relayed, duplicates, crc, busy

    static let packets: [Self] = [.announces, .rebroadcast, .keptOffLoRa, .rejected, .relayed, .duplicates]
    static let routing: [Self] = [.requests, .answered, .forwarded, .learned, .changes]
    static let network = packets + routing

    var title: String {
        switch self {
        case .unacknowledged: "Unacknowledged replies"
        case .doubts: "Route doubts"
        case .announces: "Announces received"
        case .rebroadcast: "Announces rebroadcast"
        case .keptOffLoRa: "Kept off LoRa"
        case .rejected: "Stamp rejected"
        case .requests: "Path requests received"
        case .answered: "Path requests answered"
        case .forwarded: "Path requests forwarded"
        case .learned: "Paths learned"
        case .changes: "Next hop changes"
        case .relayed: "Packets relayed"
        case .duplicates: "Duplicates dropped"
        case .crc: "LoRa CRC errors"
        case .busy: "Channel busy waits"
        }
    }

    /// Keep a missing group distinct from a measured zero, including on earlier firmware.
    func value(in sample: TelemetrySample) -> Int64? {
        guard sample.failure == nil else { return nil }
        return sample.values[String(rawValue)]
    }
}

/// A period ends at the most recent signed reply, never at the time the view happens to draw.
enum CounterPeriod: String, CaseIterable {
    case hour = "Last hour"
    case sixHours = "Last 6 hours"
    case day = "Last 24 hours"
    case restart = "Since restart"

    var hours: Int? {
        switch self {
        case .hour: 1
        case .sixHours: 6
        case .day: 24
        case .restart: nil
        }
    }
}

extension TelemetrySample {
    /// A later uptime can still belong to a new boot if the time between readings exceeded it.
    func startsNewRun(after previous: TelemetrySample) -> Bool {
        let elapsed = date.timeIntervalSince(previous.date)
        guard elapsed > 0 else { return true }
        guard let uptime = values["2"], let old = previous.values["2"] else { return false }
        return uptime < old || Double(uptime) + (duration ?? 0) + 1 < elapsed
    }
}

/// Compare observations near hour boundaries. Use only measured endpoints, even when the node
/// omitted the counter group from an intermediate reply.
struct CounterHistory {
    private struct Observation {
        let sample: TelemetrySample
        let count: Int64
        let run: Int
    }

    private let end: Date
    private let readings: [Observation?]
    private static let maxDrift: TimeInterval = 600

    /// Allow a two-minute reply window and up to half a scheduled poll of drift, capped at ten minutes.
    init(samples: [TelemetrySample], counter: TelemetryCounter, endingAt last: TelemetrySample) {
        end = last.date
        var hours = [Observation?](repeating: nil, count: 25)
        var newer: TelemetrySample?
        var nextCount: Int64?
        var run = 0
        for sample in samples.reversed() where sample.failure == nil {
            let age = last.date.timeIntervalSince(sample.date)
            guard age <= 86_400 + Self.maxDrift, age >= 0 else { break }
            if let newer, newer.startsNewRun(after: sample) {
                run += 1
                nextCount = nil
            }
            newer = sample
            guard let count = counter.value(in: sample) else { continue }
            if let nextCount, count > nextCount { run += 1 }
            nextCount = count
            let hour = Int((age / 3600).rounded())
            guard hour != 0 || sample.id == last.id else { continue }
            let offset = abs(age - Double(hour * 3600))
            let tolerance = min(Self.maxDrift, max(120, Double(sample.interval ?? 0) / 2))
            guard offset <= tolerance else { continue }
            if let existing = hours[hour] {
                let other = last.date.timeIntervalSince(existing.sample.date)
                if abs(other - Double(hour * 3600)) <= offset { continue }
            }
            hours[hour] = Observation(sample: sample, count: count, run: run)
        }
        readings = hours
    }

    /// Return the count since boot, or the change over a complete, comparable window.
    func count(_ period: CounterPeriod) -> Int64? {
        guard let latest = readings[0] else { return nil }
        guard let hours = period.hours else { return latest.count }
        guard let baseline = readings[hours], baseline.run == latest.run else { return nil }
        return latest.count - baseline.count
    }

    /// Use a one-day chart for the since-restart summary so the display always has bounded work.
    func hourly(_ period: CounterPeriod) -> TelemetrySeries {
        let length = period.hours ?? 24
        var series = TelemetrySeries(domain: end.addingTimeInterval(-Double(length * 3600))...end)
        var segment = 0
        for hour in (0..<length).reversed() {
            guard let start = readings[hour + 1], let finish = readings[hour], start.run == finish.run else {
                segment += 1
                series.unavailable += 1
                continue
            }
            series.points.append(.init(
                id: finish.sample.id, date: finish.sample.date, value: Double(finish.count - start.count),
                segment: segment))
        }
        return series
    }
}
