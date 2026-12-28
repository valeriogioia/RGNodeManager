import SwiftUI

enum TopologyMode: String, CaseIterable {
    case radio = "Radio observations"
    case route = "Active route"
    case combined = "Combined"
}

/// Switching to List preserves the last topology choice.
struct NeighbourPresentation {
    var topology = true
    var mode: TopologyMode = .combined

    var showsRoute: Bool { topology && mode != .radio }
    var showsRadio: Bool { !topology || mode != .route }
    var combined: Bool { topology && mode == .combined }
}

/// Only the two directions of one successful exchange belong together.
struct TopologyExchange {
    struct Leg: Equatable {
        let interface: String?
        let hops: Int?

        var indirect: Bool { (hops ?? 0) > 1 }
        var label: String {
            let count = hops.map { $0 == 1 ? "1 hop" : "\($0) hops" } ?? "Hops unknown"
            return [interface, count].compactMap { $0 }.joined(separator: " · ")
        }
    }

    let sample: TelemetrySample
    let latestFailed: Bool

    /// A failed reading cannot replace or complete the last successful pair.
    init?(log: TelemetryLog, node: String) {
        guard !node.isEmpty, log.address == node,
              let reading = log.samples.last(where: { $0.failure == nil }) else { return nil }
        sample = reading
        latestFailed = log.samples.last?.failure != nil
    }

    var request: Leg? {
        guard let route = sample.requestRoute, route.available else { return nil }
        let name: String
        switch route.connection {
        case .tcp: name = route.indirect ? "First hop TCP" : "TCP"
        case .local: name = "Local instance"
        case .lora: name = "LoRa USB"
        case .reticulum: name = "Reticulum"
        case .unknown: return nil
        }
        return Leg(interface: name, hops: Int(route.hops))
    }

    var reply: Leg? {
        let hops = sample.values["50"].flatMap(UInt8.init(exactly:)).map(Int.init)
        guard sample.replyInterface != nil || hops != nil else { return nil }
        return Leg(interface: sample.replyInterface?.name, hops: hops)
    }

    var replyInterface: String {
        guard let name = reply?.interface else { return "—" }
        return name == "LAN" ? "LAN (TCP)" : name
    }
}

/// Display the Mac's observation and the node's primary reply path as independent directions.
struct ManagerRouteDiagram: View {
    let compact: Bool
    @EnvironmentObject private var model: Manager
    @Environment(\.managerSize) private var size

    var body: some View {
        let log = model.telemetryLog
        let canRead = !model.telemetrySetupKnown || model.node.allowsTelemetry(from: model.profile.identity)
        let route = TopologyExchange(log: log, node: model.node.id)
        VStack(alignment: .leading, spacing: compact ? 9 : 16) {
            HStack(spacing: 10) {
                Text(compact ? "Active route" : "Manager connection")
                    .font(.system(size: compact ? 16 : 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let route {
                    Label("Last reply \(route.sample.date.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                        .font(.system(size: 13)).foregroundStyle(Color.pale)
                }
                if compact && canRead {
                    ReadTelemetryAction(route: true, compact: true)
                }
            }
            if log.address != model.node.id || log.loading {
                Note("Opening saved readings…", "clock")
            } else {
                if !log.issue.isEmpty {
                    Note(log.issue, "exclamationmark.triangle", .amber)
                }
                if let route {
                    if route.latestFailed || Date.now.timeIntervalSince(route.sample.date) > 86_400 {
                        Note(route.latestFailed ? "The latest request failed. Showing the last successful exchange."
                             : "This route was recorded over a day ago.", "clock", .amber)
                    }
                    if route.request != nil || route.reply != nil {
                        diagram(route)
                    }
                    if !compact { details(route) }
                    if route.request == nil && route.reply == nil {
                        Note(canRead ? "This reading has no route details. Refresh the route to check again."
                             : "This reading has no route details.")
                    } else if route.request == nil {
                        Note(canRead ? "This reading has no outgoing path. Refresh the route to check it from this Mac."
                             : "This reading has no outgoing path.")
                    } else if route.reply == nil {
                        Note("The node did not report its reply path.")
                    } else if !compact {
                        Note("The Mac reports its outgoing path. The node reports its primary reply route. Dashed arrows indicate multiple hops or an unknown hop count.")
                    }
                } else {
                    if log.issue.isEmpty, let failure = log.samples.last?.failure {
                        Note("Last request failed. \(failure)", "exclamationmark.triangle", .amber)
                    }
                    if canRead {
                        Note("Refresh the route to see how this Mac and the node communicate. This uses one telemetry request.",
                             "arrow.left.arrow.right")
                    } else {
                        Note("No route recorded for this node.", "arrow.left.arrow.right")
                    }
                }
            }
        }.telemetryInset(compact || size.short ? 12 : 18)
    }

    /// Keep a generous center lane at minimum window width and allow long names to wrap.
    private func diagram(_ exchange: TopologyExchange) -> some View {
        HStack(spacing: 0) {
            endpoint("RGNode Manager", detail: "This Mac", symbol: "laptopcomputer")
            VStack(spacing: 16) {
                direction(exchange.request, returning: false)
                direction(exchange.reply, returning: true)
            }.frame(maxWidth: .infinity)
            endpoint(model.node.name, detail: "RGNode", symbol: "antenna.radiowaves.left.and.right")
        }
    }

    /// Preserve the endpoint's full name for focus and hover even in the condensed graph.
    private func endpoint(_ name: String, detail: String, symbol: String) -> some View {
        let width = min(compact ? 218 : 208, max(152, size.width * 0.165))
        let layout = compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 11))
        return layout {
            Image(systemName: symbol).font(.system(size: compact ? 20 : 32)).foregroundStyle(Color.ice)
            VStack(alignment: compact ? .leading : .center, spacing: 4) {
                Text(name).font(.system(size: compact ? 14 : 16, weight: .semibold)).lineLimit(2)
                    .multilineTextAlignment(compact ? .leading : .center).truncationMode(.middle).minimumScaleFactor(0.85)
                Text(detail).font(.system(size: 13)).foregroundStyle(Color.pale)
            }
        }
        .padding(.horizontal, 8).frame(width: width, height: compact ? 76 : (size.short ? 115 : 142))
        .background(Color.navy, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ice))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(name), \(detail)").help(name)
    }

    /// Never draw a path for a direction with no data. Multiple hops are shown as a dashed span.
    private func direction(_ leg: TopologyExchange.Leg?, returning: Bool) -> some View {
        let title = returning ? "Reply" : "Request"
        let detail = leg?.label ?? "Unavailable"
        let arrow = Image(systemName: returning ? "arrow.left" : "arrow.right")
        return VStack(spacing: 4) {
            if returning, let leg { path(leg, returning: true) }
            HStack(spacing: 5) {
                Text(title).fontWeight(.medium)
                if leg != nil { arrow }
                Text(detail).foregroundStyle(Color.pale)
            }.font(.system(size: compact ? 13 : 14)).lineLimit(2).minimumScaleFactor(0.85)
                .multilineTextAlignment(.center).padding(.horizontal, 5)
            if !returning, let leg { path(leg, returning: false) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(detail)
    }

    /// Point the arrow toward the receiving endpoint independently of the current text direction.
    private func path(_ leg: TopologyExchange.Leg, returning: Bool) -> some View {
        GeometryReader { area in
            let end = area.size.width
            let color: Color = returning ? TelemetryPalette.sea : .ice
            Path { p in
                p.move(to: CGPoint(x: 0, y: 4))
                p.addLine(to: CGPoint(x: end - 6, y: 4))
            }.stroke(color, style: StrokeStyle(lineWidth: 2, dash: leg.indirect || leg.hops == nil ? [5, 4] : []))
            Path { p in
                p.move(to: CGPoint(x: end - 9, y: 0))
                p.addLine(to: CGPoint(x: end, y: 4))
                p.addLine(to: CGPoint(x: end - 9, y: 8))
                p.closeSubpath()
            }.fill(color)
        }.frame(height: 8).scaleEffect(x: returning ? -1 : 1, y: 1).accessibilityHidden(true)
    }

    /// The next-hop prefix belongs to the reply. Never turn a prefix into a named relay.
    private func details(_ route: TopologyExchange) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Line()
            Text("Last telemetry reply").font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                RouteField("Interface", route.replyInterface)
                RailLine()
                RouteField("Hops", route.sample.metricText("50"))
                RailLine()
                RouteField("Next hop", route.sample.replyNextHopText, monospace: true)
                RailLine()
                RouteField("Received", route.sample.date.formatted(date: .omitted, time: .shortened))
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
