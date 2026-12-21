import Foundation
import Testing

@testable import RGNodeManager

/// Make an isolated signed-sample equivalent with an optional counter group and a known uptime.
private func counterReading(_ seconds: Int, _ value: Int64?, uptime: Int64? = nil) -> TelemetrySample {
    var values: [String: Int64] = ["2": uptime ?? Int64(200_000 + seconds), "10": -90]
    values["68"] = value
    return TelemetrySample(date: Date(timeIntervalSince1970: Double(seconds)), values: values,
                           duration: 0.8, interval: 900)
}

/// Match the on-air unsigned types without rejecting existing histories with signed radio readings.
@Test func telemetryExtendedBounds() {
    let ranges: [Int: ClosedRange<Int64>] = [
        50: 0...255, 52: 1...4, 53: 0...65535, 56: 0...512, 57: 1...512, 58: 0...16,
    ]
    for id in 50...71 {
        let range = ranges[id] ?? (0...Int64(UInt32.max))
        for value in [range.lowerBound, range.upperBound] {
            #expect(TelemetrySample(values: [String(id): value], duration: 0.25).valid)
        }
        for value in [range.lowerBound - 1, range.upperBound + 1] {
            #expect(!TelemetrySample(values: [String(id): value], duration: 0.25).valid)
        }
    }
    #expect(!TelemetrySample(values: ["72": 0], duration: 1).valid)
    #expect(!TelemetrySample(values: ["051": 1], duration: 1).valid)
    #expect(TelemetryCounter.network.map(\.rawValue).sorted() == Array(59...69))
    #expect(TelemetryCounter.allCases.map(\.rawValue) == [54, 55] + Array(59...71))
}

/// Every new field must survive a disk round trip and CSV export alongside the legacy readings.
@Test func telemetryAllExtendedFieldsPersist() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = TelemetryStore(profile: folder.appendingPathComponent("profile.json"))
    let updater = String(repeating: "a", count: 32)
    let node = String(repeating: "b", count: 32)
    var values = Dictionary(uniqueKeysWithValues: (1...71).map { (String($0), Int64($0)) })
    values["52"] = 1
    values["58"] = 16
    values["71"] = Int64(UInt32.max)
    let extended = TelemetrySample(values: values, duration: 0.25)
    let legacy = TelemetrySample(values: ["10": -95, "49": 0], duration: 1)
    _ = try await store.append(legacy, updater: updater, node: node)
    _ = try await store.append(extended, updater: updater, node: node)
    let records = try await store.load(updater: updater, node: node)
    #expect(records == [legacy, extended])
    let rows = telemetryCSV(records).components(separatedBy: "\r\n").map {
        $0.split(separator: ",", omittingEmptySubsequences: false)
    }
    for id in 50...71 {
        let index = try #require(rows[0].firstIndex(of: Substring("raw_metric_\(id)")))
        #expect(rows[1][index].isEmpty)
        #expect(Int64(rows[2][index]) == values[String(id)])
    }
}

/// A missing intervening counter group is not an event and a true zero change remains visible.
@Test func telemetryObservedIncreases() {
    var samples = (0...24).map { counterReading($0 * 3600, Int64(200 + $0 * 8)) }
    samples.insert(counterReading(84500, nil), at: 24)
    let last = samples.removeLast()
    let jittered = counterReading(86400 + 45, last.values["68"])
    samples.append(jittered)
    let history = CounterHistory(samples: samples, counter: .relayed, endingAt: jittered)
    #expect(history.count(.hour) == 8)
    #expect(history.count(.day) == 192)
    #expect(history.count(.sixHours) == 48)
    #expect(history.count(.restart) == 392)
    #expect(history.hourly(.day).points.map(\.value) == Array(repeating: 8.0, count: 24))
    #expect(history.hourly(.restart).points.count == 24)
    let zero = counterReading(90000, 392)
    let stopped = CounterHistory(samples: samples + [zero], counter: .relayed, endingAt: zero)
    #expect(stopped.count(.hour) == 0)
    #expect(stopped.hourly(.hour).points.first?.value == 0)
}

/// Do not derive a rate or a period total through a reset, wrap, backward clock or unmeasured endpoint.
@Test func telemetryResetGaps() {
    let initial = counterReading(0, 100, uptime: 9_000)
    for next in [counterReading(3600, 101, uptime: 15), counterReading(3600, 2)] {
        let history = CounterHistory(samples: [initial, next], counter: .relayed, endingAt: next)
        #expect(history.count(.hour) == nil)
        #expect(history.hourly(.day).points.isEmpty)
        #expect(history.count(.restart) == next.values["68"])
    }
    #expect(counterReading(3600, 20, uptime: 100).startsNewRun(after: counterReading(0, 5, uptime: 40)))
    #expect(initial.startsNewRun(after: counterReading(3600, 200)))
    let latest = counterReading(21600, 250)
    let sparse = CounterHistory(samples: [initial, latest], counter: .relayed, endingAt: latest)
    #expect(sparse.count(.sixHours) == 150)
    #expect(sparse.count(.day) == nil)
    #expect(sparse.hourly(.sixHours).points.isEmpty)
    let reset = counterReading(12000, 1, uptime: 1)
    let across = CounterHistory(samples: [initial, reset, latest], counter: .relayed, endingAt: latest)
    #expect(across.count(.sixHours) == nil)
}

/// A missing counter in the current reply does not reuse an old reading or substitute RSSI.
@Test func telemetryCounterHistoryGaps() {
    let last = counterReading(10800, nil)
    let samples = [counterReading(0, 1), counterReading(3600, 9), counterReading(7200, 0), last]
    let history = CounterHistory(samples: samples, counter: .relayed, endingAt: last)
    #expect(history.count(.restart) == nil)
    #expect(history.count(.hour) == nil)
    #expect(history.hourly(.sixHours).points.map(\.value) == [8])
    let series = TelemetrySeries(samples: samples, measure: .rssi, window: .all, now: last.date, counter: .relayed)
    #expect(series.points.map(\.value) == [1, 9, 0])
    #expect(series.unavailable == 1)
    #expect(series.points[1].segment != series.points[2].segment)
}

/// Accept ordinary polling drift, but never treat a distant sample as a nearby reading.
@Test func telemetryScheduledDrift() {
    let last = counterReading(86400, 202)
    let close = CounterHistory(samples: [counterReading(300, 140), last], counter: .relayed, endingAt: last)
    #expect(close.count(.day) == 62)
    let distant = CounterHistory(samples: [counterReading(1800, 140), last], counter: .relayed, endingAt: last)
    #expect(distant.count(.day) == nil)
}
