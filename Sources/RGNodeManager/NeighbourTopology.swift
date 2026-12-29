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

    /// One final connection per medium. Only a separate one-hop observation supplies direct signal data.
    struct Link: Identifiable {
        let medium: String
        let direct: NeighbourEntry?
        let forwards: Bool
        let start: CGPoint
        let end: CGPoint
        var id: String { medium }

        static let nameHeight: CGFloat = 18
        let rowHeight: CGFloat
    }

    struct Branch: Identifiable {
        let origins: [Origin]
        let relayFrame: CGRect?
        let links: [Link]
        var first: NeighbourEntry { origins[0].entry }
        var id: String { first.id }
    }

    /// Keep a relay's own announcements on its card, separate from the origins it forwards.
    struct Group: Equatable {
        let entries: [NeighbourEntry]
        let direct: [NeighbourEntry]
        var first: NeighbourEntry { entries[0] }
        let media: [String]

        /// Use the same top-to-bottom order for the origin rows, radio labels and outgoing links.
        init(entries: [NeighbourEntry], direct: [NeighbourEntry] = []) {
            self.entries = entries
            self.direct = direct
            media = Set((entries + direct).map(\.medium)).sorted(by: >)
        }

        /// A host label belongs to its direct reading, even when the identity also acts as a relay.
        var linkHeight: CGFloat { direct.contains { $0.device != nil } ? 70 : 52 }

        var minimumRelayHeight: CGFloat {
            guard !direct.isEmpty else { return 0 }
            return media.count == 1 ? linkHeight + 24 : 2 * linkHeight + 38
        }

        /// Keep incoming and outgoing arrows aligned with the corresponding medium on a shared card.
        func centerOffset(index: Int) -> CGFloat {
            guard media.count > 1 else { return 0 }
            return Link.nameHeight / 2 + (CGFloat(index) - CGFloat(media.count - 1) / 2) * linkHeight
        }

        /// A device adds a line below the app name, never a hop or a second card.
        func originHeight(compact: Bool) -> CGFloat {
            if first.relay != nil { return compact ? 32 : 54 }
            return (compact ? 56 : 72) + (first.device == nil ? 0 : 28)
        }

        /// Leave space for the name and for each selectable direct reading at the smallest zoom.
        func span(compact: Bool) -> CGFloat {
            guard first.relay != nil else { return originHeight(compact: compact) + (compact ? 8 : 10) }
            let rows = CGFloat(entries.count) * (compact ? 40 : 68) + (compact ? 8 : 12)
            let minimum: CGFloat = direct.isEmpty ? (compact ? 96 : 104)
                : ceil((minimumRelayHeight + 5) / NeighbourDiagram.minimumScale)
            return max(rows, minimum)
        }
    }

    static let minimumScale: CGFloat = 0.55
    let groups: [Group]
    let height: CGFloat
    let compact: Bool
    private var rowHeight: CGFloat { compact ? 40 : 68 }

    /// Match the full identity, never an announced name, a shortened hash or the hosting device.
    init(direct: [NeighbourEntry], relayed: [NeighbourEntry], compact: Bool = false) {
        self.compact = compact
        let byIdentity = Dictionary(grouping: direct, by: \.identity)
        let byRelay = Dictionary(grouping: relayed) { $0.relay ?? "" }
        var branches = direct.filter { byRelay[$0.identity] == nil }.map { Group(entries: [$0]) }
        for (relay, entries) in byRelay {
            let byMedium = Dictionary(grouping: entries, by: \.medium)
            let batches = byMedium.keys.sorted(by: >).map { medium in
                byMedium[medium, default: []].sorted { $0.hops == $1.hops ? $0.id < $1.id : $0.hops > $1.hops }
            }
            if let observations = byIdentity[relay] {
                branches.append(Group(entries: batches.flatMap { $0 }, direct: observations.sorted { $0.id < $1.id }))
            } else {
                branches += batches.map { Group(entries: $0) }
            }
        }
        groups = branches.sorted {
            $0.entries.count == $1.entries.count ? $0.first.id < $1.first.id : $0.entries.count > $1.entries.count
        }
        height = max(compact ? 126 : 212, groups.reduce(CGFloat.zero) { $0 + $1.span(compact: compact) })
    }

    /// Fit four columns without allocating one placeholder for every reported hop.
    func layout(width: CGFloat, scale: CGFloat) -> (receiver: CGRect, branches: [Branch]) {
        let hubWidth = min(180, width * 0.195)
        let linkCount = groups.reduce(0) { $0 + $1.media.count }
        let hubHeight = max(92, CGFloat(linkCount + 1) * 6)
        let hub = CGRect(x: width - hubWidth - 1, y: (height * scale - hubHeight) / 2,
                         width: hubWidth, height: hubHeight)
        let cardWidth = min(264, width * 0.295)
        let relayWidth = min(160, width * 0.18)
        let relayX = min(width * 0.60, hub.minX - width * 0.12 - relayWidth)
        let gap = relayX - cardWidth - 1
        let unknownWidth = min(164, gap * 0.68)
        let total = groups.reduce(CGFloat.zero) { $0 + $1.span(compact: compact) }
        var y = (height - total) * scale / 2
        var linkIndex = 0
        var branches: [Branch] = []
        for group in groups {
            let entries = group.entries
            let media = group.media
            let span = group.span(compact: compact) * scale
            let middle = y + span / 2
            let relayHeight = min(span - 4, max(group.minimumRelayHeight, 90 * scale, CGFloat(entries.count + 1) * 7))
            let relay = group.first.relay.map { _ in
                CGRect(x: relayX, y: middle - relayHeight / 2, width: relayWidth, height: relayHeight)
            }
            let batches = Dictionary(grouping: entries, by: \.medium)
            var seen = [String: Int]()
            let origins = entries.enumerated().map { row, entry in
                let offset = CGFloat(row) - CGFloat(entries.count - 1) / 2
                let center = middle + offset * rowHeight * scale
                let cardHeight = group.originHeight(compact: compact) * scale
                let card = CGRect(x: 1, y: center - cardHeight / 2, width: cardWidth, height: cardHeight)
                let unknown = entry.hops > 2
                    ? CGRect(x: card.maxX + (gap - unknownWidth) * 0.32, y: center - (compact ? 16 : 20) * scale,
                             width: unknownWidth, height: (compact ? 32 : 40) * scale) : nil
                let target = relay.map {
                    let index = media.firstIndex(of: entry.medium) ?? 0
                    let center = $0.midY + group.centerOffset(index: index)
                    let length = media.count == 1 ? $0.height : group.linkHeight - 2
                    seen[entry.medium, default: 0] += 1
                    let fraction = CGFloat(seen[entry.medium, default: 0]) / CGFloat(batches[entry.medium, default: []].count + 1)
                    return CGPoint(x: $0.minX - 2, y: center + length * (fraction - 0.5))
                }
                return Origin(entry: entry, frame: card, unknownFrame: unknown, target: target)
            }
            let links = media.enumerated().map { index, medium in
                linkIndex += 1
                let offset = group.centerOffset(index: index)
                let start = CGPoint(x: relay?.maxX ?? origins[0].frame.maxX, y: middle + offset)
                let end = CGPoint(x: hub.minX - 3, y: hub.minY + hub.height * CGFloat(linkIndex) / CGFloat(linkCount + 1))
                return Link(medium: medium, direct: group.direct.first { $0.medium == medium },
                            forwards: relay != nil && batches[medium] != nil, start: start, end: end,
                            rowHeight: group.linkHeight)
            }
            branches.append(Branch(origins: origins, relayFrame: relay, links: links))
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
        let fit = min(1, max(NeighbourDiagram.minimumScale, available / graph.height))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                if graph.groups.contains(where: { $0.media.contains("LoRa") }) { legend("LoRa") }
                if graph.groups.contains(where: { $0.media.contains("Bluetooth") }) { legend("Bluetooth") }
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
        ForEach(branch.links) { link in
            let bend = branch.relayFrame == nil ? link.end.x - (link.end.x - link.start.x) * 0.19 : nil
            connection(link.start, link.end, medium: link.medium, bend: bend)
        }
        if let frame = branch.relayFrame, let relay = branch.first.relay {
            relayCard(relay, links: branch.links, single: single, frame: frame)
            if single, branch.links.count == 1, let link = branch.links.first {
                Text(link.medium).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint(link.medium))
                    .position(x: (link.start.x + link.end.x) / 2, y: link.end.y - 14)
                if link.direct != nil {
                    Text("1 hop").font(.system(size: 12)).foregroundStyle(Color.pale)
                        .position(x: (link.start.x + link.end.x) / 2, y: link.end.y + 14)
                }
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

    /// Only a relay's own one-hop record can open a direct inspector or supply its signal.
    private func relayCard(_ relay: String, links: [NeighbourDiagram.Link], single: Bool, frame: CGRect) -> some View {
        let label = names[relay] ?? shortID(relay)
        let mixed = links.count > 1
        let color = mixed ? Color.ice : tint(links[0].medium)
        let selected = selection.map { entry in links.contains { $0.direct?.id == entry.id } } ?? false
        let rowHeight = mixed ? links[0].rowHeight : frame.height
        return VStack(spacing: 0) {
            if mixed { relayName(label).frame(height: NeighbourDiagram.Link.nameHeight) }
            ForEach(links) { link in
                if let entry = link.direct {
                    let role = link.forwards ? "Direct · Relay" : "Direct"
                    observationButton(entry, role: role) {
                        VStack(spacing: 2) {
                            if !mixed {
                                if frame.height >= 82 && single { relayIcon(color) }
                                relayName(label)
                            }
                            if mixed || !single {
                                Text("\(entry.medium) · 1 hop").foregroundStyle(tint(entry.medium))
                            }
                            Text(role).foregroundStyle(Color.pale)
                            if let device = entry.device { deviceLabel(device) }
                            if let signal = signalText(entry) {
                                Text(signal).monospacedDigit().foregroundStyle(tint(entry.medium))
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(selection?.id == entry.id ? Color.coral.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .frame(height: rowHeight)
                } else {
                    let detail = "Last relay, \(names[relay] ?? "") \(relay), \(link.medium)"
                    VStack(spacing: 3) {
                        if !mixed {
                            if frame.height >= 72 { relayIcon(color) }
                            relayName(label)
                        }
                        Text(single && !mixed ? "Last relay" : "Relay · \(link.medium)").foregroundStyle(Color.pale)
                    }
                    .frame(height: rowHeight)
                    .accessibilityElement(children: .ignore).accessibilityLabel(detail).help(detail)
                }
            }
        }
        .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 4)
        .frame(width: frame.width, height: frame.height)
        .background(Color.navy, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.coral : color))
        .position(x: frame.midX, y: frame.midY)
    }

    /// Keep a relay recognizable in narrow graphs without repeating its name for each medium.
    private func relayName(_ label: String) -> some View {
        Text(label).font(.system(size: 14, weight: .semibold)).truncationMode(.middle)
    }

    /// Use the same antenna for relays with and without a direct reading.
    private func relayIcon(_ color: Color) -> some View {
        Image(systemName: "antenna.radiowaves.left.and.right")
            .font(.system(size: 18)).foregroundStyle(color).accessibilityHidden(true)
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

    /// Show the host separately from the app identity and its one-hop status.
    private func deviceLabel(_ device: String) -> some View {
        HStack(spacing: 3) {
            Text("Device ·").fixedSize()
            Text(names[device] ?? shortID(device))
                .fontDesign(names[device] == nil ? .monospaced : .default)
                .truncationMode(.middle)
        }
        .foregroundStyle(Color.pale).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// The medium and direct status apply to every one-hop observation, including apps.
    private func branchHeader(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(entry.medium).foregroundStyle(tint(entry.medium))
            Spacer(minLength: 0)
            Text("Direct")
        }
        .font(.system(size: min(13, 26 * scale - 2), weight: .medium))
        .foregroundStyle(Color.pale).lineLimit(1)
        .padding(.horizontal, 8).frame(height: 26 * scale)
        .accessibilityElement(children: .combine)
    }

    /// Format the most recent signal from this observation only. Bluetooth has no SNR.
    private func signalText(_ entry: NeighbourEntry) -> String? {
        let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" }
        let noise = entry.snr.first.flatMap { $0 }.map { "\($0.formatted()) dB" }
        let values = [strength, noise].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    /// Share keyboard activation and the full observation label between origin and relay cards.
    private func observationButton(_ entry: NeighbourEntry, role: String? = nil,
                                   @ViewBuilder label: () -> some View) -> some View {
        let name = names[entry.identity] ?? "Identity"
        let hops = entry.hops == 1 ? "1 hop" : "\(entry.hops) hops"
        let source = entry.relay.map { "via relay \(names[$0] ?? "") \($0), last hop" }
            ?? (role ?? "Direct")
        let host = entry.device.map { device in
            "app on device " + [names[device], device].compactMap { $0 }.joined(separator: " ")
        }
        let detail = ["\(name) \(entry.identity)", hops, entry.medium, source, host,
                      signalText(entry) ?? "Signal not reported"]
            .compactMap { $0 }.joined(separator: ", ")
        return Button { selection = entry } label: { label() }
            .buttonStyle(.plain)
            .accessibilityLabel(detail)
            .accessibilityHint("Show the observation details below the graph.")
            .accessibilityAddTraits(selection?.id == entry.id ? .isSelected : [])
            .help(detail)
    }

    /// Select an origin and its measured leg. Never transfer one origin's signal to another.
    private func observation(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        let selected = entry.id == selection?.id
        let name = names[entry.identity]
        let hops = entry.hops == 1 ? "1 hop" : "\(entry.hops) hops"
        let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" } ?? "—"
        return observationButton(entry) {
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
                if let device = entry.device { deviceLabel(device) }
                if !compact && scale >= 0.75 {
                    Text((entry.relay == nil ? "" : "Last hop ") + (signalText(entry) ?? "—"))
                        .foregroundStyle(tint(entry.medium)).minimumScaleFactor(0.85)
                }
            }
            .monospacedDigit().font(.system(size: 12)).lineLimit(1)
            .padding(.horizontal, 8).frame(maxHeight: .infinity)
            .background(selected ? Color.coral.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.coral : .clear))
            .contentShape(Rectangle())
        }
    }

    /// Keep both ends visible in small marks. The full label is available on focus and hover.
    private func shortID(_ id: String) -> String {
        String(id.prefix(5)) + "…" + String(id.suffix(4))
    }
}
