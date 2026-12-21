import Foundation

/// Preserve every numeric metric alongside the chart units and the Mac's timestamps.
/// CSV consumers can use the firmware's metric numbers even after it adds new fields.
func telemetryCSV(_ samples: [TelemetrySample]) -> String {
    let ids = Set(samples.flatMap { $0.values.keys }.compactMap(Int.init)).sorted()
    let measures = TelemetryMeasure.allCases
    var names = ["timestamp_utc", "status", "interval_seconds"] + measures.map(\.rawValue)
    names += ids.map { "raw_metric_\($0)" }
    var csv = names.joined(separator: ",") + "\r\n"
    for sample in samples {
        let stamp = sample.date.ISO8601Format(
            .iso8601(timeZone: .gmt).time(includingFractionalSeconds: true).timeZone(separator: .colon))
        let status = sample.failure.map(csvFailure) ?? "received"
        var fields = [stamp, status, sample.interval.map(String.init) ?? ""]
        fields += measures.map { measure in
            measure.value(in: sample).map { String($0) } ?? ""
        }
        fields += ids.map { sample.values[String($0)].map(String.init) ?? "" }
        csv += fields.joined(separator: ",") + "\r\n"
    }
    return csv
}

/// Prefix status text with a literal word so spreadsheets cannot interpret it as a formula.
private func csvFailure(_ label: String) -> String {
    let escaped = label.replacingOccurrences(of: "\"", with: "\"\"")
    return "\"failed - \(escaped)\""
}
