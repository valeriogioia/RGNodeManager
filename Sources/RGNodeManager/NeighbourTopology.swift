import SwiftUI

/// The distance comes from the announce. Only the last relay is named, even on a very long path.
struct NeighbourDiagram {
    struct Origin: Identifiable {
        let entry: NeighbourEntry
        let frame: CGRect
        let unknownFrame: CGRect?
        let target: CGPoint?
        var id: String { entry.id }
        var unknownCount: Int { max(0, entry.hops - 2) }
    }

    struct Branch: Identifiable {
        let origins: [Origin]
        let relayFrame: CGRect?
        let start: CGPoint
        let end: CGPoint
        var first: NeighbourEntry { origins[0].entry }
        var id: String { first.id }
    }

    let groups: [[NeighbourEntry]]
    let height: CGFloat
    let compact: Bool
    private var rowHeight: CGFloat { compact ? 40 : 68 }

    /// Share a last hop only when both the relay identity and the medium match.
    init(direct: [NeighbourEntry], relayed: [NeighbourEntry], compact: Bool = false) {
        self.compact = compact
        let relays = Dictionary(grouping: relayed) { ($0.relay ?? "") + $0.medium }
        let grouped = relays.values.map { entries in
            entries.sorted { $0.hops == $1.hops ? $0.id < $1.id : $0.hops > $1.hops }
        }
        groups = (direct.map { [$0] } + grouped).sorted {
            $0.count == $1.count ? $0[0].id < $1[0].id : $0.count > $1.count
        }
        height = max(compact ? 126 : 212, groups.reduce(CGFloat.zero) { $0 + Self.span($1, compact: compact) })
    }

    /// Leave room for the relay label even if a single origin is visible.
    private static func span(_ entries: [NeighbourEntry], compact: Bool) -> CGFloat {
        if compact { return entries[0].relay == nil ? 64 : max(96, CGFloat(entries.count) * 40 + 8) }
        return entries[0].relay == nil ? 82 : max(104, CGFloat(entries.count) * 68 + 12)
    }

    /// Fit four columns without allocating one placeholder for every reported hop.
    func layout(width: CGFloat, scale: CGFloat) -> (receiver: CGRect, branches: [Branch]) {
        let hubWidth = min(180, width * 0.195)
        let hubHeight = max(92, CGFloat(groups.count + 1) * 6)
        let hub = CGRect(x: width - hubWidth - 1, y: (height * scale - hubHeight) / 2,
                         width: hubWidth, height: hubHeight)
        let cardWidth = min(264, width * 0.295)
        let relayWidth = min(160, width * 0.18)
        let relayX = min(width * 0.60, hub.minX - width * 0.12 - relayWidth)
        let gap = relayX - cardWidth - 1
        let unknownWidth = min(164, gap * 0.68)
        let total = groups.reduce(CGFloat.zero) { $0 + Self.span($1, compact: compact) }
        var y = (height - total) * scale / 2
        var branches: [Branch] = []
        for (index, entries) in groups.enumerated() {
            let span = Self.span(entries, compact: compact) * scale
            let middle = y + span / 2
            let relayHeight = max(90 * scale, CGFloat(entries.count + 1) * 7)
            let relay = entries[0].relay.map { _ in
                CGRect(x: relayX, y: middle - relayHeight / 2, width: relayWidth, height: relayHeight)
            }
            let origins = entries.enumerated().map { row, entry in
                let offset = CGFloat(row) - CGFloat(entries.count - 1) / 2
                let center = middle + offset * rowHeight * scale
                let cardHeight = (compact ? (relay == nil ? 56 : 32) : (relay == nil ? 72 : 54)) * scale
                let card = CGRect(x: 1, y: center - cardHeight / 2, width: cardWidth, height: cardHeight)
                let unknown = entry.hops > 2
                    ? CGRect(x: card.maxX + (gap - unknownWidth) * 0.32, y: center - (compact ? 16 : 20) * scale,
                             width: unknownWidth, height: (compact ? 32 : 40) * scale) : nil
                let target = relay.map {
                    CGPoint(x: $0.minX - 2, y: $0.minY + $0.height * CGFloat(row + 1) / CGFloat(entries.count + 1))
                }
                return Origin(entry: entry, frame: card, unknownFrame: unknown, target: target)
            }
            let start = CGPoint(x: relay?.maxX ?? origins[0].frame.maxX, y: middle)
            let end = CGPoint(x: hub.minX - 3, y: hub.minY + hub.height * CGFloat(index + 1) / CGFloat(groups.count + 1))
            branches.append(Branch(origins: origins, relayFrame: relay, start: start, end: end))
            y += span
        }
        return (hub, branches)
    }
}

/// Show reported earlier hops separately from the measured radio link into the receiver.
struct NeighbourTopology: View {
    let centerName: String
    let direct: [NeighbourEntry]
    let relayed: [NeighbourEntry]
    let names: [String: String]
    @Binding var selection: NeighbourEntry?
    var compact = false
    @Environment(\.managerSize) private var size
    @State private var zoom: CGFloat = 1

    var body: some View {
        let graph = NeighbourDiagram(direct: direct, relayed: relayed, compact: compact)
        let available: CGFloat = compact ? (size.short ? 154 : size.roomy ? 290 : 174)
            : (size.short ? 318 : size.roomy ? 468 : 390)
        let fit = min(1, max(0.55, available / graph.height))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                if graph.groups.contains(where: { $0.first?.medium == "LoRa" }) { legend("LoRa") }
                if graph.groups.contains(where: { $0.first?.medium == "Bluetooth" }) { legend("Bluetooth") }
                if !relayed.isEmpty { legend("Earlier hops") }
                Spacer(minLength: 4)
                IconTap(symbol: "minus.magnifyingglass", hint: "Zoom out") {
                    zoom = max(1, zoom / 1.5)
                }.disabled(zoom == 1)
                Text("\(Int((fit * zoom * 100).rounded()))%")
                    .monospacedDigit().foregroundStyle(Color.pale).frame(minWidth: 42)
                IconTap(symbol: "plus.magnifyingglass", hint: "Zoom in") {
                    zoom = min(2 / fit, zoom * 1.5)
                }.disabled(fit * zoom >= 2)
                Action("Fit", "arrow.up.left.and.arrow.down.right", .link, 32) { zoom = 1 }
                    .disabled(zoom == 1).accessibilityLabel("Fit all observations")
            }
            GeometryReader { area in
                if zoom == 1 {
                    drawing(graph, width: area.size.width, fit: fit)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        drawing(graph, width: area.size.width, fit: fit)
                    }.defaultScrollAnchor(.center)
                }
            }.frame(height: graph.height * fit)
            Text(compact ? "Radio observations show received announcements. Messages can take a different path."
                 : relayed.isEmpty ? "Arrows show incoming announces from direct neighbours."
                 : "Only one-hop announcements count as direct. A relay can forward other identities without announcing itself. Signal readings cover the last hop. Dotted lines show earlier hops inferred from the count.")
                .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
            if zoom > 1 {
                Text("Scroll to pan. Choose Fit to see the whole graph.").foregroundStyle(Color.ice)
            }
        }
        .font(.system(size: 14))
        .telemetryInset(compact || size.short ? 12 : 16)
        .onChange(of: fit) { zoom = min(zoom, 2 / fit) }
        .onChange(of: direct.map(\.id).sorted() + relayed.map(\.id).sorted()) { zoom = 1 }
    }

    /// Use a dashed line in addition to the violet tint for Bluetooth.
    private func legend(_ medium: String) -> some View {
        HStack(spacing: 6) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 1))
                path.addLine(to: CGPoint(x: 26, y: 1))
            }.stroke(tint(medium), style: stroke(medium)).frame(width: 26, height: 2)
            Text(medium)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(medium == "LoRa" ? "LoRa, solid line" : medium == "Bluetooth" ? "Bluetooth, dashed line" : "Earlier hops, dotted line")
    }

    /// Match the signal colors in the key and at the receiving end.
    private func tint(_ medium: String) -> Color {
        medium == "LoRa" ? TelemetryPalette.sea : medium == "Bluetooth" ? TelemetryPalette.violet : .pale
    }

    /// Distinguish media independently of color.
    private func stroke(_ medium: String) -> StrokeStyle {
        StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: medium == "LoRa" ? [] : medium == "Bluetooth" ? [4, 4] : [0.6, 4])
    }

    /// At fit size condense tall graphs vertically. Above actual size use native two-axis scrolling.
    private func drawing(_ graph: NeighbourDiagram, width: CGFloat, fit: CGFloat) -> some View {
        let scale = min(1, fit * zoom)
        let magnification = max(1, fit * zoom)
        let layout = graph.layout(width: width, scale: scale)
        return ZStack(alignment: .topLeading) {
            ForEach(layout.branches) { branch in
                path(branch, scale: scale, single: layout.branches.count == 1)
            }
            VStack(spacing: 5) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 20)).foregroundStyle(Color.ice)
                Text(centerName).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    .multilineTextAlignment(.center).truncationMode(.middle)
                Text("Receiver").font(.system(size: 12)).foregroundStyle(Color.pale)
            }
            .padding(.horizontal, 6)
            .frame(width: layout.receiver.width, height: layout.receiver.height)
            .background(Color.navy, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.ice))
            .position(x: layout.receiver.midX, y: layout.receiver.midY)
            .accessibilityElement(children: .ignore).accessibilityLabel("Receiver, \(centerName)")
            .accessibilitySortPriority(1)
        }
        .frame(width: width, height: graph.height * scale)
        .scaleEffect(magnification, anchor: .topLeading)
        .frame(width: width * magnification, height: graph.height * fit * zoom, alignment: .topLeading)
    }

    /// Draw every source separately and merge only the observed last hop.
    @ViewBuilder private func path(_ branch: NeighbourDiagram.Branch, scale: CGFloat, single: Bool) -> some View {
        let medium = branch.first.medium
        let bend = branch.relayFrame == nil ? branch.end.x - (branch.end.x - branch.start.x) * 0.19 : nil
        connection(branch.start, branch.end, medium: medium, bend: bend)
        if let frame = branch.relayFrame, let relay = branch.first.relay {
            relayCard(relay, medium: medium, single: single, frame: frame)
            if single {
                Text(medium).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint(medium))
                    .position(x: (branch.start.x + branch.end.x) / 2, y: branch.end.y - 14)
            }
        }
        ForEach(branch.origins) { origin in
            let frame = origin.frame
            if let target = origin.target {
                let start = CGPoint(x: frame.maxX, y: frame.midY)
                if let box = origin.unknownFrame {
                    connection(start, CGPoint(x: box.minX - 2, y: box.midY), medium: "Earlier hops")
                    unknownCard(origin.unknownCount, frame: box)
                    connection(CGPoint(x: box.maxX, y: box.midY), target, medium: "Earlier hops")
                } else {
                    connection(start, target, medium: "Earlier hops", bend: target.x - (target.x - start.x) * 0.22)
                }
            }
            VStack(spacing: 0) {
                if origin.entry.relay == nil { branchHeader(origin.entry, scale: scale) }
                observation(origin.entry, scale: scale)
            }
            .frame(width: frame.width, height: frame.height)
            .background(Color.navy, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(TelemetryPalette.grid))
            .position(x: frame.midX, y: frame.midY)
        }
    }

    /// Keep a full relay hash accessible even if its display name is shared.
    private func relayCard(_ relay: String, medium: String, single: Bool, frame: CGRect) -> some View {
        let label = names[relay] ?? shortID(relay)
        let detail = "Last relay, \(names[relay] ?? "") \(relay), \(medium)"
        return VStack(spacing: 3) {
            if frame.height >= 72 {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 18)).foregroundStyle(tint(medium))
            }
            Text(label).font(.system(size: 14, weight: .semibold)).truncationMode(.middle)
            Text(single ? "Last relay" : "Relay · \(medium)").font(.system(size: 12)).foregroundStyle(Color.pale)
        }
        .lineLimit(1).minimumScaleFactor(0.82).padding(.horizontal, 4)
        .frame(width: frame.width, height: frame.height)
        .background(Color.navy, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint(medium)))
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .ignore).accessibilityLabel(detail).help(detail)
    }

    /// A reported hop count is not evidence that two paths used the same intermediate devices.
    private func unknownCard(_ count: Int, frame: CGRect) -> some View {
        let label = count == 1 ? "Unknown relay" : "\(count) unknown relays"
        return HStack(spacing: 4) {
            if frame.width >= 114 && (count == 1 || frame.width >= 150) { Image(systemName: "questionmark.circle") }
            let compact = frame.width < (count == 1 ? 90 : 124) && frame.height < 32
            Text(compact ? "\(count) unknown" : label)
                .lineLimit(frame.height < 32 ? 1 : 2).multilineTextAlignment(.center)
                .minimumScaleFactor(0.79).padding(.horizontal, 3)
        }
        .font(.system(size: 12)).foregroundStyle(Color.pale)
        .frame(width: frame.width, height: frame.height)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.pale, style: StrokeStyle(dash: [4, 4])))
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .ignore).accessibilityLabel(label).help(label)
    }

    /// Keep the curve in the clear gutter and point toward the last relay or the receiver.
    private func connection(_ a: CGPoint, _ b: CGPoint, medium: String, bend: CGFloat? = nil) -> some View {
        let mid = ((bend ?? a.x) + b.x) / 2
        let wing = b.x - 5
        return ZStack {
            Path { path in
                path.move(to: a)
                if let bend { path.addLine(to: CGPoint(x: bend, y: a.y)) }
                path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }.stroke(tint(medium), style: stroke(medium))
            Path { path in
                path.move(to: CGPoint(x: wing, y: b.y - 2.5))
                path.addLine(to: b)
                path.addLine(to: CGPoint(x: wing, y: b.y + 2.5))
            }.stroke(tint(medium), lineWidth: 1.8)
        }.accessibilityHidden(true).allowsHitTesting(false)
    }

    /// Only a direct observation can include the device that hosted an application.
    private func branchHeader(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(entry.medium).foregroundStyle(tint(entry.medium))
            Spacer(minLength: 0)
            if let device = entry.device {
                Text("On")
                Text(names[device] ?? shortID(device)).truncationMode(.middle)
                    .fontDesign(.monospaced).accessibilityLabel("Device \(names[device] ?? "") \(device)")
            } else {
                Text("Direct")
            }
        }
        .font(.system(size: min(13, 26 * scale - 2), weight: .medium))
        .foregroundStyle(Color.pale).lineLimit(1)
        .padding(.horizontal, 8).frame(height: 26 * scale)
        .accessibilityElement(children: .combine)
    }

    /// Select an origin and its measured leg. Never transfer one origin's signal to another.
    private func observation(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        let selected = entry.id == selection?.id
        let name = names[entry.identity]
        let hops = entry.hops == 1 ? "1 hop" : "\(entry.hops) hops"
        let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" } ?? "—"
        let noise = entry.snr.first.flatMap { $0 }.map { " · \($0.formatted()) dB" } ?? ""
        let source = entry.relay.map { "via relay \(names[$0] ?? "") \($0), last hop" }
            ?? entry.device.map { "app on device \($0)" } ?? "direct"
        let detail = "\(name ?? "Identity") \(entry.identity), \(hops), \(entry.medium), \(source), \(strength)\(noise)"
        return Button {
            selection = entry
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if entry.device != nil { Image(systemName: "app") }
                    Text(name ?? shortID(entry.identity))
                        .font(.system(size: scale < 0.75 ? 12 : 14, weight: .semibold,
                                      design: name == nil ? .monospaced : .default)).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(hops).foregroundStyle(Color.pale).layoutPriority(1)
                    if !compact && scale < 0.75 {
                        Text(strength).foregroundStyle(tint(entry.medium)).layoutPriority(1)
                    }
                }
                if !compact && scale >= 0.75 {
                    Text((entry.relay == nil ? "" : "Last hop ") + strength + noise)
                        .foregroundStyle(tint(entry.medium)).minimumScaleFactor(0.85)
                }
            }
            .monospacedDigit().font(.system(size: 12)).lineLimit(1)
            .padding(.horizontal, 8).frame(height: (compact ? (entry.relay == nil ? 30 : 32) : (entry.relay == nil ? 46 : 54)) * scale)
            .background(selected ? Color.coral.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.coral : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail)
        .accessibilityHint("Show the observation details below the graph.")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(detail)
    }

    /// Keep both ends visible in small marks. The full label is available on focus and hover.
    private func shortID(_ id: String) -> String {
        String(id.prefix(5)) + "…" + String(id.suffix(4))
    }
}
