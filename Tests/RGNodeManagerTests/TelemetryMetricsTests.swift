import Foundation
import Testing

@testable import RGNodeManager

/// Keep fractional and signed units, boot duration, both firmware encodings and optional flags distinct.
@Test func telemetryMeasurementConversions() {
    let sample = TelemetrySample(
        values: [
            "2": 570720, "3": 4032, "4": 0x311, "7": 1160, "8": 32, "9": -117, "10": -91, "11": -29,
            "34": -58, "42": 256, "44": 7, "48": 0x020107,
        ],
        duration: 0.6, batteryPercent: 82.5)
    #expect(TelemetryMeasure.voltage.value(in: sample) == 4.032)
    #expect(TelemetryMeasure.charge.value(in: sample) == 82.5)
    #expect(TelemetryMeasure.channel.value(in: sample) == 11.6)
    #expect(TelemetryMeasure.airtime.value(in: sample) == 0.32)
    #expect(TelemetryMeasure.rssi.value(in: sample) == -91)
    #expect(TelemetryMeasure.snr.value(in: sample) == -7.25)
    #expect(TelemetryMeasure.noise.value(in: sample) == -117)
    #expect(TelemetryMeasure.wifi.value(in: sample) == -58)
    #expect(TelemetryMeasure.reply.value(in: sample) == 0.6)
    #expect(sample.uptimeText == "6d 14h 32m")
    #expect(sample.telemetryFlag(1) == false)
    #expect(sample.telemetryFlag(4) == true)
    #expect(sample.telemetryFlag(9) == true)
    #expect(sample.updateStateText == "On trial")
    #expect(sample.firmwareVersionText == "2.1.7")
    #expect(TelemetrySample(values: ["42": 0x0201]).firmwareVersionText == "2.0.1")
}

/// Check that absent flags and sensors never produce an artificial zero in a card or chart.
@Test func telemetryOmittedSensors() {
    let sample = TelemetrySample(values: ["8": 0])
    #expect(sample.telemetryFlag(4) == nil)
    #expect(TelemetryMeasure.airtime.value(in: sample) == 0)
    #expect(TelemetryMeasure.charge.value(in: sample) == nil)
    #expect(TelemetryMeasure.voltage.text(in: sample) == "—")
    #expect(TelemetryMeasure.snr.text(in: sample) == "—")
}

/// Preserve actual timestamps and split the line at a timeout, a missing sensor and a scheduling pause.
@Test func telemetryPlotGaps() {
    let now = Date(timeIntervalSince1970: 86400)
    let offsets: [Double] = [-22_000, -7200, -6300, -5400, -4500, -3600, -2700, 0]
    let samples = offsets.map { offset -> TelemetrySample in
        var values: [String: Int64] = ["10": -91]
        if offset == -3600 { values = ["2": 100] }
        if offset == -5400 { values = [:] }
        return TelemetrySample(
            date: now.addingTimeInterval(offset), values: values,
            failure: offset == -5400 ? "Timed out" : nil, interval: 900)
    }
    let series = TelemetrySeries(samples: samples, measure: .rssi, window: .sixHours, now: now)
    #expect(series.points.map(\.segment) == [0, 0, 1, 2, 3])
    #expect(series.points.first?.date == samples[1].date)
    #expect(series.points.last?.date == now)
    #expect(series.missed == 1)
    #expect(series.unavailable == 1)
    let all = TelemetrySeries(samples: samples, measure: .rssi, window: .all, now: now)
    #expect(all.points.count == series.points.count + 1)
}

/// Keep isolated manual readings visible and avoid drawing through long breaks between them.
@Test func telemetryManualReadings() {
    let now = Date(timeIntervalSince1970: 86400)
    let earlier = TelemetrySample(date: now.addingTimeInterval(-12 * 3600), values: ["3": 4100])
    let latest = TelemetrySample(date: now, values: ["3": 4100])
    let single = TelemetrySeries(samples: [latest], measure: .voltage, window: .all, now: now)
    #expect(single.domain.lowerBound < now)
    #expect(single.points.map(\.value) == [4.1])
    let series = TelemetrySeries(samples: [earlier, latest], measure: .voltage, window: .day, now: now)
    #expect(series.points.map(\.segment) == [0, 1])
}

/// Verify UTC and locale-independent numeric output, raw IDs, omitted fields and CSV quoting.
@Test func telemetryExportRows() {
    let samples = [
        TelemetrySample(date: Date(timeIntervalSince1970: 0), values: ["11": -29, "3": 4040], duration: 0.625),
        TelemetrySample(date: Date(timeIntervalSince1970: 900), values: [:], failure: "=A1,\"error\"", interval: 900),
    ]
    let lines = telemetryCSV(samples).components(separatedBy: "\r\n")
    #expect(lines.count == 4)
    #expect(lines[0].hasSuffix("raw_metric_3,raw_metric_11"))
    #expect(lines[1].hasPrefix("1970-01-01T00:00:00.000Z,received,"))
    #expect(lines[1].contains(",-7.25,,,4.04,"))
    #expect(lines[1].hasSuffix(",0.625,4040,-29"))
    #expect(lines[2].contains(",\"failed - =A1,\"\"error\"\"\",900,"))
    #expect(lines[2].hasSuffix(",,,"))
}
