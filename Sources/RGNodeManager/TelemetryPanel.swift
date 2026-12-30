import SwiftUI

enum TelemetryTab: String, CaseIterable {
    case overview = "Overview"
    case traffic = "Radio & traffic"
    case network = "Network"
    case neighbours = "Neighbours"
    case history = "History"
    case setup = "Setup"
}

/// Keep the last reading visible while a separate signed LXMF exchange is in progress.
struct TelemetryPanel: View {
    @EnvironmentObject var m: Manager
    @Environment(\.managerSize) var size
    @State private var tab = TelemetryTab.overview
    @State private var historyCounter: TelemetryCounter?
    @State private var full = false
    @State private var neighbours = NeighbourPresentation()
    @State private var inspection: NeighbourInspection?

    private var routeOnly: Bool { tab == .neighbours && !neighbours.showsRadio }

    /// A deep link into telemetry still opens on the selected node.
    init(initialTab: TelemetryTab = .overview) {
        _tab = State(initialValue: initialTab)
    }

    private var samples: [TelemetrySample] { m.telemetryLog.address == m.node.id ? m.telemetryLog.samples : [] }
    private var last: TelemetrySample? { samples.last { $0.failure == nil } }
    private var authorized: Bool { m.node.allowsTelemetry(from: m.profile.identity) }
    private var needsSetup: Bool { m.telemetrySetupKnown && !authorized }
    private var airtimeLimit: Double? {
        guard m.received.contains("air60"), let raw = m.node.settings["air60"],
              let value = Double(raw), (0...25).contains(value) else { return nil }
        return value
    }

    var body: some View {
        GeometryReader { workspace in
            let layout = NeighbourSidebarLayout(workspace: workspace.size.width)
            let show = tab == .neighbours && neighbours.topology && neighbours.showsRadio && inspection != nil
            let covered = show && layout.overlay ? layout.width : 0
            panel(coveredWidth: covered)
                .padding(.horizontal, 28).padding(.top, size.short ? 14 : 22).padding(.bottom, 18)
                .padding(.trailing, show && !layout.overlay ? layout.width : 0)
                .frame(width: workspace.size.width, height: workspace.size.height, alignment: .topLeading)
                .overlay(alignment: .trailing) {
                    if show, let inspection {
                        NeighbourSidebar(
                            inspection: inspection, names: m.neighbourLabels, receiver: m.node.name,
                            spreadingFactor: m.received.contains("sf") ? m.node.settings["sf"] : nil,
                            choose: { self.inspection?.entry = $0 }, close: { self.inspection = nil }
                        )
                        .frame(width: layout.width)
                        .shadow(color: .black.opacity(layout.overlay ? 0.3 : 0), radius: 8, x: -4)
                    }
                }
        }
        .onChange(of: tab) { _, _ in inspection = nil }
        .task(id: m.node.id) {
            await m.loadTelemetryHistory()
            if needsSetup && last == nil && tab == .overview { tab = .setup }
        }
        .task(id: m.node.id) { await m.loadNeighbours() }
    }

    /// Keep the main scroller independent of the inspector and preserve the current telemetry tab.
    private func panel(coveredWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: size.short ? 10 : 15) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Heading("Telemetry")
                    Spacer()
                    actions
                }
                status
            }
            if tab == .neighbours {
                tabs
            } else {
                navigation
            }
            if m.neighbourRequest != nil { NeighbourProgress() }
            if m.telemetryRequest != nil { TelemetryWaiting() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if tab != .neighbours && m.telemetryRequest == nil && m.telemetryLog.address == m.node.id && !m.telemetryLog.issue.isEmpty {
                        Note(m.telemetryLog.issue, "exclamationmark.triangle", .amber)
                    } else if tab != .neighbours && m.telemetryRequest == nil, let failure = samples.last?.failure {
                        Note("Last request: \(failure). Check the connection and the requester address in Setup.",
                             "exclamationmark.triangle", .amber)
                    }
                    content(coveredWidth: coveredWidth)
                }.padding(1).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
            }.id(tab)
        }
    }

    private var navigation: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                tabs.fixedSize()
                Spacer(minLength: 16)
                autoRead.fixedSize()
            }
            HStack {
                tabs.fixedSize()
                Spacer(minLength: 8)
                intervalMenu.fixedSize()
            }
            VStack(alignment: .leading) {
                tabs
                autoRead
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(TelemetryTab.allCases, id: \.self) { item in
                Button {
                    historyCounter = nil
                    tab = item
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 14, weight: tab == item ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.9)
                        .foregroundStyle(tab == item ? Color.white : .pale)
                        .padding(.horizontal, size.width < 1080 ? 7 : (size.roomy ? 14 : 10)).frame(height: 32)
                        .background(tab == item ? Color.fine : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }.padding(3).background(Color(rgb: 0x0F1125), in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private var actions: some View {
        if m.reading {
            Action("Stop settings read", "stop", .outline, 36) { m.stopRead() }
        } else if let request = m.telemetryRequest {
            Action(request.stopping ? "Stopping…" : "Stop request", "stop.circle", .outline, 36) {
                m.stopTelemetry()
            }.disabled(request.stopping)
        } else if m.neighbourRequest != nil {
            EmptyView()
        } else if tab == .neighbours && !routeOnly {
            if m.neighbourBlock != nil {
                Action("Open setup", "gearshape", .outline, 36) { tab = .setup }
            } else {
                Picker("Refresh mode", selection: $full) {
                    Text("Quick").tag(false)
                    Text("Full").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
                    .accessibilityLabel("Neighbour refresh mode")
                Action("Refresh neighbours", "arrow.clockwise", .outline, 36) {
                    m.refreshNeighbours(full: full)
                }.disabled(!m.canRefreshNeighbours)
            }
        } else if needsSetup && tab != .setup && (last != nil || tab == .history || routeOnly) {
            Action("Set up telemetry", "gearshape", .outline, 36) { tab = .setup }
        } else if !needsSetup {
            ReadTelemetryAction(route: routeOnly)
        }
    }

    private var status: some View {
        HStack(spacing: 9) {
            if m.reading {
                ProgressView().controlSize(.small)
                Text(m.statusText.isEmpty ? "Reading settings…" : m.statusText).foregroundStyle(Color.pale)
            } else if tab == .neighbours && m.neighbourRequest == nil && needsSetup {
                Label("Enable telemetry and allow this Mac in Setup.", systemImage: "lock").foregroundStyle(Color.amber)
            } else if routeOnly && m.neighbourRequest == nil {
                Label("Refresh the route with one telemetry request. Radio observations stay unchanged.",
                      systemImage: "arrow.left.arrow.right").foregroundStyle(Color.pale)
            } else if tab == .neighbours {
                if m.neighbourRequest != nil || m.telemetryRequest != nil {
                    Label("The node needs a minute between requests for telemetry or neighbours.",
                          systemImage: "clock").foregroundStyle(Color.pale)
                } else if m.neighbourBlock != nil {
                    Label("Radio observations are unavailable. You can still refresh the route.",
                          systemImage: "info.circle").foregroundStyle(Color.pale)
                } else {
                    Label(full ? "Full checks all neighbours. This can take 10 minutes or more."
                               : "Quick checks the most recent neighbours. The two requests are a minute apart.",
                          systemImage: "clock").foregroundStyle(Color.pale)
                }
            } else if let reading = last {
                Label {
                    Text("Last reply \(reading.date.formatted(date: .abbreviated, time: .standard))")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.ok)
                }
                Text("·  Reply in \(TelemetryMeasure.reply.text(in: reading))").foregroundStyle(Color.pale)
            } else if m.telemetryLog.loading {
                Text("Opening local history…").foregroundStyle(Color.pale)
            } else if needsSetup {
                Label("Setup required", systemImage: "exclamationmark.circle").foregroundStyle(Color.amber)
            } else {
                Label("No readings yet", systemImage: "clock").foregroundStyle(Color.pale)
            }
        }.font(.system(size: 14, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }

    private var autoRead: some View {
        HStack(spacing: 10) {
            Text("Auto-read").foregroundStyle(Color.pale)
            intervalMenu
        }
    }

    private var intervalMenu: some View {
        Menu {
            Button("Off") { m.setTelemetryInterval(nil) }
            ForEach(TelemetrySchedule.intervals, id: \.self) { seconds in
                Button(intervalTitle(seconds)) { m.setTelemetryInterval(seconds) }
                    .disabled(!authorized)
            }
        } label: {
            TelemetryChoice(text: m.node.telemetryInterval.map(intervalTitle) ?? "Off", icon: "timer")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .disabled(m.reading || m.telemetryRequest != nil || m.neighbourRequest != nil || (!authorized && m.node.telemetryInterval == nil))
        .accessibilityLabel("Auto-read interval")
        .help(authorized ? "Collect readings while Manager is open and idle." : "Allow this Mac in Setup to collect readings.")
    }

    /// Show intervals in everyday units without changing the saved value in seconds.
    private func intervalTitle(_ seconds: Int) -> String {
        if seconds == 3600 { return "Every hour" }
        return seconds >= 3600 ? "Every \(seconds / 3600) hours" : "Every \(seconds / 60) min"
    }

    /// Open the cumulative history of the selected counter for this node.
    private func showCounter(_ counter: TelemetryCounter) {
        historyCounter = counter
        tab = .history
    }

    /// Carry the width hidden by a compact inspector down to the radio canvas.
    @ViewBuilder private func content(coveredWidth: CGFloat) -> some View {
        if needsSetup && tab != .setup && tab != .neighbours && last != nil {
            Note("Access is disabled for this Mac. Showing saved readings.", "lock", .amber)
        }
        if tab == .neighbours {
            NeighbourPanel(presentation: $neighbours, inspection: $inspection, coveredWidth: coveredWidth)
        } else if tab == .setup {
            TelemetrySetup().disabled(m.neighbourRequest != nil)
        } else if tab == .history {
            TelemetryHistory(samples: samples, counter: historyCounter)
        } else if last == nil {
            if needsSetup {
                Note("Enable telemetry and allow this Mac to request readings from the node.", "lock")
                Action("Open setup", "gearshape", .outline, 36) { tab = .setup }
            } else if !m.telemetryLog.loading && m.telemetryRequest == nil {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Get the first reading",
                          systemImage: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 20, weight: .semibold))
                    Text(authorized ? "Select Read via LXMF to check the battery, radio and network connections." : "Use Read via LXMF to request battery, radio and network data. This node must allow your LXMF address as a requester.")
                        .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                    if !authorized { Action("Open setup", "gearshape", .link, 30) { tab = .setup } }
                }.telemetryInset()
            }
        } else if tab == .overview {
            TelemetryOverview(
                samples: samples, airtimeLimit: airtimeLimit, showHistory: { tab = .history }, showCounter: showCounter)
        } else if tab == .network {
            TelemetryNetwork(samples: samples, showHistory: showCounter)
        } else {
            TelemetryTraffic(samples: samples, airtimeLimit: airtimeLimit, showHistory: showCounter)
        }
    }
}

/// Share the telemetry cooldown, authorization checks and progress across both refresh entry points.
struct ReadTelemetryAction: View {
    let route: Bool
    var compact = false
    @EnvironmentObject private var m: Manager

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let seconds = TelemetrySchedule.cooldown(for: m.node, now: tick.date)
            let title = route ? "Refresh route" : "Read via LXMF"
            let countdown = route ? "Refresh route (\(seconds) s)" : "Read in \(seconds) s"
            Action(seconds > 0 ? countdown : title,
                   route ? "arrow.clockwise" : "arrow.triangle.2.circlepath", .outline, compact ? 30 : 36) {
                m.readTelemetry()
            }
            .disabled(!m.canPollTelemetry || seconds > 0)
            .help(seconds > 0 ? "Allow a minute between requests." : "Request a signed reading from this node.")
            .accessibilityLabel(seconds > 0 ? "\(title) available in \(seconds) seconds" : title)
        }
    }
}

/// Show real engine progress through path discovery and the bounded reply window.
struct TelemetryWaiting: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        if let request = m.telemetryRequest {
            let name = m.profile.nodes.first { $0.id == request.node }?.name ?? request.node.abbreviated
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(name) · \(request.stopping ? "Stopping request…" : request.message)")
                        .lineLimit(2).truncationMode(.middle)
                    if let sent = request.sent, !request.stopping {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let remaining = Int(max(0, 120 - tick.date.timeIntervalSince(sent)).rounded(.up))
                            Text("Request times out in \(remaining) s").monospacedDigit()
                        }
                    }
                }
                Spacer()
                if m.section != .telemetry {
                    Action("Stop", "stop.circle", .link, 30) { m.stopTelemetry() }.disabled(request.stopping)
                }
            }.font(.system(size: 14)).foregroundStyle(Color.amber)
                .padding(11).background(Color.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

/// Keep board settings and every requester visible alongside guided authorization.
private struct TelemetrySetup: View {
    @EnvironmentObject private var m: Manager
    @Environment(\.managerSize) private var size

    private var listed: Bool {
        validHash(m.profile.identity)
            && TelemetrySchedule.requesters.contains { m.value($0).lowercased() == m.profile.identity.lowercased() }
    }

    private var intervalDescription: String {
        guard m.received.contains("interval"), !m.unsupported.contains("interval"),
              let hours = Int(m.value("interval")), (0...24).contains(hours) else {
            return "The announce interval controls how often the node shares its LXMF address."
        }
        let interval = hours == 0 ? "2 hours by default" : hours == 1 ? "hour" : "\(hours) hours"
        return "The node announces its LXMF address every \(interval)."
    }

    var body: some View {
        let inset: CGFloat = size.short ? 12 : 16
        VStack(alignment: .leading, spacing: size.short ? 10 : 14) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Telemetry settings", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: 16) {
                    ForEach(fields.filter { $0.id == "telemetry" || $0.id == "interval" }) { field in
                        EditorField(field: field)
                    }
                }
                Note(intervalDescription, "timer")
                Line()
                NeighbourSetting()
            }.telemetryInset(inset)

            VStack(alignment: .leading, spacing: 10) {
                Label("Telemetry access", systemImage: "person.2")
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                accessStatus
                let column = GridItem(.flexible(), spacing: 16, alignment: .topLeading)
                LazyVGrid(columns: Array(repeating: column, count: size.width >= 1100 ? 2 : 1), spacing: 12) {
                    ForEach(fields.filter(\.address)) { field in EditorField(field: field) }
                }
                Note("Only these LXMF addresses can request telemetry.")
            }.telemetryInset(inset)
        }
        .disabled(m.telemetryRequest != nil || m.neighbourRequest != nil)
    }

    @ViewBuilder private var accessStatus: some View {
        if !m.telemetrySetupKnown {
            Note("Read the node settings to check all four requester slots. If the board is already configured, you can request a reading directly.")
            if !m.reading {
                Action("Read node settings", "arrow.clockwise", .outline, 36) { m.read(resume: true) }
                    .disabled(m.connecting)
            }
        } else if listed && m.value("telemetry") == "Enabled" {
            if m.node.allowsTelemetry(from: m.profile.identity) {
                Note("This Mac can request telemetry from \(m.node.name).", "checkmark.circle", .ok)
            } else {
                Note("Review changes to allow this Mac to request telemetry.", "clock", .amber)
            }
        } else {
            if m.node.allowsTelemetry(from: m.profile.identity) && !listed {
                Note("These changes will remove this Mac’s telemetry access.", "exclamationmark.triangle", .amber)
            }
            AddressRow(address: m.profile.identity)
            if listed || TelemetrySchedule.requesters.contains(where: { m.value($0).isEmpty }) {
                Note(listed ? "Manager will enable telemetry for this Mac."
                    : "Manager will enable telemetry and use a free slot for this Mac.")
                Action("Allow this Mac", "plus.circle", .outline, 38) { m.stageTelemetrySetup() }
                    .disabled(m.reading || m.connecting)
            } else {
                Note("All four requester slots are in use. Review the addresses below before replacing one.", "exclamationmark.triangle", .amber)
            }
        }
    }
}
