import Charts
import SwiftUI

enum TelemetryPalette {
    static let sea = Color(rgb: 0x59D9C6)
    static let violet = Color(rgb: 0xB49AFF)
    static let soft = Color(rgb: 0xAFB6D7)
    static let grid = Color(rgb: 0x393F59)
}

extension View {
    /// Apply the inset indigo grouping used throughout Telemetry.
    func telemetryInset(_ padding: CGFloat = 18) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(rgb: 0x14162C), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(TelemetryPalette.grid))
    }
}

/// A label for a native menu with its current selection and optional leading symbol.
struct TelemetryChoice: View {
    let text: String
    var icon = ""

    var body: some View {
        HStack(spacing: 8) {
            if !icon.isEmpty { Image(systemName: icon).foregroundStyle(Color.ice) }
            Text(text)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.pale)
        }.font(.system(size: 14, weight: .medium)).fixedSize()
            .padding(.horizontal, 12).frame(height: 32)
            .background(Color.navy, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.border))
    }
}

struct TelemetryChart: View {
    let samples: [TelemetrySample]
    let overview: Bool
    @State private var measure: TelemetryMeasure
    @State private var window: TelemetryWindow
    @Environment(\.managerSize) private var size

    /// Default to a six-hour battery view or a full day of received signal levels.
    init(samples: [TelemetrySample], overview: Bool = false) {
        self.samples = samples
        self.overview = overview
        _measure = State(initialValue: overview ? .voltage : .rssi)
        _window = State(initialValue: overview ? .sixHours : .day)
    }

    private var title: String {
        if overview { return "Battery voltage" }
        switch measure {
        case .rssi, .snr, .noise, .wifi: return "Signal history"
        case .charge, .voltage: return "Battery history"
        case .airtime, .channel: return "Channel history"
        case .reply: return "Reply history"
        }
    }

    private var tint: Color {
        switch measure {
        case .charge, .voltage, .snr: TelemetryPalette.sea
        case .noise, .wifi: TelemetryPalette.violet
        default: .ice
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !overview {
                    Menu {
                        Picker("Measurement", selection: $measure) {
                            ForEach(TelemetryMeasure.allCases, id: \.self) { Text($0.title) }
                        }.pickerStyle(.inline)
                    } label: {
                        TelemetryChoice(text: measure.title, icon: "waveform")
                    }
                    .accessibilityLabel("Measurement, \(measure.title)")
                }
                Menu {
                    Picker("Time range", selection: $window) {
                        ForEach(TelemetryWindow.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.inline)
                } label: {
                    TelemetryChoice(text: window.rawValue, icon: overview ? "" : "calendar")
                }
                .accessibilityLabel("Time range, \(window.rawValue)")
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let series = TelemetrySeries(samples: samples, measure: measure, window: window, now: .now)
                let values = series.points.map(\.value)
                if let low = values.min(), let high = values.max() {
                    VStack(spacing: 12) {
                        plot(series, low: low, high: high)
                        legend(series, low: low, high: high)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line").font(.title2)
                        Text("No readings for \(measure.title) in this range.")
                        if !overview { Text(counts(series)) }
                    }.font(.system(size: 14)).foregroundStyle(Color.pale).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).frame(height: plotHeight + 28)
                }
            }
        }.telemetryInset()
    }

    private var plotHeight: CGFloat { overview && !size.short ? 194 : 152 }

    /// Keep a visible span even when every observation has the same value.
    private func plot(_ series: TelemetrySeries, low: Double, high: Double) -> some View {
        let padding = max((high - low) * 0.12, measure.unit == "dBm" ? 1 : 0.01)
        let baseline = low - padding
        let last = series.points.last?.id
        let span = series.domain.upperBound.timeIntervalSince(series.domain.lowerBound)
        let divisions = overview ? (size.roomy ? 4 : 2) : (span < 360 || !size.roomy ? 4 : 6)
        let dates = (0...divisions).map {
            series.domain.lowerBound.addingTimeInterval(span * Double($0) / Double(divisions))
        }
        return Chart(series.points) { point in
            let time = PlottableValue.value("Time", point.date)
            let value = PlottableValue.value(measure.title, point.value)
            let segment = PlottableValue.value("Segment", point.segment)
            AreaMark(x: time, yStart: .value("Baseline", baseline), yEnd: value, series: segment)
                .foregroundStyle(
                    LinearGradient(
                        colors: [tint.opacity(0.3), tint.opacity(0.01)], startPoint: .top, endPoint: .bottom)
                )
                .accessibilityHidden(true)
            LineMark(x: time, y: value, series: segment)
                .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 2.2, lineJoin: .round))
                .accessibilityHidden(true)
            PointMark(x: time, y: value)
                .foregroundStyle(tint).symbolSize(point.id == last ? 50 : series.points.count > 50 ? 8 : 18)
                .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .shortened))
                .accessibilityValue(measure.format(point.value))
        }
        .chartXScale(domain: series.domain, range: .plotDimension(startPadding: 5, endPadding: 6))
        .chartYScale(domain: baseline...(high + padding))
        .chartXAxis {
            AxisMarks(values: dates) { item in
                let anchor: UnitPoint = item.index == 0 ? .topLeading : item.index == divisions ? .topTrailing : .top
                AxisValueLabel(centered: false, anchor: anchor) {
                    if let date = item.as(Date.self) {
                        if span > 3 * 86400 {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                        } else if span < 360 {
                            Text(date, format: .dateTime.hour().minute().second())
                        } else {
                            Text(date, format: .dateTime.hour().minute())
                        }
                    }
                }.foregroundStyle(TelemetryPalette.soft)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.8, dash: [3, 4])).foregroundStyle(TelemetryPalette.grid)
                AxisValueLabel().foregroundStyle(TelemetryPalette.soft)
            }
        }
        .chartLegend(.hidden).frame(height: plotHeight)
        .accessibilityLabel("\(measure.title), \(window.rawValue)")
    }

    /// Count failed requests separately from measurements omitted in a successful reply.
    private func counts(_ series: TelemetrySeries) -> String {
        let n = series.points.count
        let absent = series.unavailable > 0 ? "  ·  \(series.unavailable) unavailable" : ""
        return "\(n) \(n == 1 ? "reading" : "readings")  ·  \(series.missed) missed" + absent
    }

    /// Summarize only the measurements plotted in the chosen period.
    private func legend(_ series: TelemetrySeries, low: Double, high: Double) -> some View {
        HStack(spacing: 7) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text((overview ? "Voltage" : measure.title) + " (\(measure.unit))")
            Spacer(minLength: 0)
            if overview {
                Text("Low  \(measure.format(low))  ·  High  \(measure.format(high))")
            } else {
                Text(counts(series))
                if size.roomy { Text("·  Gaps show missing readings.").foregroundStyle(TelemetryPalette.soft) }
            }
        }.foregroundStyle(Color.pale).font(.system(size: 13.5)).monospacedDigit()
    }
}
