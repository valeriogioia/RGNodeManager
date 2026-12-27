import SwiftUI
import UniformTypeIdentifiers

private let radioIcon = "antenna.radiowaves.left.and.right"

struct TelemetryMeasurement: View {
    let title: String, icon: String, value: String, note: String
    var tint = Color.ice
    @Environment(\.managerSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).foregroundStyle(Color.pale)
            }.font(.system(size: 15, weight: .medium))
            Text(value).font(.system(size: size.roomy ? 27 : 23, weight: .semibold)).tracking(-0.5).monospacedDigit()
            Text(note).font(.system(size: 13.5)).foregroundStyle(TelemetryPalette.soft)
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.75)
            .accessibilityElement(children: .combine)
    }
}

private struct Snapshot: View {
    let sample: TelemetrySample
    var radio = false
    var airtimeLimit: Double?
    @Environment(\.managerSize) private var size

    private var divider: some View { Rectangle().fill(TelemetryPalette.grid).frame(width: 1, height: 69) }
    private var batteryNote: String {
        if sample.values["3"] == nil { return sample.batteryPercent == nil ? "Not reported" : "Estimated charge" }
        if sample.telemetryFlag(5) == true { return "Charging or full" }
        if let charge = TelemetryMeasure.charge.value(in: sample) {
            return TelemetryMeasure.charge.format(charge) + " estimated"
        }
        return sample.telemetryFlag(5) == false ? "Not charging" : "Voltage"
    }

    private var airtimeNote: String {
        if sample.telemetryFlag(4) == true { return "Airtime locked" }
        guard let airtimeLimit, airtimeLimit > 0 else { return "Last hour" }
        return "Last hour · \(airtimeLimit.formatted())% limit"
    }

    var body: some View {
        HStack(spacing: size.roomy ? 20 : 10) {
            if radio {
                TelemetryMeasurement(
                    title: "Last RSSI", icon: radioIcon, value: TelemetryMeasure.rssi.text(in: sample),
                    note: "LoRa reception")
                divider
                TelemetryMeasurement(
                    title: "Last SNR", icon: "waveform", value: TelemetryMeasure.snr.text(in: sample),
                    note: "Signal to noise", tint: TelemetryPalette.sea)
                divider
                TelemetryMeasurement(
                    title: "Noise floor", icon: "waveform.path", value: TelemetryMeasure.noise.text(in: sample),
                    note: "LoRa channel", tint: TelemetryPalette.violet)
                divider
                TelemetryMeasurement(
                    title: "TX power", icon: "arrow.up.right", value: sample.metricText("41", unit: " dBm"),
                    note: "Configured level", tint: .coral)
            } else {
                let battery = sample.values["3"] == nil ? TelemetryMeasure.charge : .voltage
                TelemetryMeasurement(
                    title: "Battery", icon: "battery.75percent", value: battery.text(in: sample),
                    note: batteryNote, tint: TelemetryPalette.sea)
                divider
                TelemetryMeasurement(
                    title: "Uptime", icon: "clock", value: sample.uptimeText, note: "Since last restart",
                    tint: TelemetryPalette.violet)
                divider
                TelemetryMeasurement(
                    title: "LoRa RSSI", icon: radioIcon, value: TelemetryMeasure.rssi.text(in: sample),
                    note: "Last received packet")
                divider
                TelemetryMeasurement(
                    title: "LoRa airtime", icon: "waveform.path", value: TelemetryMeasure.airtime.text(in: sample),
                    note: airtimeNote, tint: .coral)
            }
        }.telemetryInset(19)
    }
}

struct StatusField: View {
    let title: String
    let value: String
    var icon: String = ""
    var color = Color.white

    var body: some View {
        HStack(spacing: 7) {
            if !icon.isEmpty { Image(systemName: icon).foregroundStyle(Color.pale).frame(width: 21) }
            Text(title).foregroundStyle(Color.pale)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).foregroundStyle(color).monospacedDigit()
        }.font(.system(size: 15)).frame(minHeight: 29).lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityElement(children: .combine)
    }
}

struct TelemetryOverview: View {
    let samples: [TelemetrySample]
    let airtimeLimit: Double?
    let showHistory: () -> Void
    let showCounter: (TelemetryCounter) -> Void
    @Environment(\.managerSize) private var size

    var body: some View {
        if let sample = samples.last(where: { $0.failure == nil }) {
            VStack(spacing: 16) {
                Snapshot(sample: sample, airtimeLimit: airtimeLimit)
                HStack(alignment: .top, spacing: 16) {
                    TelemetryChart(samples: samples, overview: true)
                    connections(sample).frame(width: min(314, size.width * 0.25))
                }
                TelemetryRoute(sample: sample, showHistory: showCounter)
                nodeStatus(sample)
            }
        }
    }

    /// Show radio, network and local client state from the same signed reply.
    private func connections(_ sample: TelemetrySample) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connections").font(.system(size: 19, weight: .semibold)).frame(height: 32)
                .accessibilityAddTraits(.isHeader)
            connection(sample, "LoRa", radioIcon, 0, "Online", "Offline")
            Line()
            if sample.values["34"] != nil && sample.telemetryFlag(1) != false {
                StatusField(title: "Wi-Fi", value: TelemetryMeasure.wifi.text(in: sample), icon: "wifi")
                    .frame(maxHeight: .infinity)
            } else {
                connection(sample, "Wi-Fi", "wifi", 1)
            }
            if sample.telemetryFlag(6) == true {
                Line()
                connection(sample, "Ethernet", "cable.connector", 6)
            }
            Line()
            connection(sample, "Backbone", "square.3.layers.3d", 2)
            Line()
            connection(sample, "Local TCP", "server.rack", 3)
            Line()
            connection(sample, "Bluetooth", "wave.3.right", 7, "On", "Off")
        }.telemetryInset().frame(height: size.short ? 260 : 302)
    }

    /// Use explicit text as well as color, including for unavailable flags.
    private func connection(
        _ sample: TelemetrySample, _ title: String, _ icon: String, _ bit: Int,
        _ yes: String = "Connected", _ no: String = "Disconnected"
    ) -> some View {
        let state = sample.telemetryFlag(bit)
        return StatusField(
            title: title, value: state.map { $0 ? yes : no } ?? "—", icon: icon,
            color: state == true ? .ok : TelemetryPalette.soft
        ).frame(maxHeight: .infinity)
    }

    /// Summarize firmware, routing and power state with an action to inspect the history.
    private func nodeStatus(_ sample: TelemetrySample) -> some View {
        let guardOn = sample.telemetryFlag(8)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Node status", systemImage: "cpu").font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Action("View history", "arrow.right", .link, 24, run: showHistory)
            }
            Line()
            HStack(spacing: size.roomy ? 30 : 14) {
                VStack(spacing: 4) {
                    StatusField(title: "Firmware", value: sample.firmwareVersionText)
                    StatusField(title: "Update state", value: sample.updateStateText)
                }
                VStack(spacing: 4) {
                    StatusField(title: "Known paths", value: sample.metricText("27"))
                    StatusField(title: "Active links", value: sample.metricText("28"))
                }
                VStack(spacing: 4) {
                    StatusField(title: "Free heap", value: sample.metricText("29", unit: " KiB"))
                    StatusField(
                        title: "Battery Guard", value: guardOn.map { $0 ? "On" : "Off" } ?? "—",
                        color: guardOn == true ? .ok : .white)
                }
            }
        }.telemetryInset()
    }
}

/// Use the same bounded track for channel measurements and signed firmware progress.
struct TelemetryMeter: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(Color(rgb: 0x323854)).overlay(alignment: .leading) {
                Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }.frame(height: 9).accessibilityHidden(true)
    }
}

private struct ActivityMeter: View {
    let measure: TelemetryMeasure
    let sample: TelemetrySample
    var limit: Double?

    private var tint: Color { measure == .airtime ? TelemetryPalette.sea : .ice }
    private var percent: Double? { measure.value(in: sample) }
    private var scale: Double {
        guard let limit, limit > 0, limit <= 100 else { return 100 }
        return limit
    }
    private var legend: String {
        guard let percent else { return "Not reported by the node" }
        if measure == .channel { return "All transmitters on this channel" }
        if scale == 100 { return "Share of the hour spent transmitting" }
        let used = (percent / scale * 100).formatted(.number.precision(.fractionLength(0...1)))
        return "\(used)% of the configured \(scale.formatted())% hourly limit"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(measure == .airtime ? "Node airtime" : measure.title).font(.system(size: 17, weight: .medium))
                Spacer()
                Text(measure.text(in: sample)).font(.system(size: 19, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(tint)
            }.lineLimit(1).minimumScaleFactor(0.82)
            TelemetryMeter(fraction: (percent ?? 0) / scale, tint: tint)
            Text(legend).foregroundStyle(TelemetryPalette.soft).font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

struct TelemetryTraffic: View {
    let samples: [TelemetrySample]
    let airtimeLimit: Double?
    let showHistory: (TelemetryCounter) -> Void

    var body: some View {
        if let sample = samples.last(where: { $0.failure == nil }) {
            VStack(spacing: 16) {
                Snapshot(sample: sample, radio: true)
                activity(sample)
                interfaces(sample)
                TelemetryRadioHealth(samples: samples, sample: sample, showHistory: showHistory)
            }
        }
    }

    /// Normalize node airtime to its known hourly limit and channel activity to one hour.
    private func activity(_ sample: TelemetrySample) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Channel activity").font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Last hour").font(.system(size: 14)).foregroundStyle(TelemetryPalette.soft)
            }
            HStack(alignment: .top, spacing: 34) {
                ActivityMeter(measure: .airtime, sample: sample, limit: airtimeLimit)
                ActivityMeter(measure: .channel, sample: sample)
            }
            Line()
            HStack(spacing: 11) {
                Image(systemName: radioIcon).foregroundStyle(Color.ice)
                Text(sample.radioSettingsText)
                Spacer()
                if let locked = sample.telemetryFlag(4) {
                    Label(
                        locked ? "Airtime locked" : "No airtime lock",
                        systemImage: locked ? "lock" : "checkmark.circle"
                    )
                    .foregroundStyle(locked ? Color.amber : .ok)
                }
            }.font(.system(size: 14, weight: .medium))
            if sample.telemetryFlag(9) == true {
                Note("The node is holding transit frames at its airtime limit.", "pause.circle", .amber)
            }
        }.telemetryInset(19)
    }

    /// Keep cumulative counts separate from the last-hour gauges.
    private func interfaces(_ sample: TelemetrySample) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Interface traffic").font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Since restart  ·  \(sample.uptimeText)").foregroundStyle(TelemetryPalette.soft)
                    .font(.system(size: 14))
            }.padding(.bottom, 5)
            VStack(spacing: 7) {
                tableHeader("Interface", "RX packets", "TX packets", "Received", "Sent")
                Line()
                trafficRow(sample, "LoRa", radioIcon, .ice, 13)
                Line()
                trafficRow(sample, "WAN · Backbone", "square.3.layers.3d", TelemetryPalette.violet, 17)
                Line()
                trafficRow(sample, "LAN · Local TCP", "server.rack", TelemetryPalette.sea, 21)
            }
            Line()
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                Text("Firewall blocked  \(sample.metricText("25"))")
                Spacer()
                Text("LoRa queue drops  \(sample.metricText("12"))")
                Spacer()
                Text("Transit frames held  \(sample.metricText("49"))")
            }.font(.system(size: 14)).foregroundStyle(Color.pale).padding(.top, 3)
        }.telemetryInset()
    }

    /// Each interface has four consecutive IDs for RX and TX packets, then RX and TX bytes.
    private func trafficRow(
        _ sample: TelemetrySample, _ name: String, _ icon: String, _ tint: Color, _ start: Int
    ) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(tint).frame(width: 22)
                Text(name).fontWeight(.medium)
            }.frame(width: 152, alignment: .leading)
            Text(sample.metricText(String(start))).numericCell()
            Text(sample.metricText(String(start + 1))).numericCell()
            ForEach([start + 2, start + 3], id: \.self) { key in
                Text(sample.values[String(key)].map { $0.formatted(.byteCount(style: .decimal)) } ?? "—").numericCell()
            }
        }.font(.system(size: 15)).monospacedDigit().frame(minHeight: 23).lineLimit(1).minimumScaleFactor(0.75)
    }
}

/// Align numeric table headings with their columns even in the smallest window.
@MainActor private func tableHeader(_ label: String, _ titles: String...) -> some View {
    HStack(spacing: 8) {
        Text(label).frame(width: 152, alignment: .leading)
        ForEach(titles, id: \.self) { Text($0).numericCell() }
    }.foregroundStyle(TelemetryPalette.soft).font(.system(size: 14, weight: .medium)).frame(height: 24)
}

extension View {
    /// Share the space left by the row label equally between the four measurements.
    fileprivate func numericCell() -> some View {
        self.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct TelemetryHistory: View {
    let samples: [TelemetrySample]
    var counter: TelemetryCounter?
    @State private var exportFailed = false

    var body: some View {
        VStack(spacing: 14) {
            TelemetryChart(samples: samples, counter: counter)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Recent readings").font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Action("Export CSV", "square.and.arrow.up", .link, 30, run: export)
                        .disabled(samples.isEmpty).help("Export all readings saved for this node.")
                }
                VStack(spacing: 7) {
                    tableHeader("Local time", "Battery", "LoRa RSSI", "LoRa SNR", "Reply time")
                    ForEach(samples.suffix(5).reversed()) { sample in
                        Line()
                        reading(sample)
                    }
                }
            }.telemetryInset()
            Note(
                "History is stored on this Mac. Manager collects readings only while the app is open.", "internaldrive")
        }.alert("Couldn’t save the CSV file", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check that you can write to the selected folder and try again.")
        }
    }

    /// Represent failed requests as rows without copying forward the last good values.
    private func reading(_ sample: TelemetrySample) -> some View {
        let missed = sample.failure != nil
        let date = sample.date.formatted(
            date: Calendar.current.isDateInToday(sample.date) ? .omitted : .numeric, time: .shortened)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: missed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(missed ? Color.amber : .ok).accessibilityLabel(missed ? "Missed" : "Received")
                Text(date).fontWeight(.medium)
            }.frame(width: 152, alignment: .leading)
            Text(TelemetryMeasure.voltage.text(in: sample)).numericCell()
            Text(TelemetryMeasure.rssi.text(in: sample)).numericCell()
            Text(TelemetryMeasure.snr.text(in: sample)).numericCell()
            Text(sample.failure ?? TelemetryMeasure.reply.text(in: sample)).numericCell()
                .foregroundStyle(missed ? Color.amber : .white)
        }.font(.system(size: 15)).monospacedDigit().foregroundStyle(missed ? TelemetryPalette.soft : .white)
            .frame(minHeight: 22).minimumScaleFactor(0.8)
    }

    /// Save a snapshot of this node's local history only after the user chooses a destination.
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "RGNode-telemetry.csv"
        panel.title = "Export all readings for this node"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) { [samples] in
                        try telemetryCSV(samples).write(to: url, atomically: true, encoding: .utf8)
                    }.value
                } catch {
                    exportFailed = true
                }
            }
        }
    }
}
