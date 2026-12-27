import SwiftUI

/// A branch represents one source heard directly or the last transmitting relay on one medium.
/// Identity order stays stable when an announce changes time or signal strength.
struct NeighbourDiagram {
    struct Branch {
        let entries: [NeighbourEntry]
        let frame: CGRect
        let start: CGPoint
        let end: CGPoint
    }

    let left: [[NeighbourEntry]]
    let right: [[NeighbourEntry]]
    let height: CGFloat

    /// Keep a relay's observations together and balance the height of the two sides.
    init(direct: [NeighbourEntry], relayed: [NeighbourEntry]) {
        let groups = Dictionary(grouping: relayed) { ($0.relay ?? "") + $0.medium }
        var branches = direct.map { [$0] } + groups.values.map { $0.sorted { $0.id < $1.id } }
        branches.sort {
            $0.count == $1.count ? $0[0].id < $1[0].id : $0.count > $1.count
        }
        var sides = [[[NeighbourEntry]](), [[NeighbourEntry]]()]
        var spans: [CGFloat] = [0, 0]
        for branch in branches {
            let side = spans[0] <= spans[1] ? 0 : 1
            sides[side].append(branch)
            spans[side] += Self.span(branch)
        }
        left = sides[0]
        right = sides[1]
        height = max(212, spans[0], spans[1])
    }

    /// One shared radio label and a separate selectable row for every origin.
    private static func span(_ entries: [NeighbourEntry]) -> CGFloat {
        30 + CGFloat(entries.count) * 46 + 10
    }

    /// Place all cards in disjoint columns. Lines occupy the clear gutters, pointing inward.
    func layout(width: CGFloat, scale: CGFloat) -> (receiver: CGRect, branches: [Branch]) {
        let center = CGPoint(x: width / 2, y: height * scale / 2)
        let cardWidth = min(240, width * 0.32)
        let hubWidth = min(158, width * 0.22)
        let hubHeight = max(102, CGFloat(max(left.count, right.count) + 1) * 7)
        let hub = CGRect(x: center.x - hubWidth / 2, y: center.y - hubHeight / 2, width: hubWidth, height: hubHeight)
        var branches: [Branch] = []
        for (index, side) in [left, right].enumerated() {
            let total = side.reduce(CGFloat.zero) { $0 + Self.span($1) }
            let spacing = min(48, (height - total) / CGFloat(side.count + 1))
            var y = (height - total - spacing * CGFloat(side.count - 1)) / 2
            for (row, entries) in side.enumerated() {
                let frame = CGRect(x: index == 0 ? 1 : width - cardWidth - 1, y: (y + 5) * scale,
                                   width: cardWidth, height: (Self.span(entries) - 10) * scale)
                let start = CGPoint(x: index == 0 ? frame.maxX : frame.minX, y: frame.midY)
                let fraction = CGFloat(row + 1) / CGFloat(side.count + 1)
                let end = CGPoint(x: index == 0 ? hub.minX - 3 : hub.maxX + 3,
                                  y: hub.minY + hub.height * fraction)
                branches.append(Branch(entries: entries, frame: frame, start: start, end: end))
                y += Self.span(entries) + spacing
            }
        }
        return (hub, branches)
    }
}

/// A receive-only graph. Earlier legs are unknown, so only the radio hop into the receiver is drawn.
struct NeighbourTopology: View {
    let centerName: String
    let direct: [NeighbourEntry]
    let relayed: [NeighbourEntry]
    let names: [String: String]
    @Binding var selection: NeighbourEntry?
    @Environment(\.managerSize) private var size
    @State private var zoom: CGFloat = 1

    var body: some View {
        let graph = NeighbourDiagram(direct: direct, relayed: relayed)
        let fit = min(1, max(0.4, (size.short ? 318 : size.roomy ? 468 : 390) / graph.height))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                legend("LoRa")
                legend("Bluetooth")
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
            Text("Arrows show incoming announces. Only the last radio hop is drawn and measured. Earlier hops are unknown.")
                .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
            if zoom > 1 {
                Text("Scroll to pan. Choose Fit to see the whole graph.").foregroundStyle(Color.ice)
            }
        }
        .font(.system(size: 14))
        .telemetryInset(size.short ? 12 : 16)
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
            .accessibilityLabel(medium == "LoRa" ? "LoRa, solid line" : "Bluetooth, dashed line")
    }

    /// Match the signal colors in the key and at the receiving end.
    private func tint(_ medium: String) -> Color {
        medium == "LoRa" ? TelemetryPalette.sea : TelemetryPalette.violet
    }

    /// Distinguish media independently of color.
    private func stroke(_ medium: String) -> StrokeStyle {
        StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: medium == "LoRa" ? [] : [4, 4])
    }

    /// At fit size condense tall graphs vertically. Above actual size use native two-axis scrolling.
    private func drawing(_ graph: NeighbourDiagram, width: CGFloat, fit: CGFloat) -> some View {
        let scale = min(1, fit * zoom)
        let magnification = max(1, fit * zoom)
        let layout = graph.layout(width: width, scale: scale)
        return ZStack(alignment: .topLeading) {
            ForEach(layout.branches, id: \.entries.first?.id) { branch in
                let first = branch.entries[0]
                connection(branch, medium: first.medium)
                    .accessibilityHidden(true).allowsHitTesting(false)
                VStack(spacing: 0) {
                    branchHeader(first, scale: scale)
                    ForEach(branch.entries) { entry in
                        observation(entry, scale: scale)
                    }
                }
                .frame(width: branch.frame.width, height: branch.frame.height)
                .background(Color.navy, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(TelemetryPalette.grid))
                .position(x: branch.frame.midX, y: branch.frame.midY)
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

    /// Curves enter horizontally with a single arrowhead pointing to the receiving node.
    private func connection(_ branch: NeighbourDiagram.Branch, medium: String) -> some View {
        let a = branch.start, b = branch.end
        let mid = (a.x + b.x) / 2
        let wing = b.x + (a.x < b.x ? -5 : 5)
        return ZStack {
            Path { path in
                path.move(to: a)
                path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
            }.stroke(tint(medium), style: stroke(medium))
            Path { path in
                path.move(to: CGPoint(x: wing, y: b.y - 2.5))
                path.addLine(to: b)
                path.addLine(to: CGPoint(x: wing, y: b.y + 2.5))
            }.stroke(tint(medium), lineWidth: 1.8)
        }
    }

    /// A relay and a directly heard identity can share a hash without sharing a branch.
    private func branchHeader(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(entry.medium).foregroundStyle(tint(entry.medium))
            Spacer(minLength: 0)
            if let relay = entry.relay {
                Text("Via")
                Text(names[relay] ?? shortID(relay)).truncationMode(.middle)
                    .fontDesign(.monospaced).accessibilityLabel("Relay \(names[relay] ?? "") \(relay)")
            } else if let device = entry.device {
                Text("On")
                Text(names[device] ?? shortID(device)).truncationMode(.middle)
                    .fontDesign(.monospaced).accessibilityLabel("Device \(names[device] ?? "") \(device)")
            } else {
                Text("Direct")
            }
        }
        .font(.system(size: min(13, 30 * scale - 2), weight: .medium))
        .foregroundStyle(Color.pale).lineLimit(1)
        .padding(.horizontal, 8).frame(height: 30 * scale)
        .accessibilityElement(children: .combine)
    }

    /// Select an origin and its measured leg. Never transfer one origin's signal to another.
    private func observation(_ entry: NeighbourEntry, scale: CGFloat) -> some View {
        let selected = entry.id == selection?.id
        let name = names[entry.identity]
        let hops = entry.hops == 1 ? "1 hop" : "\(entry.hops) hops"
        let strength = entry.rssi.first.flatMap { $0 }.map { "\($0.formatted()) dBm" } ?? "—"
        let noise = entry.snr.first.flatMap { $0 }.map { " · \($0.formatted()) dB" } ?? ""
        let source = entry.relay.map { "via relay \($0), last leg" }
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
                    if scale < 0.75 {
                        Text(strength).foregroundStyle(tint(entry.medium)).layoutPriority(1)
                    }
                }
                if scale >= 0.75 {
                    Text((entry.relay == nil ? "" : "Last leg ") + strength + noise)
                        .foregroundStyle(tint(entry.medium)).minimumScaleFactor(0.85)
                }
            }
            .monospacedDigit().font(.system(size: 12)).lineLimit(1)
            .padding(.horizontal, 8).frame(height: 46 * scale)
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
