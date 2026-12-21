import SwiftUI

/// The same period selector controls the chart and its numeric summaries.
private struct CounterPeriodMenu: View {
    @Binding var period: CounterPeriod

    var body: some View {
        Menu {
            Picker("Counter period", selection: $period) {
                ForEach(CounterPeriod.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.inline)
        } label: {
            TelemetryChoice(text: period.rawValue)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Counter period, \(period.rawValue)")
    }
}

private extension CounterPeriod {
    var chartRange: String { self == .restart ? CounterPeriod.day.rawValue : rawValue }
}

private extension CounterHistory {
    /// A zero is an observed value, whereas a dash needs context for the reader.
    func text(_ period: CounterPeriod) -> String {
        count(period)?.formatted() ?? "—"
    }
}

/// Explain partial reports, sparse history and replies from firmware without these counters.
private struct CounterNote: View {
    let series: CounterHistory
    let period: CounterPeriod

    var body: some View {
        if series.count(.restart) == nil {
            Note("This counter was not in the last reply. Some nodes alternate groups of counters between replies.")
        } else if series.count(period) == nil {
            Note("This range needs readings at both ends from the same restart. Choose Since restart for the latest count.")
        } else if series.hourly(period).points.isEmpty {
            Note("Hourly charts need readings about an hour apart. Use Auto-read to collect more samples.")
        }
    }
}

/// Track the selected Reticulum counter across the chart, tables and History shortcut.
struct TelemetryNetwork: View {
    let samples: [TelemetrySample]
    let showHistory: (TelemetryCounter) -> Void
    @State private var selected = TelemetryCounter.relayed
    @State private var selection: CounterPeriod?
    @Environment(\.managerSize) private var size

    var body: some View {
        if !samples.reversed().contains(where: { sample in TelemetryCounter.network.contains { $0.value(in: sample) != nil } }) {
            Note("No network counters received. Some firmware versions omit them or alternate counter groups between replies.")
        } else if let latest = samples.last(where: { $0.failure == nil }) {
            let counts = Dictionary(uniqueKeysWithValues: TelemetryCounter.network.map {
                ($0, CounterHistory(samples: samples, counter: $0, endingAt: latest))
            })
            if let series = counts[selected] {
                let period = selection ?? (series.count(.day) == nil ? .restart : .day)
                VStack(spacing: 16) {
                    activity(series, period)
                    HStack(alignment: .top, spacing: 16) {
                        group("Announces & packets", "square.3.layers.3d", TelemetryCounter.packets, counts, period)
                        group("Routing", "point.3.connected.trianglepath.dotted", TelemetryCounter.routing, counts, period)
                    }
                    CounterNote(series: series, period: period)
                }
            }
        }
    }

    /// Show measured increases, leaving a gap whenever an hour lacks a comparable pair.
    private func activity(_ series: CounterHistory, _ period: CounterPeriod) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack {
                    Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.ice)
                    Text("Network activity")
                }.font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                CounterPeriodMenu(period: Binding(get: { period }, set: { selection = $0 }))
            }
            HStack {
                Menu {
                    Picker("Network counter", selection: $selected) {
                        ForEach(TelemetryCounter.network, id: \.self) { Text($0.title) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(TelemetryPalette.sea).frame(width: 9, height: 9)
                        Text("\(selected.title) per hour").font(.system(size: 16, weight: .medium))
                        Image(systemName: "chevron.down").font(.caption)
                    }.foregroundStyle(Color.pale)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .accessibilityLabel("Network counter, \(selected.title) per hour")
                Spacer()
                Text(series.text(period)).font(.system(size: size.roomy ? 29 : 23, weight: .semibold))
                    .monospacedDigit().minimumScaleFactor(0.75)
                    .accessibilityLabel("\(selected.title), \(period.rawValue), \(series.text(period))")
                Text("total").foregroundStyle(Color.pale)
            }.lineLimit(1)
            TelemetryPlot(series: series.hourly(period), title: "\(selected.title) per hour",
                          range: period.chartRange, tint: TelemetryPalette.sea, hourly: true, height: size.short ? 114 : 144)
            if period == .restart {
                Text("Chart · Last 24 hours").font(.system(size: 13)).foregroundStyle(TelemetryPalette.soft)
            }
        }.telemetryInset()
    }

    /// Keep the same scope on both lists, with a shortcut to the selected counter's complete history.
    private func group(_ title: String, _ symbol: String, _ counters: [TelemetryCounter],
                       _ counts: [TelemetryCounter: CounterHistory], _ period: CounterPeriod) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if size.width >= 1070 { Image(systemName: symbol) }
                Text(title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(period.rawValue).font(.system(size: 13)).foregroundStyle(TelemetryPalette.soft)
            }.font(.system(size: size.roomy ? 18 : 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.78)
                .frame(minHeight: 28)
            ForEach(counters, id: \.self) { metric in
                Line()
                StatusField(title: metric.title, value: counts[metric]?.text(period) ?? "—")
            }
            if counters == TelemetryCounter.routing {
                Line()
                Action("View history", "arrow.right", .link, 29) { showHistory(selected) }
                    .help("View \(selected.title) since each restart")
            }
        }.telemetryInset(size.width < 1070 ? 13 : 17)
    }
}

/// Compare LoRa integrity errors with channel contention without conflating the two signals.
struct TelemetryRadioHealth: View {
    let samples: [TelemetrySample]
    let sample: TelemetrySample
    let showHistory: (TelemetryCounter) -> Void
    @State private var selection: CounterPeriod?
    @Environment(\.managerSize) private var size

    var body: some View {
        if samples.reversed().contains(where: { $0.values["70"] != nil || $0.values["71"] != nil }) {
            health
        } else {
            Note("No radio health counters received. Support depends on the radio and firmware.")
        }
    }

    private var health: some View {
        let crc = CounterHistory(samples: samples, counter: .crc, endingAt: sample)
        let busy = CounterHistory(samples: samples, counter: .busy, endingAt: sample)
        let period = selection ?? (busy.count(.day) == nil && crc.count(.day) == nil ? .restart : .day)
        return VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    HStack {
                        Image(systemName: "waveform.path").foregroundStyle(Color.coral)
                        Text("Radio health")
                    }.font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    CounterPeriodMenu(period: Binding(get: { period }, set: { selection = $0 }))
                }
                HStack(spacing: 16) {
                    summary(.crc, crc, period)
                    RailLine().frame(height: 76)
                    summary(.busy, busy, period)
                }
            }.telemetryInset()
            HStack(spacing: 16) {
                chart(.crc, crc, period)
                chart(.busy, busy, period)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("LoRa radio", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Action("View history", "arrow.right", .link, 24) {
                        showHistory(crc.count(.restart) == nil ? .busy : .crc)
                    }
                }
                Line()
                HStack {
                    radioValue("RSSI", .rssi)
                    radioValue("SNR", .snr)
                    radioValue("Channel use", .channel)
                    radioValue("Airtime", .airtime)
                }
            }.telemetryInset()
            CounterNote(series: busy.count(.restart) == nil ? crc : busy, period: period)
        }
    }

    /// Place the selected count beside comparable periods and identify unavailable hardware readings.
    private func summary(_ counter: TelemetryCounter, _ series: CounterHistory, _ period: CounterPeriod) -> some View {
        let alternate: CounterPeriod = period == .hour ? .day : .hour
        let other: CounterPeriod = period == .restart ? .day : .restart
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: counter == .crc ? "waveform.path" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(counter == .crc ? Color.amber : TelemetryPalette.sea)
                Text(counter.title).foregroundStyle(Color.pale)
            }.font(.system(size: 16, weight: .medium))
            Text(series.text(period)).font(.system(size: size.roomy ? 38 : 30, weight: .semibold)).monospacedDigit()
            if series.count(.restart) == nil {
                Text("Not reported in this reply")
            } else {
                Text("\(series.text(alternate)) \(alternate.rawValue.lowercased())  ·  \(series.text(other)) \(other.rawValue.lowercased())")
                    .foregroundStyle(Color.pale).monospacedDigit()
            }
        }.font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    /// Keep both charts on the same time scale, using bar marks for discrete CRC errors.
    private func chart(_ counter: TelemetryCounter, _ series: CounterHistory, _ period: CounterPeriod) -> some View {
        let title = counter == .crc ? "CRC errors per hour" : "Busy waits per hour"
        return VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if period == .restart {
                Text(period.chartRange).font(.system(size: 13)).foregroundStyle(TelemetryPalette.soft)
            }
            TelemetryPlot(series: series.hourly(period), title: title, range: period.chartRange,
                          tint: counter == .crc ? .amber : TelemetryPalette.sea, compact: true,
                          hourly: true, bars: counter == .crc, height: size.short ? 105 : (size.roomy ? 181 : 137))
        }.telemetryInset()
    }

    /// Keep the latest signal and channel readings alongside the selected time series.
    private func radioValue(_ label: String, _ measure: TelemetryMeasure) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).foregroundStyle(Color.pale)
            Text(measure.text(in: sample)).font(.system(size: size.roomy ? 25 : 20, weight: .semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityElement(children: .combine)
    }
}
