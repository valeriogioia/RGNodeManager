import SwiftUI

enum NeighbourOrder: String, CaseIterable {
    case last = "Last heard", signal = "Signal", hops = "Hops", samples = "Samples"

    /// Put missing signal values last. Use the observation key for deterministic ties.
    func precedes(_ a: NeighbourEntry, _ b: NeighbourEntry) -> Bool {
        switch self {
        case .last where a.last != b.last: return a.last > b.last
        case .signal:
            let left = a.rssi[0] ?? -.infinity, right = b.rssi[0] ?? -.infinity
            if left != right { return left > right }
        case .hops where a.hops != b.hops: return a.hops < b.hops
        case .samples where a.samples != b.samples: return a.samples > b.samples
        default: break
        }
        return a.id < b.id
    }
}

struct NeighbourFilter: Equatable {
    var search = ""
    var medium = "All media"
    var order: NeighbourOrder = .last

    /// A relay, application or device hash can match, but an LXMF destination is not an identity.
    func apply(_ entries: [NeighbourEntry], names: [String: String]) -> [NeighbourEntry] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { row in
            guard medium == "All media" || row.medium == medium else { return false }
            return term.isEmpty || [row.identity, row.device, row.relay].compactMap { $0 }.contains {
                $0.localizedCaseInsensitiveContains(term) || names[$0]?.localizedCaseInsensitiveContains(term) == true
            }
        }.sorted(by: order.precedes)
    }
}

/// Keep old and arriving pages in separate views, never filling a gap with another snapshot.
struct NeighbourPanel: View {
    @EnvironmentObject private var m: Manager
    @Environment(\.scenePhase) private var scenePhase
    @State private var topology = false
    @State private var filter = NeighbourFilter()
    @State private var selection: NeighbourEntry?
    @State private var previous = false

    /// The graph and list share the same data and inspector.
    init(topology: Bool = false) { _topology = State(initialValue: topology) }

    var body: some View {
        let log = m.neighbourLog
        let owned = log.address == m.node.id && log.updater == m.profile.identity
        let earlier = previous && log.partial != nil && log.snapshot != nil
        let snapshot = earlier ? log.snapshot : log.partial ?? log.snapshot
        VStack(alignment: .leading, spacing: 13) {
            if let restriction = m.neighbourBlock {
                Note(restriction, "exclamationmark.triangle", .amber)
            }
            if !owned || log.loading {
                Note("Opening saved observations…", "clock")
            } else {
                if !log.issue.isEmpty { Note(log.issue, "exclamationmark.triangle", .amber) }
                if log.partial != nil && log.snapshot != nil {
                    Picker("Snapshot", selection: $previous) {
                        Text("Partial refresh").tag(false)
                        Text("Previous snapshot").tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 360)
                }
                if let snapshot {
                    let saved = earlier || (log.partial == nil && (m.neighbourRequest != nil || !log.issue.isEmpty))
                    summary(snapshot, saved: saved)
                    if snapshot.count > 0 {
                        observations(snapshot)
                            .task(id: scenePhase == .active ? snapshot : nil) {
                                guard scenePhase == .active else { return }
                                while !Task.isCancelled {
                                    m.resolveNeighbourNames(snapshot)
                                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                                }
                            }
                    } else if snapshot.complete {
                        Note("No radio announces heard yet. The tables start empty after every restart and can take hours to fill.", "antenna.radiowaves.left.and.right")
                    } else {
                        Note("No entries on the pages received so far.", "clock")
                    }
                } else if m.neighbourRequest == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Radio neighbours", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 20, weight: .semibold))
                        Text("Refresh to see whose announces reached this node over LoRa or Bluetooth, directly or through a relay.")
                        Note("The node needs RGNode 2.0.11 or later, radio neighbours enabled and this Mac listed as a requester. Tables reset on restart and may take hours to fill.")
                    }.telemetryInset()
                }
            }
        }
        .onChange(of: log.partial == nil) { _, _ in previous = false }
        .onChange(of: snapshot) { _, _ in selection = nil }
        .onChange(of: filter) { _, _ in selection = nil }
    }

    /// Show occupied places separately from received identities and the number of known relays.
    private func summary(_ snapshot: NeighbourSnapshot, saved: Bool) -> some View {
        let relays = Set(snapshot.relayed?.entries.compactMap(\.relay) ?? [])
        let stale = Date.now.timeIntervalSince(snapshot.updated) > 86400
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                metric("Direct neighbours", "antenna.radiowaves.left.and.right", snapshot.direct)
                divider
                metric("Relayed nodes", "point.3.connected.trianglepath.dotted", snapshot.relayed)
                divider
                TelemetryMeasurement(title: "Unique relays", icon: "arrow.triangle.branch",
                            value: snapshot.relayed == nil ? "—" : "\(relays.count)",
                            note: snapshot.relayed?.complete == true ? "All received" : "Received so far",
                            tint: TelemetryPalette.violet)
            }
            Line()
            HStack {
                Text("Last updated \(snapshot.updated.formatted(date: .abbreviated, time: .shortened))")
                Spacer(minLength: 4)
                Text("Data collected since \(snapshot.collectedSince.formatted(date: .abbreviated, time: .shortened))")
            }.font(.system(size: 13)).foregroundStyle(Color.pale)
            if saved || stale || !snapshot.complete {
                let state = saved ? "Previous snapshot" : (snapshot.complete ? "Saved snapshot" : "Partial snapshot")
                let age = stale ? " · Over 24 hours old" : ""
                let missing = snapshot.complete || m.neighbourRequest != nil ? "" : " · \(snapshot.count) entries received. Full refresh requests every page."
                Text("\(state)\(age)\(missing)").font(.system(size: 13)).foregroundStyle(Color.amber)
            }
        }.telemetryInset(15)
    }

    private var divider: some View { Rectangle().fill(TelemetryPalette.grid).frame(width: 1, height: 62) }

    /// Multiple media and relays can occupy separate slots for the same identity.
    private func metric(_ name: String, _ symbol: String, _ page: NeighbourPage?) -> some View {
        let count = Set(page?.entries.map(\.identity) ?? []).count
        return TelemetryMeasurement(title: name, icon: symbol, value: page == nil ? "—" : "\(count)",
                           note: page.map { "\($0.total) / \($0.capacity) slots · \($0.entries.count) read" } ?? "Waiting for page",
                           tint: name == "Relayed nodes" ? TelemetryPalette.sea : .ice)
    }

    /// Apply filters before graph layout or relay grouping, keeping totals scoped to the entire snapshot.
    @ViewBuilder private func observations(_ snapshot: NeighbourSnapshot) -> some View {
        let labels = m.neighbourLog.announcedNames.merging(NeighbourNames.local(m.profile.nodes)) { _, saved in saved }
        let direct = filter.apply(snapshot.direct?.entries ?? [], names: labels)
        let relayed = filter.apply(snapshot.relayed?.entries ?? [], names: labels)
        HStack(spacing: 9) {
            Picker("View", selection: $topology) {
                Text("List").tag(false)
                Text("Topology").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 152)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.pale)
                TextField("Name or hash", text: $filter.search).textFieldStyle(.plain)
                    .accessibilityLabel("Find a neighbour by name or identity hash")
                if !filter.search.isEmpty {
                    Button { filter.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(.horizontal, 9).frame(minWidth: 105, minHeight: 32)
                .background(Color.navy, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.border))
            Menu {
                Picker("Medium", selection: $filter.medium) {
                    ForEach(["All media", "LoRa", "Bluetooth"], id: \.self) { Text($0) }
                }
            } label: { TelemetryChoice(text: filter.medium) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("Filter by medium")
            if !topology {
                Menu {
                    Picker("Sort by", selection: $filter.order) {
                        ForEach(NeighbourOrder.allCases, id: \.self) { Text($0.rawValue) }
                    }
                } label: { TelemetryChoice(text: filter.order.rawValue, icon: "arrow.up.arrow.down") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("Sort observations")
            }
        }
        if direct.isEmpty && relayed.isEmpty {
            Note("No observations match the current filters.", "magnifyingglass")
        } else if topology {
            NeighbourTopology(centerName: m.node.name, direct: direct, relayed: relayed, names: labels,
                              selection: $selection)
            if let selection { NeighbourInspector(entry: selection, names: labels) }
        } else {
            if snapshot.direct != nil {
                NeighbourTable(relayed: false, entries: direct, names: labels, selection: $selection)
            }
            if snapshot.relayed != nil {
                NeighbourTable(relayed: true, entries: relayed, names: labels, selection: $selection)
            }
        }
        Note("While this view is active, Manager checks LXMF announces and requests missing names over Reticulum. Names can be shared. Verify the hash.", "person.text.rectangle")
        Note("These are announces heard by this node. They do not prove a return path. Restarting clears the tables.", "info.circle")
    }
}
