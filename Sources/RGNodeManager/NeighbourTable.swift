import SwiftUI

extension NeighbourEntry {
    var descriptionLine: String {
        "\(medium) · \(hops) \(hops == 1 ? "hop" : "hops") · \(samples) \(samples == 1 ? "sample" : "samples")"
    }

    /// Preserve quarter-decibel precision and distinguish missing measurements from zero.
    func signal(_ index: Int, ratio: Bool) -> String {
        let series = ratio ? snr : rssi
        guard series.indices.contains(index), let value = series[index] else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

/// A compact observation list. The inspector holds full addresses, times and signal history.
struct NeighbourTable: View {
    let relayed: Bool
    let entries: [NeighbourEntry]
    let names: [String: String]
    let spreadingFactor: String?
    @Binding var selection: NeighbourEntry?

    private var relays: [String] {
        var seen = Set<String>()
        return entries.compactMap(\.relay).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(relayed ? "Heard through a relay" : "Heard directly")
                    .font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(entries.count)").foregroundStyle(Color.pale)
            }
            if relayed {
                Note("RSSI and SNR describe only the last radio link from the relay to this node.", "info.circle")
            }
            if entries.isEmpty {
                Note("No entries to display.", "tray")
            } else if relayed {
                ForEach(relays, id: \.self) { relay in
                    HStack {
                        Text("Relay").fontWeight(.semibold)
                        AddressRow(address: relay, compact: true)
                        if let name = names[relay] { Text(name).lineLimit(1) }
                    }.padding(.top, 4)
                    rows(entries.filter { $0.relay == relay })
                }
            } else {
                rows(entries)
            }
        }.telemetryInset(14)
    }

    /// Keep observations of one application on different media or via different relays distinct.
    @ViewBuilder private func rows(_ entries: [NeighbourEntry]) -> some View {
        HStack(spacing: 6) {
            Text("Identity").frame(maxWidth: .infinity, alignment: .leading)
            Text("Medium").frame(width: 68, alignment: .leading)
            if relayed { Text("Hops").frame(width: 36) }
            Text("RSSI (dBm)").frame(width: 76, alignment: .trailing)
            Text("SNR (dB)").frame(width: 62, alignment: .trailing)
            Text("Samples").frame(width: 59, alignment: .trailing)
            Text("Last heard").frame(width: 90, alignment: .trailing)
        }.font(.system(size: 13, weight: .medium)).foregroundStyle(Color.pale)
        ForEach(entries) { entry in
            let expanded = selection?.id == entry.id
            let last = Date(timeIntervalSince1970: entry.last)
            Line()
            Button {
                selection = expanded ? nil : entry
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.pale).frame(width: 12)
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = names[entry.identity] { Text(name).fontWeight(.medium) }
                        Text(entry.identity.abbreviated).font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Color.ice).minimumScaleFactor(0.73)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(entry.medium).frame(width: 68, alignment: .leading)
                        .foregroundStyle(entry.medium == "LoRa" ? TelemetryPalette.sea : TelemetryPalette.violet)
                    if relayed { Text("\(entry.hops)").frame(width: 36) }
                    Text(entry.signal(0, ratio: false)).frame(width: 76, alignment: .trailing)
                    Text(entry.signal(0, ratio: true)).frame(width: 62, alignment: .trailing)
                    Text("\(entry.samples)").frame(width: 59, alignment: .trailing)
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text(last.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                    }.frame(width: 90, alignment: .trailing)
                }
                .font(.system(size: 14)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show full identity and signal history")
            .accessibilityLabel("\(names[entry.identity] ?? "Node") \(entry.identity), \(entry.medium), \(entry.hops) hops")
            .accessibilityValue("RSSI \(entry.signal(0, ratio: false)) dBm, SNR \(entry.signal(0, ratio: true)) dB, \(entry.samples) samples, last heard \(last.formatted())")
            .accessibilityHint(expanded ? "Hide details" : "Show details")
            if expanded { NeighbourInspector(entry: entry, names: names, spreadingFactor: spreadingFactor) }
        }
    }
}

struct NeighbourInspector: View {
    let entry: NeighbourEntry
    let names: [String: String]
    let spreadingFactor: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            identifier("Identity", entry.identity)
            if let device = entry.device { identifier("Device", device) }
            if let relay = entry.relay {
                identifier("Relay", relay)
                Note("Last-leg signal from the relay to the receiving node. Earlier links are unknown.")
            }
            Text(entry.descriptionLine)
                .fontWeight(.medium)
            NeighbourSignalDetails(entry: entry, spreadingFactor: spreadingFactor)
        }.font(.system(size: 14)).telemetryInset(12)
    }

    /// Keep each copy button next to the exact identity it represents.
    private func identifier(_ title: String, _ hash: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text([title, names[hash]].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Color.pale)
            AddressRow(address: hash)
        }
    }
}

/// Share signal ratings, sample caveats and timestamps across List and the narrow inspector.
struct NeighbourSignalDetails: View {
    let entry: NeighbourEntry
    let spreadingFactor: String?
    var sidebar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Line()
            Text("Last reception").font(.headline)
            let stack = sidebar ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            stack {
                SignalIndicator(title: "Signal strength (RSSI)", value: entry.signal(0, ratio: false), unit: "dBm",
                                rating: SignalRating.strength(entry.rssi.first.flatMap { $0 }), inline: sidebar)
                if entry.medium == "LoRa" {
                    SignalIndicator(title: "Signal quality (SNR)", value: entry.signal(0, ratio: true), unit: "dB",
                                    rating: SignalRating.snr(entry.snr.first.flatMap { $0 }, factor: spreadingFactor), inline: sidebar)
                }
            }
            if entry.medium == "LoRa" {
                Text(SignalRating.factorDescription(spreadingFactor)).foregroundStyle(Color.pale)
            }
            if entry.samples == 1 {
                Note("Only one sample so far. More readings are needed to judge stability.", "info.circle")
            }
            Line()
            if sidebar {
                Text("Signal history").font(.headline)
                verticalHistory
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Signal").gridColumnAlignment(.leading)
                        ForEach(["Last", "Smoothed", "Lowest", "Highest"], id: \.self) { Text($0) }
                    }.foregroundStyle(Color.pale)
                    GridRow {
                        Text("RSSI (dBm)")
                        ForEach(0..<4) { Text(entry.signal($0, ratio: false)) }
                    }
                    GridRow {
                        Text("SNR (dB)")
                        ForEach(0..<4) { Text(entry.signal($0, ratio: true)) }
                    }
                }.monospacedDigit()
            }
            if entry.medium == "Bluetooth" { Text("Bluetooth does not report SNR.").foregroundStyle(Color.pale) }
            time("First heard", entry.first)
            time("Last heard", entry.last)
        }
    }

    private var verticalHistory: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Color.clear.frame(height: 1).gridColumnAlignment(.leading)
                Text("RSSI (dBm)")
                if entry.medium == "LoRa" { Text("SNR (dB)") }
            }.foregroundStyle(Color.pale)
            ForEach(Array(["Last", "Smoothed", "Lowest", "Highest"].enumerated()), id: \.offset) { index, title in
                GridRow {
                    Text(title).foregroundStyle(Color.pale)
                    Text(entry.signal(index, ratio: false))
                    if entry.medium == "LoRa" { Text(entry.signal(index, ratio: true)) }
                }
            }
        }.monospacedDigit()
    }

    /// Firmware ages are relative to the request clock. Include the local time zone for comparison.
    private func time(_ title: String, _ stamp: Double) -> some View {
        let date = Date(timeIntervalSince1970: stamp)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).foregroundStyle(Color.pale)
                Text(date, style: .relative)
            }
            Text(date.formatted(date: .abbreviated, time: .complete))
        }
    }
}
