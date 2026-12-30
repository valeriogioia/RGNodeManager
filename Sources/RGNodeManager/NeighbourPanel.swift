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
    @Binding var presentation: NeighbourPresentation
    @Binding var inspection: NeighbourInspection?
    let coveredWidth: CGFloat
    @State private var filter = NeighbourFilter()
    @State private var selection: NeighbourEntry?
    @State private var previous = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("View", selection: $presentation.topology) {
                    Text("List").tag(false)
                    Text("Topology").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 142)
                if presentation.topology {
                    RailLine().frame(height: 19)
                    Picker("Topology mode", selection: $presentation.mode) {
                        ForEach(TopologyMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 430)
                }
                Spacer(minLength: 0)
            }
            if presentation.showsRoute {
                ManagerRouteDiagram(compact: presentation.combined)
            }
            if presentation.showsRadio { radio }
        }
        .onChange(of: m.node.id) { _, _ in clearSelection() }
        .onChange(of: m.neighbourLog.loading) { _, _ in clearSelection() }
        .onChange(of: filter) { _, _ in clearSelection() }
        .onChange(of: previous) { _, _ in clearSelection() }
        .onChange(of: presentation.topology) { _, _ in clearSelection() }
        .onChange(of: presentation.showsRadio) { _, _ in clearSelection() }
        .onChange(of: m.neighbourLog.partial == nil) { _, _ in previous = false }
        .onChange(of: m.neighbourLog.partial ?? m.neighbourLog.snapshot) { _, _ in clearSelection() }
    }

    /// Never leave details from another table, filter or snapshot visible.
    private func clearSelection() {
        selection = nil
        inspection = nil
    }

    private var radio: some View {
        let log = m.neighbourLog
        let owned = log.address == m.node.id && log.updater == m.profile.identity
        let earlier = previous && log.partial != nil && log.snapshot != nil
        let snapshot = earlier ? log.snapshot : log.partial ?? log.snapshot
        return VStack(alignment: .leading, spacing: 10) {
            if presentation.combined {
                HStack {
                    Text("Radio observations").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if owned, !log.loading, let snapshot, snapshot.count > 0 {
                        filters
                    } else {
                        Spacer()
                    }
                    if owned, let snapshot {
                        Label(snapshot.updated.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                            .font(.system(size: 13)).foregroundStyle(Color.pale).fixedSize()
                            .accessibilityLabel("Radio observations updated \(snapshot.updated.formatted())")
                    }
                }
            }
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
                    if presentation.combined {
                        snapshotStatus(snapshot, saved: saved)
                    } else {
                        summary(snapshot, saved: saved)
                    }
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
                } else if m.neighbourRequest == nil && m.neighbourBlock == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Radio neighbours", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 20, weight: .semibold))
                        Text("Refresh to see whose announces reached this node over LoRa or Bluetooth, directly or through a relay.")
                        Note("The node needs RGNode 2.0.11 or later, radio neighbours enabled and this Mac listed as a requester. Tables reset on restart and may take hours to fill.")
                    }.telemetryInset()
                }
            }
        }
    }

    /// Show occupied places separately from received identities and the number of known relays.
    private func summary(_ snapshot: NeighbourSnapshot, saved: Bool) -> some View {
        let relays = Set(snapshot.relayed?.entries.compactMap(\.relay) ?? [])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                metric(presentation.topology ? "Direct identities" : "Direct neighbours", "antenna.radiowaves.left.and.right", snapshot.direct)
                divider
                metric(presentation.topology ? "Relayed identities" : "Relayed nodes", "point.3.connected.trianglepath.dotted", snapshot.relayed)
                divider
                TelemetryMeasurement(title: presentation.topology ? "Last relays" : "Unique relays", icon: "arrow.triangle.branch",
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
            snapshotStatus(snapshot, saved: saved)
        }.telemetryInset(15)
    }

    /// Keep stale and partial radio data marked independently of the telemetry reply.
    @ViewBuilder private func snapshotStatus(_ snapshot: NeighbourSnapshot, saved: Bool) -> some View {
        let stale = Date.now.timeIntervalSince(snapshot.updated) > 86400
        if saved || stale || !snapshot.complete {
            let state = saved ? "Previous snapshot" : (snapshot.complete ? "Saved snapshot" : "Partial snapshot")
            let age = stale ? " · Over 24 hours old" : ""
            let missing = snapshot.complete || m.neighbourRequest != nil ? "" : " · \(snapshot.count) entries received. Full refresh requests every page."
            Text("\(state)\(age)\(missing)").font(.system(size: 13)).foregroundStyle(Color.amber)
        }
    }

    private var divider: some View { Rectangle().fill(TelemetryPalette.grid).frame(width: 1, height: 62) }

    /// Multiple media and relays can occupy separate slots for the same identity.
    private func metric(_ name: String, _ symbol: String, _ page: NeighbourPage?) -> some View {
        let count = Set(page?.entries.map(\.identity) ?? []).count
        return TelemetryMeasurement(title: name, icon: symbol, value: page == nil ? "—" : "\(count)",
                           note: page.map { "\($0.total) / \($0.capacity) slots · \($0.entries.count) read" } ?? "Waiting for page",
                           tint: page?.table == "relayed" ? TelemetryPalette.sea : .ice)
    }

    /// Keep the same search and medium controls when the route appears above the radio graph.
    private var filters: some View {
        HStack(spacing: 9) {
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
            if !presentation.topology {
                Menu {
                    Picker("Sort by", selection: $filter.order) {
                        ForEach(NeighbourOrder.allCases, id: \.self) { Text($0.rawValue) }
                    }
                } label: { TelemetryChoice(text: filter.order.rawValue, icon: "arrow.up.arrow.down") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("Sort observations")
            }
        }
    }

    /// Apply filters before graph layout or relay grouping, keeping totals scoped to the entire snapshot.
    @ViewBuilder private func observations(_ snapshot: NeighbourSnapshot) -> some View {
        let labels = m.neighbourLabels
        let spreadingFactor = m.received.contains("sf") ? m.node.settings["sf"] : nil
        let direct = filter.apply(snapshot.direct?.entries ?? [], names: labels)
        let relayed = filter.apply(snapshot.relayed?.entries ?? [], names: labels)
        if !presentation.combined { filters }
        if direct.isEmpty && relayed.isEmpty {
            Note("No observations match the current filters.", "magnifyingglass")
        } else if presentation.topology {
            let selected = Binding<NeighbourEntry?>(
                get: { inspection?.entry },
                set: { choice in
                    inspection = choice.map { NeighbourInspection($0, direct: direct, relayed: relayed) }
                })
            NeighbourTopology(centerName: m.node.name, direct: direct, relayed: relayed, names: labels,
                              selection: selected, compact: presentation.combined, coveredWidth: coveredWidth)
        } else {
            if snapshot.direct != nil {
                NeighbourTable(relayed: false, entries: direct, names: labels, spreadingFactor: spreadingFactor, selection: $selection)
            }
            if snapshot.relayed != nil {
                NeighbourTable(relayed: true, entries: relayed, names: labels, spreadingFactor: spreadingFactor, selection: $selection)
            }
        }
        Note("While this view is active, Manager checks LXMF announces and requests missing names over Reticulum. Names can be shared. Verify the hash.", "person.text.rectangle")
        if !presentation.topology {
            Note("These are announces heard by this node. They do not prove a return path. Restarting clears the tables.", "info.circle")
        }
    }
}

extension Manager {
    var neighbourLabels: [String: String] {
        neighbourLog.announcedNames.merging(NeighbourNames.local(profile.nodes)) { _, saved in saved }
    }
}
