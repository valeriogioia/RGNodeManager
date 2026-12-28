import SwiftUI

extension TelemetrySample {
    /// A link reply can name just the outgoing interface. Older nodes can omit this whole group.
    var hasReplyRoute: Bool {
        failure == nil && (50...55).contains { values[String($0)] != nil }
    }

    var replyInterface: (name: String, icon: String)? {
        switch values["52"] {
        case 1: ("LoRa", "antenna.radiowaves.left.and.right")
        case 2: ("WAN", "globe")
        case 3: ("LAN", "network")
        case 4: ("Bluetooth", "wave.3.right")
        default: nil
        }
    }

    /// The four-byte hash prefix can start with zeros. An explicit zero marks a direct neighbour.
    var replyNextHopText: String {
        guard let raw = values["51"], let prefix = UInt32(exactly: raw) else { return "—" }
        return prefix == 0 ? "Direct" : String(format: "%08x", prefix)
    }

    var hasFirmwareTransfer: Bool {
        failure == nil && values["44"] == 3 && (56...58).contains { values[String($0)] != nil }
    }

    /// Only complete blocks count. Keep the final fraction below 100% until every block is stored.
    var storedBlockProgress: (fraction: Double, percent: String)? {
        guard let stored = values["56"], let total = values["57"],
              (1...512).contains(total), (0...total).contains(stored) else { return nil }
        return (Double(stored) / Double(total), "\(stored * 100 / total)%")
    }

    var storedBlockText: String {
        let noun = values["57"] == 1 ? "block" : "blocks"
        return "\(metricText("56")) of \(metricText("57")) \(noun) stored"
    }

    /// The reply gives the number of pieces received for this block, without its final piece count.
    var currentBlockText: String {
        guard let pieces = values["58"] else { return "—" }
        return pieces == 1 ? "1 piece" : "\(pieces) pieces"
    }
}

/// Show only the route and transfer reported in the same successful reply as the rest of Overview.
struct TelemetryRoute: View {
    let sample: TelemetrySample
    var showHistory: ((TelemetryCounter) -> Void)? = nil
    @Environment(\.managerSize) private var size

    @ViewBuilder var body: some View {
        if sample.hasReplyRoute { replyRoute }
        if sample.hasFirmwareTransfer { firmwareTransfer }
    }

    private var replyRoute: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Reply route", icon: "point.3.connected.trianglepath.dotted")
            Line()
            HStack(spacing: size.roomy ? 20 : 10) {
                RouteField("Interface", sample.replyInterface?.name ?? "—", icon: sample.replyInterface?.icon)
                RailLine()
                RouteField("Hops", sample.metricText("50"))
                RailLine()
                RouteField("Next hop", sample.replyNextHopText, monospace: true)
                RailLine()
                RouteField("Announce age", sample.metricText("53", unit: sample.values["53"] == 65535 ? "+ min" : " min"))
            }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            if sample.values["54"] != nil || sample.values["55"] != nil {
                Line()
                VStack(alignment: .leading, spacing: 1) {
                    counter(.unacknowledged)
                    counter(.doubts)
                    Text("Since restart").font(.system(size: 14)).foregroundStyle(TelemetryPalette.soft)
                }
            }
        }.telemetryInset()
    }

    private var firmwareTransfer: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Firmware transfer", icon: "tray.and.arrow.down", receiving: true)
            Line()
            if let progress = sample.storedBlockProgress {
                HStack {
                    Text(progress.percent).font(.system(size: size.roomy ? 42 : 36, weight: .bold))
                    Spacer()
                    Text(sample.storedBlockText).font(.system(size: 16)).foregroundStyle(Color.pale)
                }.monospacedDigit().accessibilityElement(children: .combine)
                TelemetryMeter(fraction: progress.fraction, tint: TelemetryPalette.sea)
            } else if sample.values["56"] != nil || sample.values["57"] != nil {
                StatusField(title: "Blocks stored", value: sample.metricText("56"))
                StatusField(title: "Total blocks", value: sample.metricText("57"))
            }
            StatusField(title: "Current block", value: sample.currentBlockText)
        }.telemetryInset()
    }

    /// Date the snapshot explicitly so a paused or failed poll cannot imply a live transfer.
    private func heading(_ title: String, icon: String, receiving: Bool = false) -> some View {
        let timestamp = sample.date.formatted(date: .abbreviated, time: .standard)
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.ice).accessibilityHidden(true)
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if receiving {
                Circle().fill(Color.ok).frame(width: 10, height: 10).accessibilityHidden(true)
            }
            Text(receiving ? "Receiving at last reply" : "Last reply · \(timestamp)")
                .font(.system(size: 15, weight: receiving ? .semibold : .regular))
                .foregroundStyle(receiving ? Color.ok : Color.pale)
                .help(timestamp)
                .accessibilityLabel(receiving ? "Receiving at last reply, \(timestamp)" : "Last reply, \(timestamp)")
        }.font(.system(size: 19, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// Link a reported counter to its own history without making the whole card interactive.
    @ViewBuilder private func counter(_ history: TelemetryCounter) -> some View {
        if let count = history.value(in: sample) {
            HStack(spacing: 6) {
                StatusField(title: history.title, value: count.formatted())
                if let showHistory {
                    IconTap(symbol: "chart.xyaxis.line", hint: "View history for \(history.title.lowercased())") {
                        showHistory(history)
                    }
                }
            }
        }
    }
}

/// Use the same missing-value and monospaced treatment in Overview and Topology.
struct RouteField: View {
    private let title: String
    private let value: String
    private let icon: String?
    private let monospace: Bool
    @Environment(\.managerSize) private var size

    /// Keep a full eight-digit prefix readable alongside the other route fields at narrow widths.
    init(_ title: String, _ value: String, icon: String? = nil, monospace: Bool = false) {
        self.title = title
        self.value = value
        self.icon = icon
        self.monospace = monospace
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 15)).foregroundStyle(Color.pale)
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon).foregroundStyle(Color.ice).accessibilityHidden(true)
                }
                Text(value).monospaced(monospace).monospacedDigit()
            }.font(.system(size: size.roomy ? 27 : 23, weight: .semibold))
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value == "—" ? "Not reported" : value)
    }
}
