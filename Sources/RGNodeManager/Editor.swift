import SwiftUI

struct NodeSidebar: View {
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Menu {
                SavedNodeMenuItems()
                Divider()
                Button("Remove this node…", role: .destructive) { m.panel = .remove }
            } label: {
                HStack(spacing: 10) {
                    Circle().fill(m.phase == .ready ? Color.ok : (m.reading ? .ice : .amber)).frame(
                        width: 11, height: 11)
                    Text(m.node.name).lineLimit(1).font(.system(size: 20, weight: .bold))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold))
                }.contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).padding(.horizontal, 11)
            .disabled(!m.canNavigate).help(
                m.canNavigate
                    ? "Manage saved nodes" : "Finish reading and review or discard pending changes to switch nodes.")
            AddressRow(address: m.node.id, compact: true)
                .padding(.leading, 32).padding(.bottom, 11)
                .help("Copy the node address to compare it with the Telemetry Address in RGNode Setup.")
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Area.allCases) { area in
                        let keys = blocks.filter { $0.area == area }.flatMap(\.fields).map(\.id)
                        SideRow(
                            title: area.rawValue, icon: area.symbol, active: m.section == area,
                            pending: !Set(keys).isSubset(of: m.received), edited: keys.contains { m.changes[$0] != nil }
                        ) {
                            m.section = area
                        }
                    }
                }
            }
            Line().padding(.horizontal, 8).padding(.top, 8)
            Action("Firmware update…", "arrow.down.circle", .link, 34) { m.checkFirmware() }
                .disabled(!m.canNavigate || m.neighbourRequest != nil).padding(.top, 6).padding(.leading, 9)
                .help("Finish reading and review or discard pending settings before checking for updates.")
            Action("Add node", "plus", .link) { m.beginAdd() }.disabled(!m.canNavigate).padding(.top, 8).padding(
                .leading, 9)
        }
        .padding(.horizontal, 13).padding(.top, 23).padding(.bottom, 13)
        .frame(width: size.railWidth).frame(maxHeight: .infinity).background(Color.sidebar)
    }
}

struct EditorField: View {
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager
    let field: Field

    private var unsupported: Bool { m.unsupported.contains(field.id) }
    private var cached: Bool { m.node.settings[field.id] != nil }
    private var available: Bool { cached && !unsupported && m.received.contains(field.id) }
    private var changed: Bool { m.changes[field.id] != nil }
    private var thisMac: Bool {
        field.address && available && validHash(m.profile.identity)
            && m.value(field.id).lowercased() == m.profile.identity.lowercased()
    }
    private var savedSecret: Bool { field.secret && m.node.settings[field.id] == "set" }
    private var clearing: Bool { savedSecret && m.changes[field.id] == "" }
    private var binding: Binding<String> {
        Binding(get: { m.value(field.id) }, set: { m.edit(field.id, $0) })
    }

    private var caption: String {
        if field.id == "name" { return "Name on board" }
        if field.address { return "Requester \(field.id.dropFirst("requester".count))" }
        return field.label
    }

    private var hint: String {
        if clearing { return "Will be cleared" }
        if savedSecret { return "Leave blank to keep saved value" }
        if field.secret { return "No saved value" }
        if field.address { return "LXMF address" }
        return ""
    }

    var body: some View {
        let error = changed ? field.error(m.value(field.id)) : nil
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Caption(caption)
                if thisMac {
                    Label("This Mac", systemImage: "laptopcomputer")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ice)
                }
                Spacer(minLength: 0)
                if !available && cached && !unsupported {
                    Text("Cached").font(.caption).foregroundStyle(Color.amber)
                }
                if available && savedSecret {
                    Toggle(
                        "Clear saved value",
                        isOn: Binding(
                            get: { clearing },
                            set: { clear in
                                m.changes[field.id] = clear ? "" : nil
                            })
                    )
                    .toggleStyle(.checkbox).font(.system(size: 13))
                    .disabled(changed && !clearing)
                }
            }
            if cached && !unsupported {
                Entry(
                    title: thisMac ? "\(field.label), this Mac" : field.label,
                    text: binding, hint: hint, options: field.choices, secret: field.secret,
                    changed: changed, mono: field.address, invalid: error != nil
                )
                .overlay(alignment: .trailing) {
                    if thisMac {
                        IconTap(symbol: "doc.on.doc", hint: "Copy this Mac’s LXMF address") {
                            m.copy(m.profile.identity)
                        }.padding(.trailing, 5)
                    } else if (field.id == "tx" || field.id == "interval"), let limits = field.limits {
                        Stepper(
                            field.label,
                            value: Binding(
                                get: { Int(binding.wrappedValue) ?? Int(limits.lowerBound) },
                                set: { binding.wrappedValue = String($0) }
                            ), in: Int(limits.lowerBound)...Int(limits.upperBound)
                        ).labelsHidden().padding(.trailing, 10)
                    }
                }
                .disabled(!available || clearing).opacity(available ? 1 : 0.62)
            } else {
                Text(unsupported ? "Unavailable on this node" : (m.reading ? "Waiting for reply…" : "Not received"))
                    .font(.system(size: 14)).foregroundStyle(Color.pale)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).frame(
                        height: size.short ? 34 : (size.roomy ? 45 : 38)
                    )
                    .background(Color.navy, in: RoundedRectangle(cornerRadius: 6))
            }
            if let error { Text(error).font(.caption).foregroundStyle(Color.amber) }
        }.frame(maxWidth: .infinity)
    }
}

struct BlockView: View {
    @Environment(\.managerSize) var size
    let block: Block

    var body: some View {
        VStack(alignment: .leading, spacing: size.short ? 8 : (size.roomy ? 19 : 12)) {
            Band(block.title, block.icon)
            ForEach(block.rows.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(block.rows[i]) { field in EditorField(field: field) }
                }
            }
            if !block.note.isEmpty { Note(block.note).padding(.top, 3) }
        }
    }
}

struct ReadHeader: View {
    @EnvironmentObject var m: Manager
    private var incomplete: Bool { m.phase == .paused || m.phase == .partial }
    private var missing: Int { max(0, fields.count - m.received.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Heading("Node settings")
                Spacer()
                if m.reading {
                    Action("Stop", "stop", .outline, 36) { m.stopRead() }
                } else if incomplete && missing > 0 {
                    if m.node.canCorrectAddress {
                        Action("Check address…", "pencil", .link, 36) { m.editSavedNode() }
                            .disabled(!m.canNavigate)
                    }
                    Action("Retry \(missing) missing", "arrow.clockwise", .outline, 36) { m.read(resume: true) }
                        .disabled(m.connecting)
                } else {
                    Action("Read via LXMF", "arrow.triangle.2.circlepath", .outline, 36) { m.read() }
                        .disabled(!m.changes.isEmpty || m.connecting)
                }
            }
            if m.reading || incomplete {
                HStack {
                    if m.reading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "clock").foregroundStyle(Color.amber)
                    }
                    Text(status).foregroundStyle(incomplete ? Color.amber : .white).fontWeight(.semibold)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text("\(m.received.count) of \(fields.count) checked")
                        .font(.system(size: 14)).monospacedDigit().fixedSize()
                }.frame(minHeight: 23)
                GeometryReader { geo in
                    Capsule().fill(Color.fine).overlay(alignment: .leading) {
                        Capsule().fill(incomplete ? Color.amber : .ice)
                            .frame(width: geo.size.width * CGFloat(m.received.count) / CGFloat(fields.count))
                    }
                }.frame(height: 8).padding(.top, 3).accessibilityHidden(true)
            } else {
                HStack(spacing: 14) {
                    if let lastRead = m.node.lastRead {
                        Label {
                            TimelineView(.periodic(from: .now, by: 30)) { tick in
                                let elapsed = tick.date.timeIntervalSince(lastRead)
                                if elapsed < 60 {
                                    Text("Read just now")
                                } else {
                                    Text("Read \(lastRead.formatted(.relative(presentation: .named)))")
                                }
                            }
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                        .foregroundStyle(m.phase == .ready ? Color.ok : Color.pale)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    } else {
                        Text("No settings read yet").foregroundStyle(Color.pale)
                    }
                    if !m.unsupported.isEmpty {
                        Text("\(m.unsupported.count) unavailable").font(.system(size: 13)).foregroundStyle(Color.amber)
                    }
                    Divider().frame(height: 16)
                    AddressRow(address: m.node.id, compact: true)
                }.frame(height: 32)
            }
        }
    }

    private var status: String {
        if m.reading && !m.statusText.isEmpty { return m.statusText }
        switch m.phase {
        case .partial: return "Partial read"
        case .paused: return "Read paused"
        case .waiting: return "Waiting for node…"
        default: return "Reading via LXMF"
        }
    }
}

struct SettingsView: View {
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager
    @State private var discard = false

    private var visible: [Block] {
        blocks.filter { block in
            if m.section == .name || m.section == .ip { return block.area == .ip || block.area == .name }
            return block.area == m.section
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            NodeSidebar()
            RailLine()
            VStack(alignment: .leading, spacing: 0) {
                if m.section == .telemetry {
                    TelemetryPanel().id(m.node.id)
                } else {
                    if m.telemetryRequest != nil { TelemetryWaiting().padding(.bottom, 10) }
                    if m.neighbourRequest != nil { NeighbourProgress().padding(.bottom, 10) }
                    ReadHeader().padding(.bottom, size.short ? 10 : (size.roomy ? 18 : 14))
                        .disabled(m.telemetryRequest != nil || m.neighbourRequest != nil)
                    ScrollView {
                        VStack(alignment: .leading, spacing: size.short ? 12 : (size.roomy ? 30 : 22)) {
                            ForEach(visible, id: \.title) { block in BlockView(block: block) }
                        }.padding(.bottom, 24)
                    }.id(m.section)
                }
                if m.section != .telemetry || !m.changes.isEmpty {
                    VStack(spacing: 0) {
                        Line()
                        footer
                    }
                    .padding(.horizontal, m.section == .telemetry ? 28 : 0)
                    .padding(.bottom, m.section == .telemetry ? 18 : 0)
                }
            }
            .padding(.horizontal, m.section == .telemetry ? 0 : 28)
            .padding(.top, m.section == .telemetry ? 0 : (size.short ? 14 : 22))
            .padding(.bottom, m.section == .telemetry ? 0 : 18)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let issue = m.problem {
                Text(issue).foregroundStyle(Color.amber)
            } else if m.changes.isEmpty {
                Text("No unsaved changes").foregroundStyle(Color.pale)
            } else {
                Text(
                    "\(m.changes.count) unsaved \(m.changes.count == 1 ? "change" : "changes") · \(m.totalBytes)/268 bytes"
                )
            }
            Spacer(minLength: 5)
            if !m.changes.isEmpty {
                Action("Discard", "arrow.uturn.backward", .muted, 34) { discard = true }
                    .confirmationDialog(
                        "Discard all pending changes?", isPresented: $discard, titleVisibility: .visible
                    ) {
                        Button("Discard changes", role: .destructive) { m.changes.removeAll() }
                        Button("Keep editing", role: .cancel) {}
                    }
            }
            Action("Review changes", "", .primary, 39) { m.panel = .review }
                .disabled(!m.readyToSend || m.connecting).keyboardShortcut("s")
        }.font(.system(size: 14)).padding(.top, 14)
    }
}

struct PanelView: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch m.panel {
            case .identity: identity
            case .firmware: FirmwarePanel()
            case .editNode: EditSavedNode()
            case .review: SettingsReview()
            case .sending: sending
            case .success:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(Color.ok)
                Heading("Settings confirmed")
                Text("\(m.node.name) confirmed the new settings.")
                    .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                Action("Done", "", .primary, 40, wide: true) { m.panel = nil }.keyboardShortcut(.defaultAction)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(Color.amber)
                Heading("Changes unconfirmed")
                Text(m.issue.isEmpty ? "Read the node settings again to check the result." : m.issue)
                    .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                Action("Back to settings", "", .primary, 40, wide: true) { m.panel = nil }.keyboardShortcut(
                    .defaultAction)
            case .remove:
                Heading("Remove node?")
                Text(
                    "This removes \(m.node.name), its settings cache and its telemetry history from this Mac. The board keeps its configuration."
                )
                .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                AddressRow(address: m.node.id)
                HStack {
                    Action("Cancel", "", .muted) { m.panel = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Action("Remove node", "trash", .primary) { m.removeNode() }
                        .disabled(!m.changes.isEmpty || m.reading || m.connecting)
                }
            case .none: EmptyView()
            }
        }
        .font(.system(size: 15)).foregroundStyle(.white).padding(.horizontal, 28)
        .padding(.vertical, m.panel == .review && m.telemetryRemoval != nil ? 16 : 28)
        .frame(width: 520).background(Color.base).tint(Color.coral)
        .interactiveDismissDisabled(m.panel == .sending || m.managingKey || m.firmwareBusy)
    }

    @ViewBuilder private var identity: some View {
        Heading("Identity & release key")
        IdentityDetails()
        if !m.notice.isEmpty {
            Note(m.notice, "checkmark.circle", .ok)
        }
        HStack {
            Spacer()
            Action("Done", "", .primary) { m.panel = nil }
                .keyboardShortcut(.defaultAction).disabled(m.managingKey)
        }
    }

    private var sending: some View {
        VStack(alignment: .leading, spacing: 17) {
            let steps = ["Sending changes", "Waiting for node", "Checking settings", "Confirming settings"]
            Heading(m.cancelling ? "Cancelling changes" : "Applying changes")
            Text(m.node.name).foregroundStyle(Color.pale).lineLimit(1)
            ForEach(steps.indices, id: \.self) { i in
                HStack(spacing: 12) {
                    if i == m.progressStep {
                        ProgressView().controlSize(.small).frame(width: 20)
                    } else {
                        Image(systemName: i < m.progressStep ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(i < m.progressStep ? Color.ok : .pale).frame(width: 20)
                    }
                    Text(steps[i]).foregroundStyle(i <= m.progressStep ? Color.white : .pale)
                }.frame(height: 25)
            }
            if !m.statusText.isEmpty { Note(m.statusText) }
            Action(
                m.cancelling ? "Cancelling…" : "Request cancellation", "arrow.uturn.backward", .outline, 40, wide: true
            ) {
                m.cancelTrial()
            }.disabled(m.cancelling || m.progressStep >= 3)
        }
    }
}

/// Keep consent local to one presentation. Dismissing the review leaves only the draft.
private struct SettingsReview: View {
    @EnvironmentObject private var m: Manager
    @State private var confirmedRemoval: TelemetryRemoval?

    var body: some View {
        let removal = m.telemetryRemoval
        VStack(alignment: .leading, spacing: removal == nil ? 16 : 8) {
            Heading("Review changes")
            HStack {
                Text(m.node.name).foregroundStyle(Color.pale).lineLimit(1)
                Spacer()
                AddressRow(address: m.node.id, compact: true)
            }
            Line()
            ScrollView {
                VStack(spacing: 0) {
                    if let removal, m.modified.count > 1 {
                        warning(removal).padding(.bottom, 8)
                    }
                    ForEach(m.modified) { field in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(reviewLabel(field)).fontWeight(.semibold)
                            HStack(alignment: .top, spacing: 10) {
                                Text(reviewValue(field, proposed: false)).foregroundStyle(Color.pale)
                                Image(systemName: "arrow.right")
                                Text(reviewValue(field, proposed: true)).foregroundStyle(Color.ice).fontWeight(
                                    .semibold)
                            }.fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                        Line()
                    }
                    if let removal, m.modified.count == 1 {
                        warning(removal).padding(.top, 10)
                    }
                }
            }
            .frame(height: removal == nil ? CGFloat(min(m.modified.count, 3)) * 68 : 332)
            Note(
                "The node will restart. Keep Manager open until it confirms the changes. Unconfirmed changes revert automatically.",
                "info.circle", .amber)
            Action("Send via LXMF", "paperplane", .primary, 44, wide: true) {
                m.send(confirmedRemoval: confirmedRemoval)
            }.disabled(!m.canSubmitReview(confirmedRemoval: confirmedRemoval))
            Action("Keep editing", "", .link, 30, wide: true) { m.panel = nil }.keyboardShortcut(.cancelAction)
        }
    }

    /// Explain exactly which address and which readings are affected before sending anything.
    private func warning(_ removal: TelemetryRemoval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Remove telemetry access for this Mac?", systemImage: "exclamationmark.triangle")
                .font(.system(size: 18, weight: .bold)).foregroundStyle(Color.amber)
                .accessibilityAddTraits(.isHeader)
            Text("You removed this LXMF address from \(m.node.name)’s list of authorized telemetry requesters.")
            AddressRow(address: removal.address)
            Text("RGNode Manager uses this address to read telemetry from \(m.node.name) on this Mac.")
            Text("If you apply these changes, this Mac will **lose access** to telemetry and radio neighbour data from this node.")
            Line()
            Toggle("I understand and want to remove this address.", isOn: Binding(
                get: { confirmedRemoval == removal },
                set: { confirmedRemoval = $0 ? removal : nil }
            ))
            .toggleStyle(.checkbox)
            .accessibilityHint("Confirm to enable Send via LXMF. Choose Keep editing to go back without sending.")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.amber))
    }

    /// Disambiguate repeated host and port labels across backbones.
    private func reviewLabel(_ field: Field) -> String {
        if let block = blocks.first(where: { $0.area == .peers && $0.fields.contains { $0.id == field.id } }),
            !field.id.hasPrefix("peer")
        {
            return "\(block.title) · \(field.label)"
        }
        return field.label
    }

    /// Describe a change without including either a saved or proposed secret.
    private func reviewValue(_ field: Field, proposed: Bool) -> String {
        if field.secret {
            if proposed { return m.changes[field.id] == "" ? "Clear saved value" : "Updated" }
            return m.node.settings[field.id] == "set" ? "Saved" : "Empty"
        }
        let value = proposed ? m.value(field.id) : (m.node.settings[field.id] ?? "")
        if field.address && proposed && value.isEmpty { return "Removed" }
        return value.isEmpty ? "Empty" : value
    }
}
