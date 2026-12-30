import Foundation

/// A radio announcement travels up one band at a time. Only its last radio link is measured.
struct NeighbourDiagram {
    struct Link: Equatable, Identifiable {
        let medium: String
        let direct: NeighbourEntry?
        let forwards: Bool
        var id: String { medium }
        var role: NeighbourRole { direct == nil ? .relay : forwards ? .both : .direct }
    }

    /// Keep a relay's own signal separate from every observation it forwarded.
    struct Station: Equatable, Identifiable {
        let id: String
        let links: [Link]
        let origins: [NeighbourEntry]
        var hasDirect: Bool { links.contains { $0.direct != nil } }
    }

    /// A named relay can also have its own direct reading. Highlight only its role in this observation.
    enum Emphasis {
        case normal, muted, origin, relay
    }

    enum Item: Identifiable {
        case station(Station)
        case path(NeighbourEntry, unknown: Int)

        var id: String {
            switch self {
            case .station(let station): station.id
            case .path(let entry, _): entry.id
            }
        }

        /// Inferred hops belong to a single observation, even when other paths share an endpoint.
        func emphasis(for selection: NeighbourEntry?) -> Emphasis {
            guard let selection else { return .normal }
            switch self {
            case .station(let station):
                if station.hasDirect && station.id == selection.identity { return .origin }
                return station.id == selection.relay ? .relay : .muted
            case .path(let entry, let unknown):
                guard entry.id == selection.id else { return .muted }
                return unknown == 0 ? .origin : .relay
            }
        }
    }

    struct Card: Identifiable {
        let item: Item
        let frame: CGRect
        var id: String { item.id }
    }

    struct Tier: Identifiable {
        let hop: Int
        let cards: [Card]
        let staggered: Bool
        let top: CGFloat
        let bottom: CGFloat
        var id: Int { hop }
        var center: CGFloat { (top + bottom) / 2 }
    }

    /// Vertical segments use the gutters. The bend is confined to the empty space between tiers.
    struct Arrow {
        let source: String
        let destination: String?
        let medium: String?
        let start: CGPoint
        let bendStart: CGPoint
        let bendEnd: CGPoint
        let end: CGPoint
        let wing: CGFloat

        // Leave room for adjacent arrowheads where many paths converge on a single relay.
        var highlightedWing: CGFloat { min(7, max(3, wing * 2)) }

        /// Earlier segments use the full reading ID. Only the matching radio carries the last hop.
        func isOnPath(_ selection: NeighbourEntry?) -> Bool {
            guard let selection else { return false }
            guard let medium else { return source == selection.id }
            return medium == selection.medium && source == (selection.relay ?? selection.identity)
        }
    }

    struct Layout {
        let width: CGFloat
        let gutter: CGFloat
        let receiver: CGRect
        let tiers: [Tier]
        let arrows: [Arrow]
        var height: CGFloat { (tiers.last?.bottom ?? receiver.maxY) + 10 }
    }

    let stations: [Station]
    let compact: Bool
    let depths: [Int]
    let minimumWidth: CGFloat

    /// Toggle the highlighted card, keeping separate paths and radio rows independently selectable.
    static func toggledSelection(_ entry: NeighbourEntry, current: NeighbourEntry?,
                                 multipleRows: Bool = false) -> NeighbourEntry? {
        guard let current, current.identity == entry.identity else { return entry }
        if entry.relay != nil { return current.id == entry.id ? nil : entry }
        // A direct card also represents alternate paths chosen from Observations.
        return multipleRows && current.medium != entry.medium ? entry : nil
    }

    /// A device hash describes an app's host. Only full identity hashes can join observations.
    init(direct: [NeighbourEntry], relayed: [NeighbourEntry], compact: Bool = false) {
        self.compact = compact
        let heard = Dictionary(grouping: direct, by: \.identity)
        let forwarded = Dictionary(grouping: relayed) { $0.relay ?? "" }
        let ids = Set(heard.keys).union(forwarded.keys)
        let groups = ids.map { id in
            let own = heard[id, default: []]
            let via = forwarded[id, default: []]
            let media = Set((own + via).map(\.medium)).sorted(by: >)
            let links = media.map { medium in
                Link(medium: medium, direct: own.first { $0.medium == medium },
                     forwards: via.contains { $0.medium == medium })
            }
            let origins = via.filter { heard[$0.identity] == nil }.sorted {
                $0.medium == $1.medium ? $0.id < $1.id : $0.medium > $1.medium
            }
            return Station(id: id, links: links, origins: origins)
        }
        stations = groups.sorted {
            $0.origins.count == $1.origins.count ? $0.id < $1.id : $0.origins.count > $1.origins.count
        }
        let paths = groups.flatMap(\.origins)
        // Skip empty distances, even if a single announcement reports 255 hops.
        depths = paths.isEmpty ? [] : Set(paths.map(\.hops)).union([2]).sorted()
        let count = max(groups.count, paths.count)
        minimumWidth = max(480, 108 + (CGFloat(count) + 1) * 58)
    }

    /// Keep the busiest relays in the lower row so their incoming arrows have the whole card width.
    private func orderedStations(staggered: Bool) -> [Station] {
        let slots = staggered ? stations.count / 2 : stations.count
        let busy = min(slots, stations.prefix { !$0.origins.isEmpty }.count)
        guard busy > 0 else { return stations }
        var result = [Station?](repeating: nil, count: stations.count)
        for index in 0..<busy {
            let slot = (2 * index + 1) * slots / (2 * busy)
            result[staggered ? 2 * slot + 1 : slot] = stations[index]
        }
        var remaining = stations.dropFirst(busy).makeIterator()
        return result.compactMap { $0 ?? remaining.next() }
    }

    /// Lay out up to two offset rows per band. Each card owns an unobstructed vertical lane.
    func layout(width requested: CGFloat) -> Layout {
        let width = max(minimumWidth, requested)
        let gutter: CGFloat = width < 800 ? 88 : 116
        let area = width - gutter - 8
        let center = gutter + area / 2
        let linkCount = stations.reduce(0) { $0 + $1.links.count }
        let hubWidth = min(area, max(204, min(area * 0.41, 600), CGFloat(linkCount) * 10 + 26))
        let hub = CGRect(x: center - hubWidth / 2, y: 6, width: hubWidth, height: compact ? 48 : 58)
        let gap: CGFloat = area < 1100 ? 22 : 32
        let singleLimit = max(1, Int((area + gap) / (compact ? 150 : 165)))
        let ordered = orderedStations(staggered: stations.count > singleLimit)
        let origins = ordered.flatMap(\.origins)
        var tiers: [Tier] = []
        var arrows: [Arrow] = []

        /// The gap under a top-row card aligns with its center, just like the gap above a lower card.
        func tier(_ hop: Int, items: [Item], height: CGFloat, after previous: CGFloat) -> Tier {
            let count = items.count
            let staggered = count > singleLimit
            let columns = staggered ? CGFloat(count + 1) / 2 : CGFloat(count)
            let pitch = min(staggered ? 208 : 246, (area + gap) / max(1, columns))
            let step = staggered ? pitch / 2 : pitch
            let clearance: CGFloat = compact ? 50 : 64
            let fan = min(138, max(clearance, CGFloat(count) * (compact ? 7 : 8)))
            let top = previous + fan
            let cards = items.enumerated().map { index, item in
                let x = center + (CGFloat(index) - CGFloat(count - 1) / 2) * step
                let y = top + (staggered && !index.isMultiple(of: 2) ? height + 16 : 0)
                let frame = CGRect(x: x - (pitch - gap) / 2, y: y, width: pitch - gap, height: height)
                return Card(item: item, frame: frame)
            }
            return Tier(hop: hop, cards: cards, staggered: staggered, top: top,
                        bottom: top + (staggered ? 2 * height + 16 : height))
        }

        guard !ordered.isEmpty else {
            return Layout(width: width, gutter: gutter, receiver: hub, tiers: [], arrows: [])
        }
        let mixed = ordered.contains { $0.links.count > 1 }
        let height: CGFloat = mixed ? 132 : compact ? 78 : 84
        let first = tier(1, items: ordered.map(Item.station), height: height, after: hub.maxY)
        tiers.append(first)
        for (station, card) in zip(ordered, first.cards) {
            for (index, link) in station.links.enumerated() {
                let offset: CGFloat = station.links.count == 1 ? 0 : (index == 0 ? -5 : 5)
                let x = card.frame.midX + offset
                let target = hub.minX + 10 + (hub.width - 20) * (CGFloat(arrows.count) + 0.5) / CGFloat(linkCount)
                arrows.append(Arrow(source: station.id, destination: nil, medium: link.medium,
                                    start: CGPoint(x: x, y: card.frame.minY),
                                    bendStart: CGPoint(x: x, y: first.top - 5),
                                    bendEnd: CGPoint(x: target, y: hub.maxY + 11),
                                    end: CGPoint(x: target, y: hub.maxY + 1), wing: 4))
            }
        }

        var prior = first
        for (index, depth) in depths.enumerated() {
            let next = index + 1 < depths.count ? depths[index + 1] : depth
            let active = origins.filter { $0.hops >= depth }
            let items = active.map { Item.path($0, unknown: $0.hops == depth ? 0 : next - depth) }
            let current = tier(depth, items: items, height: compact ? 44 : 54, after: prior.bottom)
            let targets = Dictionary(uniqueKeysWithValues: prior.cards.map { ($0.id, $0.frame) })
            let counts = Dictionary(grouping: active) { $0.relay ?? "" }.mapValues(\.count)
            var seen = [String: Int]()
            for (entry, card) in zip(active, current.cards) {
                let id = depth == 2 ? entry.relay ?? "" : entry.id
                guard let target = targets[id] else { continue }
                let count = depth == 2 ? counts[id, default: 1] : 1
                let lane = prior.staggered && target.minY == prior.top ? gap - 6 : target.width - 18
                let spacing = min(18, lane / CGFloat(count))
                let dx = (CGFloat(seen[id, default: 0]) - CGFloat(count - 1) / 2) * spacing
                seen[id, default: 0] += 1
                let x = target.midX + dx
                arrows.append(Arrow(source: entry.id, destination: id, medium: nil,
                                    start: CGPoint(x: card.frame.midX, y: card.frame.minY),
                                    bendStart: CGPoint(x: card.frame.midX, y: current.top - 5),
                                    bendEnd: CGPoint(x: x, y: prior.bottom + 11),
                                    end: CGPoint(x: x, y: target.maxY + 1), wing: min(3.5, spacing * 0.43)))
            }
            tiers.append(current)
            prior = current
        }
        return Layout(width: width, gutter: gutter, receiver: hub, tiers: tiers, arrows: arrows)
    }
}
