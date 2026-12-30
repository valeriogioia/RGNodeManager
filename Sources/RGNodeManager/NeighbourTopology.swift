import SwiftUI

/// The receiver is always at the top. Earlier hops are inferred from the reported distance.
struct NeighbourTopology: View {
    let centerName: String
    let direct: [NeighbourEntry]
    let relayed: [NeighbourEntry]
    let names: [String: String]
    @Binding var selection: NeighbourEntry?
    var compact = false
    var coveredWidth: CGFloat = 0
    @Environment(\.managerSize) private var size
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var viewport: CGFloat = 0
    @State private var zoom: CGFloat = 0

    private var mutedOpacity: Double { contrast == .increased ? 0.82 : 0.62 }
    private var pathColor: Color { TelemetryPalette.path }

    /// Describe the same observation to VoiceOver without implying that earlier relays are identified.
    private var pathDescription: String {
        guard let selection else { return "" }
        let source = labelFor(selection.identity)
        guard let relay = selection.relay else { return "Selected path from \(source), direct over \(selection.medium)" }
        let count = selection.hops - 2
        let inferred = count == 0 ? "" : count == 1 ? "one unknown relay, " : "\(count) unknown relays, "
        return "Selected path from \(source), \(inferred)via \(labelFor(relay)), last hop over \(selection.medium)"
    }

    var body: some View {
        let graph = NeighbourDiagram(direct: direct, relayed: relayed, compact: compact)
        let inset: CGFloat = compact || size.short ? 12 : 16
        let width = max(1, viewport > 0 ? viewport : size.width - size.railWidth - 56 - 2 * inset)
        let layout = graph.layout(width: width)
        let fit = min(1, width / layout.width)
        let scale = max(fit, zoom)
        VStack(alignment: .leading, spacing: 10) {
            controls(graph, scale: scale, fit: fit)
            ZStack(alignment: .topLeading) {
                GeometryReader { area in
                    let visible = max(1, area.size.width - max(0, coveredWidth - inset - 16))
                    if scale > fit || coveredWidth > 0 {
                        let anchor = layout.anchor(for: selection, scale: scale,
                                                   viewport: CGSize(width: visible, height: area.size.height))
                        ScrollViewReader { reader in
                            ScrollView(scale > fit ? [.horizontal, .vertical] : .horizontal) {
                                drawing(layout, scale: scale).id("radioCanvas")
                            }
                            .defaultScrollAnchor(anchor)
                            .frame(width: visible)
                            .task(id: anchor) {
                                guard selection != nil else { return }
                                await Task.yield()
                                guard !Task.isCancelled else { return }
                                reader.scrollTo("radioCanvas", anchor: anchor)
                            }
                        }
                    } else {
                        drawing(layout, scale: scale)
                    }
                }
                if let selection, let card = layout.card(for: selection), scale == fit {
                    // Keep the reveal target outside the graph’s horizontal scroller.
                    VStack(spacing: 0) {
                        Color.clear.frame(height: card.frame.minY * scale)
                        RevealNeighbourCard().frame(height: card.frame.height * scale)
                            .id(card.frame.midY * scale)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(height: layout.height * fit + (scale > fit ? min(200, layout.height * (scale - fit)) : 0))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewport = $0 }
            if scale > fit {
                Text("Scroll to pan. Choose Fit to see the whole graph.").foregroundStyle(Color.ice)
            }
            Text(compact ? "Radio observations show received announcements. Messages can take a different path."
                 : "Arrows point toward the receiver. Earlier hops are inferred. Signal readings cover only the last radio link. A relay counts as direct only when the board hears its own announcement.")
                .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14))
        .telemetryInset(inset)
        .overlayPreferenceValue(RoleHover.self) { hover in
            if let hover {
                GeometryReader { area in
                    NeighbourRoleTip(role: hover.role, pointer: area[hover.pointer], width: max(1, area.size.width - max(0, coveredWidth - 16)))
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: direct.map(\.id).sorted() + relayed.map(\.id).sorted()) {
            zoom = 0
            selection = nil
        }
    }

    /// Start with all paths visible, then let the user zoom into a group of neighbours.
    private func controls(_ graph: NeighbourDiagram, scale: CGFloat, fit: CGFloat) -> some View {
        HStack(spacing: 9) {
            if graph.stations.contains(where: { $0.links.contains { $0.medium == "LoRa" } }) { legend("LoRa") }
            if graph.stations.contains(where: { $0.links.contains { $0.medium == "Bluetooth" } }) { legend("Bluetooth") }
            if !graph.depths.isEmpty { legend("Earlier hops") }
            Spacer(minLength: 4)
            IconTap(symbol: "minus.magnifyingglass", hint: "Zoom out") {
                zoom = max(fit, scale / 1.4)
            }.disabled(scale <= fit)
            Text("\(Int((scale * 100).rounded()))%")
                .monospacedDigit().foregroundStyle(Color.pale).frame(minWidth: 42)
            IconTap(symbol: "plus.magnifyingglass", hint: "Zoom in") {
                zoom = min(2, scale * 1.4)
            }.disabled(scale >= 2)
            Action("Fit", "arrow.up.left.and.arrow.down.right", .link, 32) { zoom = 0 }
                .disabled(scale <= fit).accessibilityLabel("Fit all observations")
        }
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

    /// Geometry is shared by the two topology modes. Scale the cards and their endpoints together.
    private func drawing(_ layout: NeighbourDiagram.Layout, scale: CGFloat) -> some View {
        let hub = layout.receiver
        return ZStack(alignment: .topLeading) {
            tierLabel("Receiver", width: layout.gutter, center: hub.midY)
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 20)).foregroundStyle(Color.ice)
                Text(centerName).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    .multilineTextAlignment(.center).truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .frame(width: hub.width, height: hub.height)
            .background(Color.navy, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selection == nil ? Color.ice : pathColor, lineWidth: selection == nil ? 1 : 2.5))
            .position(x: hub.midX, y: hub.midY)
            .accessibilityElement(children: .ignore).accessibilityLabel("Receiver, \(centerName)")
            .accessibilityValue(pathDescription)
            .accessibilitySortPriority(1)
            ForEach(layout.tiers) { tier in
                Line().position(x: layout.width / 2, y: tier.hop == 1 ? hub.maxY + 13 : tier.top - 32)
                tierLabel(tier.hop == 1 ? "1 hop" : "\(tier.hop) hops",
                          width: layout.gutter, center: tier.center,
                          stations: tier.hop == 1 ? tier.cards.count : nil)
            }
            Canvas { context, _ in
                // Paint the entire selected path last so crossings cannot hide a highlighted segment.
                var background = context
                if selection != nil { background.opacity = contrast == .increased ? 0.45 : 0.25 }
                for arrow in layout.arrows where !arrow.isOnPath(selection) {
                    draw(arrow, in: &background, highlighted: false)
                }
                if let selection {
                    for arrow in layout.arrows where arrow.isOnPath(selection) {
                        draw(arrow, in: &context, highlighted: true)
                    }
                }
            }
            .frame(width: layout.width, height: layout.height)
            .accessibilityHidden(true).allowsHitTesting(false)
            ForEach(layout.tiers) { tier in
                ForEach(tier.cards) { card in
                    let emphasis = card.item.emphasis(for: selection)
                    cardView(card, emphasis: emphasis)
                        .opacity(emphasis == .muted ? mutedOpacity : 1)
                        .position(x: card.frame.midX, y: card.frame.midY)
                }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: layout.width * scale, height: layout.height * scale, alignment: .topLeading)
    }

    /// Explicitly distinguish relay-only cards from neighbours heard directly.
    private func tierLabel(_ text: String, width: CGFloat, center: CGFloat, stations: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.system(size: 15, weight: .semibold))
            if let stations {
                let count = Set(direct.map(\.identity)).count
                let relays = stations - count
                VStack(alignment: .leading, spacing: 2) {
                    if relays == 0 {
                        Text(count == 1 ? "1 neighbour" : "\(count) neighbours")
                    } else {
                        Text("\(count) direct")
                        Text(relays == 1 ? "1 relay only" : "\(relays) relays only")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Color.pale).lineLimit(1).minimumScaleFactor(0.82)
            }
        }
        .frame(width: width - 6, alignment: .leading).position(x: width / 2 - 3, y: center)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    /// End every wire at its own upward arrowhead, including both media on a shared station.
    private func draw(_ arrow: NeighbourDiagram.Arrow, in context: inout GraphicsContext, highlighted: Bool) {
        let medium = arrow.medium ?? "Earlier hops"
        let color = highlighted && medium != "Bluetooth" ? pathColor : tint(medium)
        var style = stroke(medium)
        if highlighted {
            style.lineWidth = 4.5
            if arrow.medium == nil { style.dash = [8, 8] }
            if medium == "Bluetooth" { style.dash = [3, 7] }
        }
        let wing = highlighted ? arrow.highlightedWing : arrow.wing
        let headHeight: CGFloat = highlighted ? 11 : 7
        let middle = (arrow.bendStart.y + arrow.bendEnd.y) / 2
        let tip = arrow.end
        var wire = Path()
        wire.move(to: arrow.start)
        wire.addLine(to: arrow.bendStart)
        wire.addCurve(to: arrow.bendEnd, control1: CGPoint(x: arrow.start.x, y: middle),
                      control2: CGPoint(x: tip.x, y: middle))
        wire.addLine(to: CGPoint(x: tip.x, y: tip.y + headHeight - 2))
        context.stroke(wire, with: .color(color), style: style)
        var head = Path()
        head.move(to: tip)
        head.addLine(to: CGPoint(x: tip.x - wing, y: tip.y + headHeight))
        head.addLine(to: CGPoint(x: tip.x + wing, y: tip.y + headHeight))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }

    /// An inferred relay cannot be selected as if it were a measured neighbour.
    @ViewBuilder private func cardView(_ card: NeighbourDiagram.Card, emphasis: NeighbourDiagram.Emphasis) -> some View {
        let frame = card.frame
        let shape = RoundedRectangle(cornerRadius: 9)
        switch card.item {
        case .station(let station):
            stationCard(station, frame: frame, emphasis: emphasis)
        case .path(let entry, let unknown) where unknown > 0:
            let active = emphasis == .relay
            let label = unknown == 1 ? "Unknown relay" : "\(unknown) unknown relays"
            HStack(spacing: 4) {
                if frame.width > 145 { Image(systemName: "questionmark.circle") }
                Text(label).lineLimit(2).multilineTextAlignment(.center)
            }
            .font(.system(size: 13, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? Color.white : Color.pale)
            .frame(width: frame.width, height: frame.height)
            .background(active ? pathColor.opacity(0.10) : .clear, in: shape)
            .overlay(shape.strokeBorder(active ? pathColor : Color.pale,
                                        style: StrokeStyle(lineWidth: active ? 2.5 : 1, dash: active ? [7, 5] : [4, 4])))
            .accessibilityElement(children: .ignore).accessibilityLabel("\(label) for \(labelFor(entry.identity))")
        case .path(let entry, _):
            observationButton(entry) { selected in
                VStack(spacing: 3) {
                    name(entry.identity)
                    if !compact {
                        Text("Last hop · " + (signalText(entry) ?? "—"))
                            .foregroundStyle(tint(entry.medium)).font(.system(size: 12))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .padding(.horizontal, 5)
                .frame(width: frame.width, height: frame.height)
                .background(selected ? Color.coral.opacity(0.18) : .clear, in: shape)
                .background(Color.navy, in: shape)
                .overlay(shape.strokeBorder(selected ? Color.coral : Color.border, lineWidth: selected ? 2.5 : 1))
                .contentShape(shape)
            }
        }
    }

    /// Show a single identity with an independent selection target for each directly heard medium.
    private func stationCard(_ station: NeighbourDiagram.Station, frame: CGRect,
                             emphasis: NeighbourDiagram.Emphasis) -> some View {
        let mixed = station.links.count > 1
        let selected = emphasis == .origin
        let relay = emphasis == .relay
        let shape = RoundedRectangle(cornerRadius: 9)
        let border = mixed ? Color.ice : tint(station.links[0].medium)
        let outline = selected ? Color.coral : relay ? pathColor : border
        return VStack(spacing: 0) {
            if mixed { name(station.id).padding(.horizontal, 6).frame(height: 22) }
            ForEach(station.links) { link in
                let muted = relay && link.medium != selection?.medium
                if let entry = link.direct {
                    observationButton(entry, role: link.role, multipleRows: mixed) { highlighted in
                        VStack(spacing: 2) {
                            if !mixed { name(station.id) }
                            NeighbourRoleLabel(role: link.role)
                            let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" } ?? "—"
                            Text("\(link.medium) · \(strength)").monospacedDigit().foregroundStyle(tint(link.medium))
                            if let device = entry.device { deviceLabel(device) }
                        }
                        .padding(.horizontal, 5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(highlighted ? Color.coral.opacity(0.18) : .clear, in: shape)
                        .contentShape(Rectangle())
                    }
                    .opacity(muted ? mutedOpacity : 1)
                } else {
                    let detail = "Last relay, \(names[station.id] ?? "") \(station.id), \(link.medium)"
                    VStack(spacing: 4) {
                        if !mixed { name(station.id) }
                        HStack(spacing: 4) {
                            NeighbourRoleLabel(role: link.role)
                            Text("· " + link.medium).foregroundStyle(tint(link.medium))
                        }
                    }
                    .padding(.horizontal, 5).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .ignore).accessibilityLabel(detail)
                    .accessibilityHint(link.role.explanation)
                    .opacity(muted ? mutedOpacity : 1)
                }
            }
        }
        .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
        .frame(width: frame.width, height: frame.height)
        .background(relay ? pathColor.opacity(0.10) : .clear, in: shape)
        .background(Color.navy, in: shape)
        .overlay(shape.strokeBorder(outline, lineWidth: selected || relay ? 2.5 : 1))
    }

    /// Keep the full label and hash available through the observation button.
    private func name(_ identity: String) -> some View {
        Text(labelFor(identity))
            .font(.system(size: 14, weight: .semibold, design: names[identity] == nil ? .monospaced : .default))
            .lineLimit(1).truncationMode(.middle)
            .help(labelFor(identity) + " " + identity)
    }

    /// Use exactly the name supplied by the existing neighbour resolver.
    private func labelFor(_ identity: String) -> String {
        names[identity] ?? shortID(identity)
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
        .help("Device · " + device)
    }

    /// Format the most recent signal from this observation only. Bluetooth has no SNR.
    private func signalText(_ entry: NeighbourEntry) -> String? {
        let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" }
        let noise = entry.snr.first.flatMap { $0 }.map { "\($0.formatted()) dB" }
        let values = [strength, noise].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    /// Share keyboard activation and the full observation label between origin and relay cards.
    @ViewBuilder private func observationButton(
        _ entry: NeighbourEntry, role: NeighbourRole? = nil, multipleRows: Bool = false,
        @ViewBuilder label: (Bool) -> some View
    ) -> some View {
        let name = names[entry.identity] ?? "Identity"
        let hops = entry.hops == 1 ? "1 hop" : "\(entry.hops) hops"
        let source = entry.relay.map { "via relay \(names[$0] ?? "") \($0), last hop" }
            ?? (role?.rawValue ?? "Direct")
        let host = entry.device.map { device in
            "app on device " + [names[device], device].compactMap { $0 }.joined(separator: " ")
        }
        let detail = ["\(name) \(entry.identity)", hops, entry.medium, source, host,
                      signalText(entry) ?? "Signal not reported"]
            .compactMap { $0 }.joined(separator: ", ")
        let next = NeighbourDiagram.toggledSelection(entry, current: selection, multipleRows: multipleRows)
        let selected = next == nil
        let action = selected ? "Hide the observation details." : "Open neighbour details in the sidebar."
        let button = Button { selection = next } label: { label(selected) }
            .buttonStyle(.plain)
            .accessibilityLabel(detail)
            .accessibilityHint(role.map { $0.explanation + " " + action } ?? action)
            .accessibilityAddTraits(selected ? .isSelected : [])
        if role == nil { button.help(detail) } else { button }
    }

    /// Keep both ends visible in small marks. The full label is available on focus and hover.
    private func shortID(_ id: String) -> String {
        String(id.prefix(5)) + "…" + String(id.suffix(4))
    }
}

extension NeighbourDiagram.Layout {
    /// Resolve alternate paths to the direct station, skipping inferred hops.
    func card(for selection: NeighbourEntry) -> NeighbourDiagram.Card? {
        for tier in tiers {
            for card in tier.cards {
                switch card.item {
                case .station(let station) where station.hasDirect && station.id == selection.identity: return card
                case .path(let entry, 0) where entry.id == selection.id: return card
                default: continue
                }
            }
        }
        return nil
    }

    /// Centre the selected station or measured origin in the part of the graph outside the inspector.
    func anchor(for selection: NeighbourEntry?, scale: CGFloat, viewport: CGSize) -> UnitPoint {
        guard let selection, let card = card(for: selection) else { return .center }
        return UnitPoint(
            x: fraction(card.frame.midX * scale, total: width * scale, visible: viewport.width),
            y: fraction(card.frame.midY * scale, total: height * scale, visible: viewport.height))
    }

    /// Convert a canvas coordinate into a scroll offset, clamped to the available travel.
    private func fraction(_ centre: CGFloat, total: CGFloat, visible: CGFloat) -> CGFloat {
        guard total > visible else { return 0.5 }
        return max(0, min(1, (centre - visible / 2) / (total - visible)))
    }
}

/// Bring a partially visible card into the outer telemetry scroll view without moving a visible card.
private struct RevealNeighbourCard: NSViewRepresentable {
    /// Scroll once after AppKit has placed the marker in the document view.
    func makeNSView(context: Context) -> NSView {
        let marker = NSView()
        DispatchQueue.main.async { [weak marker] in
            guard let marker, marker.window != nil else { return }
            marker.scrollToVisible(marker.bounds.insetBy(dx: 0, dy: -6))
        }
        return marker
    }

    /// The view is recreated when the selected card moves.
    func updateNSView(_ nsView: NSView, context: Context) {}
}
