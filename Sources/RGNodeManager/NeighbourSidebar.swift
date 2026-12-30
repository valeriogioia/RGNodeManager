import SwiftUI

/// The selected observation and other readings for this identity in the same filtered snapshot.
struct NeighbourInspection {
    var entry: NeighbourEntry
    let readings: [NeighbourEntry]
    private let forwardingMedia: Set<String>

    /// Preserve the user's filters and never substitute a host or a relay for an identity.
    init(_ entry: NeighbourEntry, direct: [NeighbourEntry], relayed: [NeighbourEntry]) {
        self.entry = entry
        readings = (direct + relayed).filter { $0.identity == entry.identity }
        forwardingMedia = Set(relayed.filter { $0.relay == entry.identity }.map(\.medium))
    }

    var directRole: NeighbourRole {
        forwardingMedia.contains(entry.medium) ? .both : .direct
    }

    var device: String? {
        entry.device ?? readings.first { $0.relay == nil && $0.medium == entry.medium }?.device
    }
}

/// Reserve a full column only when the telemetry controls still fit to its left.
struct NeighbourSidebarLayout {
    let width: CGFloat
    let overlay: Bool

    /// The workspace excludes the node navigation rail.
    init(workspace: CGFloat) {
        width = min(380, max(320, (workspace * 0.32).rounded()))
        overlay = workspace - width < 680
    }
}

/// Keep the heading and close action visible while long readings scroll independently.
struct NeighbourSidebar: View {
    let inspection: NeighbourInspection
    let names: [String: String]
    let receiver: String
    let spreadingFactor: String?
    let choose: (NeighbourEntry) -> Void
    let close: () -> Void

    private var entry: NeighbourEntry { inspection.entry }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Neighbour details").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                IconTap(symbol: "xmark.circle.fill", hint: "Close neighbour details", color: .pale, perform: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            Line()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    identity
                    if inspection.readings.count > 1 { observations }
                    if let relay = entry.relay {
                        Note("Signal readings cover only the last hop from \(label(relay)) to \(receiver).")
                            .telemetryInset(10)
                        address("Relay", relay)
                    }
                    if let device = inspection.device { address("Device", device) }
                    NeighbourSignalDetails(entry: entry, spreadingFactor: spreadingFactor, sidebar: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .id(entry.id)
        }
        .font(.system(size: 14))
        .background(Color.sidebar)
        .overlay(alignment: .leading) { RailLine() }
        .accessibilityElement(children: .contain)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(Color.ice)
                    .accessibilityHidden(true)
                Text(label(entry.identity)).font(.system(size: 24, weight: .bold))
                    .textSelection(.enabled).accessibilityAddTraits(.isHeader)
            }
            if let relay = entry.relay {
                Text("Via \(label(relay)) · \(entry.hops) hops").foregroundStyle(Color.pale)
            } else {
                (Text(inspection.directRole.rawValue) + Text(" ") + Text(Image(systemName: "info.circle")))
                    .foregroundStyle(Color.pale)
                    .help(inspection.directRole.explanation).accessibilityHint(inspection.directRole.explanation)
            }
            AddressRow(address: entry.identity, compact: true).help(entry.identity)
            Text(entry.descriptionLine).fontWeight(.medium)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var observations: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Observation").foregroundStyle(Color.pale)
            Menu {
                Picker("Observation", selection: Binding(get: { entry }, set: choose)) {
                    ForEach(inspection.readings) { reading in
                        Text(path(reading)).tag(reading)
                    }
                }
            } label: { TelemetryChoice(text: path(entry), expanded: true) }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            .accessibilityLabel("Observation").accessibilityValue(path(entry))
        }
    }

    /// Keep observations identifiable when multiple relays announce the same display name.
    private func path(_ reading: NeighbourEntry) -> String {
        guard let relay = reading.relay else { return "Direct · \(reading.medium)" }
        let name = label(relay)
        let duplicate = inspection.readings.compactMap(\.relay).contains { $0 != relay && label($0) == name }
        let via = duplicate ? "\(name) (\(relay.abbreviated))" : name
        return "Via \(via) · \(reading.hops) hops · \(reading.medium)"
    }

    /// Show a readable fallback until the identity has an announced name.
    private func label(_ hash: String) -> String { names[hash] ?? hash.abbreviated }

    /// Keep a full copy target for the relay and device independent of the selected identity.
    private func address(_ title: String, _ hash: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text([title, names[hash]].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Color.pale)
            AddressRow(address: hash, compact: true).help(hash)
        }
    }
}
