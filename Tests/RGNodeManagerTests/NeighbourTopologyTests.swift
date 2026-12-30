import Foundation
import Testing

@testable import RGNodeManager

/// Use only deterministic synthetic identities. Repeated origins can name different relays.
private func graphEntry(_ index: Int, relay: Int? = nil, medium: String = "LoRa",
                        hops: Int = 4, device: Int? = nil) -> NeighbourEntry {
    NeighbourEntry(identity: String(format: "%032x", index + 1), medium: medium,
                   relay: relay.map { String(format: "%032x", $0 + 1) }, device: device.map { String(format: "%032x", $0 + 1) },
                   hops: relay == nil ? 1 : hops, rssi: [-96, -95, -97, -94], snr: [nil, nil, nil, nil],
                   samples: 1, first: 600, last: 600)
}

/// Keep the app and device separate, even when the host also announces in its own right.
@Test(arguments: [false, true]) func directAppKeepsItsOwnDeviceLine(compact: Bool) throws {
    let host = graphEntry(1)
    let app = graphEntry(2, device: 1)
    let graph = NeighbourDiagram(direct: [app, host], relayed: [], compact: compact)
    let layout = graph.layout(width: 544)
    #expect(layout.tiers.map(\.hop) == [1])
    #expect(layout.arrows.count == 2)
    #expect(layout.arrows.allSatisfy { $0.destination == nil && $0.medium == "LoRa" })
    let reading = try #require(graph.stations.first { $0.id == app.identity }?.links.first?.direct)
    #expect(reading.device == host.identity)
}

/// Only the direct card remains. Every alternate reading stays available to the inspector.
@Test func topologyKeepsAlternateReadings() throws {
    let direct = graphEntry(1, device: 7)
    let viaOne = graphEntry(1, relay: 8, hops: 2)
    let viaTwo = graphEntry(1, relay: 9, medium: "Bluetooth", hops: 3)
    let graph = NeighbourDiagram(direct: [direct], relayed: [viaOne, viaTwo])
    let inspection = NeighbourInspection(direct, direct: [direct], relayed: [viaOne, viaTwo])
    #expect(inspection.readings == [direct, viaOne, viaTwo])
    #expect(graph.stations.filter(\.hasDirect).map(\.id) == [direct.identity])
    #expect(graph.stations.flatMap(\.origins).isEmpty)
    #expect(graph.layout(width: 732).tiers.count == 1)
    let filtered = NeighbourDiagram(direct: [], relayed: [viaTwo])
    #expect(filtered.depths == [2, 3])
    #expect(filtered.stations.first?.links.first?.direct == nil)
}

/// Different identities with the same label or shortened hash must retain their own paths.
@Test func topologyUsesFullIdentities() throws {
    let direct = graphEntry(1)
    let other = graphEntry(65_537)
    let row = graphEntry(8, relay: 65_537)
    let labels = [direct.identity: "Same name", other.identity: "Same name"]
    let search = NeighbourFilter(search: "Same name")
    let graph = NeighbourDiagram(direct: search.apply([direct], names: labels),
                                  relayed: search.apply([row], names: labels))
    #expect(graph.stations.count == 2)
    #expect(graph.stations.first { $0.id == other.identity }?.hasDirect == false)
    #expect(graph.stations.first { $0.id == direct.identity }?.links.first?.direct == direct)
}

/// A station has one card across media. Arrows retain their own role, medium and signal source.
@Test func directRelaySeparatesRadioLinks() throws {
    let lora = graphEntry(1, device: 3)
    let bluetooth = graphEntry(1, medium: "Bluetooth")
    let forwarded = graphEntry(7, relay: 1, medium: "Bluetooth", hops: 2)
    for own in [[lora], [lora, bluetooth]] {
        let graph = NeighbourDiagram(direct: own, relayed: [forwarded], compact: true)
        let layout = graph.layout(width: 544)
        #expect(layout.tiers.map { $0.cards.count } == [1, 1])
        let station = try #require(graph.stations.first)
        #expect(station.links.compactMap(\.direct) == own)
        #expect(station.links.map(\.forwards) == [false, true])
        #expect(station.links[0].role == .direct)
        #expect(station.links[1].role == (own.count == 1 ? .relay : .both))
        #expect(layout.arrows.compactMap(\.medium) == ["LoRa", "Bluetooth"])
        #expect(layout.arrows.last?.destination == lora.identity)
        #expect(layout.arrows[0].end.x < layout.arrows[1].end.x)
    }
}

/// Each direct relay replaces a standalone origin, preserving all seven forwarded signals.
@Test(arguments: [false, true]) func directRelayHasOneCardAndOneLink(compact: Bool) throws {
    let source = graphEntry(40)
    let rows = (0..<7).map { graphEntry($0, relay: 40, hops: $0 < 4 ? 3 : 2) }
    let graph = NeighbourDiagram(direct: [source], relayed: rows, compact: compact)
    let layout = graph.layout(width: 732)
    #expect(graph.stations.count == 1)
    #expect(graph.stations[0].links[0].role == .both)
    #expect(graph.stations[0].links[0].direct == source)
    #expect(graph.stations[0].origins == rows)
    #expect(layout.tiers.map { $0.cards.count } == [1, 7, 4])
    #expect(layout.arrows.filter { $0.destination == nil }.count == 1)
    #expect(layout.arrows.filter { $0.destination == source.identity }.count == 7)
    #expect(layout.arrows.filter { $0.source == $0.destination }.count == 4)
    let reordered = NeighbourDiagram(direct: [source], relayed: Array(rows.reversed()), compact: compact)
    #expect(graph.stations == reordered.stations)
}

/// A direct neighbour in the lower row must always point to the receiver through a free gutter.
@Test(arguments: [true, false]) func sixteenIndependentArrows(compact: Bool) throws {
    let direct = (0..<16).map { graphEntry($0) }
    let graph = NeighbourDiagram(direct: direct, relayed: [], compact: compact)
    let layout = graph.layout(width: 1740)
    let tier = try #require(layout.tiers.first)
    #expect(tier.staggered)
    #expect(tier.cards.filter { $0.frame.minY == tier.top }.count == 8)
    #expect(Set(layout.arrows.map(\.source)) == Set(direct.map(\.identity)))
    #expect(Set(layout.arrows.map(\.end.x)).count == 16)
    for (card, arrow) in zip(tier.cards, layout.arrows) {
        #expect(arrow.source == card.id && arrow.destination == nil)
        #expect(arrow.start.x == card.frame.midX && arrow.start.y == card.frame.minY)
        #expect(arrow.end.y == layout.receiver.maxY + 1)
    }
}

/// Check the vertical parts of every arrow and the entire horizontal space containing its curve.
private func checkGeometry(_ layout: NeighbourDiagram.Layout) {
    let bounds = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
    let frames = [layout.receiver] + layout.tiers.flatMap { $0.cards.map(\.frame) }
    #expect(frames.allSatisfy { bounds.contains($0) })
    let overlap = frames.enumerated().contains { index, frame in
        frames.dropFirst(index + 1).contains { $0.intersects(frame) }
    }
    #expect(!overlap)
    let obstruction = layout.arrows.contains { arrow in
        let up = CGRect(x: arrow.start.x - 1, y: arrow.bendStart.y, width: 2, height: arrow.start.y - arrow.bendStart.y)
        let bend = CGRect(x: 0, y: arrow.bendEnd.y, width: layout.width, height: arrow.bendStart.y - arrow.bendEnd.y)
        let tip = CGRect(x: arrow.end.x - arrow.highlightedWing, y: arrow.end.y,
                         width: 2 * arrow.highlightedWing, height: arrow.bendEnd.y - arrow.end.y)
        return frames.contains { $0.intersects(up) || $0.intersects(bend) || $0.intersects(tip) }
    }
    #expect(!obstruction)
    #expect(layout.arrows.allSatisfy { $0.start.y > $0.bendStart.y && $0.bendStart.y > $0.bendEnd.y && $0.bendEnd.y > $0.end.y })
}

/// Check full tables with one busy relay, independent relays and dual-role stations at every size.
@Test(arguments: [true, false]) func topologyFramesStaySeparated(compact: Bool) {
    let direct = (0..<16).map { graphEntry($0) }
    for relayCount in [1, 2, 3, 5, 16, 32] {
        for base in [0, 60] {
            let rows = (0..<32).map { index in
                graphEntry(index + 100, relay: base + index % relayCount,
                           medium: index < 16 ? "LoRa" : "Bluetooth", hops: 2 + index % 4)
            }
            let graph = NeighbourDiagram(direct: direct, relayed: rows, compact: compact)
            #expect(Set(graph.stations.flatMap(\.origins)) == Set(rows))
            #expect(Set(graph.stations.flatMap(\.links).compactMap(\.direct)) == Set(direct))
            for width in [CGFloat(544), 732, 876, 1760, 3100] {
                let layout = graph.layout(width: width)
                #expect(layout.tiers.map(\.hop) == [1, 2, 3, 4, 5])
                #expect(layout.tiers[1].cards.count == 32)
                #expect(layout.arrows.count == graph.stations.flatMap(\.links).count + rows.reduce(0) { $0 + $1.hops - 1 })
                checkGeometry(layout)
            }
        }
    }
}

/// Partial snapshots never create a direct measurement or invent an identity for a missing hop.
@Test func topologyPartialTables() {
    let empty = NeighbourDiagram(direct: [], relayed: []).layout(width: 544)
    #expect(empty.tiers.isEmpty && empty.arrows.isEmpty)
    let entry = graphEntry(2, relay: 9)
    let partial = NeighbourDiagram(direct: [], relayed: [entry])
    #expect(partial.stations.first?.links.first?.direct == nil)
    #expect(partial.stations.first?.origins == [entry])
    #expect(partial.layout(width: 544).receiver == empty.receiver)
}

/// Retain exact origin distances and compress missing levels without sharing anonymous relays.
@Test func topologyBoundsUnknownHops() throws {
    let rows = [2, 3, 6, 255].map { graphEntry($0, relay: 99, hops: $0) }
    let layout = NeighbourDiagram(direct: [], relayed: rows).layout(width: 732)
    #expect(layout.tiers.map(\.hop) == [1, 2, 3, 6, 255])
    for entry in rows {
        let boxes = layout.tiers.flatMap(\.cards).compactMap { card -> Int? in
            if case .path(let row, let count) = card.item, entry == row { return count }
            return nil
        }
        #expect(boxes.last == 0)
        #expect(boxes.reduce(0, +) == entry.hops - 2)
    }
    checkGeometry(layout)
}

/// A repeated origin can reach different last relays. Its path and signal belong to that observation only.
@Test func topologyPreservesObservedBranches() {
    let source = graphEntry(1)
    let rows = [graphEntry(2, relay: 1), graphEntry(2, relay: 9),
                graphEntry(2, relay: 1, medium: "Bluetooth", hops: 3)]
    let graph = NeighbourDiagram(direct: [source], relayed: rows)
    #expect(graph.stations.count == 2)
    #expect(NeighbourInspection(source, direct: [source], relayed: rows).readings == [source])
    let layout = graph.layout(width: 732)
    for row in rows {
        let edges = layout.arrows.filter { $0.source == row.id }
        #expect(edges.first?.destination == row.relay)
        #expect(edges.dropFirst().allSatisfy { $0.destination == row.id })
        #expect(graph.stations.first { $0.id == row.relay }?.origins.contains(row) == true)
    }
}

/// Changing the window width or filtering out a neighbour must never strand a second-row arrow.
@Test func topologyOddCountsAndResize() {
    for count in 1...16 {
        let direct = (0..<count).map { graphEntry($0) }
        let rows = (0..<count).map { graphEntry($0 + 100, relay: $0, hops: 3) }
        let graph = NeighbourDiagram(direct: direct, relayed: rows)
        for width in [CGFloat(544), 787, 1094, 1760, 2900] {
            let layout = graph.layout(width: width)
            checkGeometry(layout)
            #expect(layout.arrows.count == 3 * count)
            let endpoints = layout.arrows.filter { $0.destination == nil }.map(\.end.x)
            #expect(endpoints == endpoints.sorted())
            #expect(Set(endpoints).count == count)
        }
    }
}

/// Activate a neighbour twice to dismiss its details, including after inspecting an alternate path.
@Test func topologyTogglesSelectedCard() {
    let direct = graphEntry(1, device: 2)
    let viaOne = graphEntry(1, relay: 8)
    let viaTwo = graphEntry(1, relay: 9)
    for entry in [direct, viaOne] {
        let first = NeighbourDiagram.toggledSelection(entry, current: nil)
        #expect(first == entry)
        #expect(NeighbourDiagram.toggledSelection(entry, current: first) == nil)
    }
    #expect(NeighbourDiagram.toggledSelection(direct, current: viaOne) == nil)
    #expect(NeighbourDiagram.toggledSelection(viaTwo, current: viaOne) == viaTwo)
    #expect(NeighbourDiagram.toggledSelection(direct, current: graphEntry(3, device: 2)) == direct)
}

/// Moving to the other radio row selects that reading instead of closing the inspector.
@Test func topologyTogglesEachMediumSeparately() {
    let lora = graphEntry(1)
    let bluetooth = graphEntry(1, medium: "Bluetooth")
    let next = NeighbourDiagram.toggledSelection(bluetooth, current: lora, multipleRows: true)
    #expect(next == bluetooth)
    #expect(NeighbourDiagram.toggledSelection(bluetooth, current: next, multipleRows: true) == nil)
    #expect(NeighbourDiagram.toggledSelection(lora, current: next, multipleRows: true) == lora)
}

/// The explanation must stay above the pointer even at the edges of a zoomed graph.
@Test @MainActor func neighbourRoleTipPosition() {
    for width: CGFloat in [250, 544, 940, 1120, 1440] {
        for x in [0, width / 2, width] {
            let frame = NeighbourRoleTip.frame(above: CGPoint(x: x, y: 170), width: width)
            #expect(frame.minX >= 8)
            #expect(frame.maxX <= width - 8)
            #expect(frame.maxY == 136)
            if x == width / 2 { #expect(frame.midX == x) }
        }
    }
}

/// The inspector docks only if the existing header and topology controls have enough space.
@Test func neighbourSidebarWorkspace() {
    for width: CGFloat in [940, 1120, 1280, 1440, 1700] {
        let size = CGSize(width: width, height: 860)
        let workspace = width - size.railWidth - 1
        let layout = NeighbourSidebarLayout(workspace: workspace)
        #expect(layout.overlay == (width < 1440))
        #expect((320...380).contains(layout.width))
        #expect(workspace - layout.width >= (layout.overlay ? 330 : 680))
    }
}

/// Each alternate path uses its own signal and the role of the selected radio, even on a shared device.
@Test func neighbourSidebarReadings() {
    let own = graphEntry(1, device: 2)
    let other = graphEntry(2)
    let via = graphEntry(1, relay: 8, hops: 2)
    let bluetooth = graphEntry(1, medium: "Bluetooth")
    let forwarded = graphEntry(4, relay: 1)
    var details = NeighbourInspection(own, direct: [own, bluetooth, other], relayed: [via, forwarded])
    #expect(details.readings == [own, bluetooth, via])
    #expect(details.directRole == .both)
    details.entry = bluetooth
    #expect(details.directRole == .direct)
    #expect(details.device == nil)
    details.entry = via
    #expect(details.device == own.device)
    #expect(NeighbourDiagram(direct: [own], relayed: [via]).layout(width: 720).card(for: via)?.id == own.identity)
    #expect(details.entry.descriptionLine == "LoRa · 2 hops · 1 sample")
    let filtered = NeighbourInspection(via, direct: [], relayed: [via])
    #expect(filtered.readings == [via])
    // A relay without a direct reading can also be the origin of a separate observation.
    let layout = NeighbourDiagram(direct: [], relayed: [via, forwarded]).layout(width: 720)
    #expect(layout.card(for: via)?.id == via.id)
    #expect(filtered.device == nil)
}

/// A compact overlay can cover the rightmost card. Keep the actual observation within the visible canvas.
@Test func neighbourSidebarRevealsSelectedCard() throws {
    let direct = (0..<4).map { graphEntry($0) }
    let distant = graphEntry(5, relay: 2, hops: 5)
    let graph = NeighbourDiagram(direct: direct, relayed: [distant])
    let layout = graph.layout(width: 720)
    let view = CGSize(width: 305, height: 240)
    for entry in direct + [distant] {
        let anchor = layout.anchor(for: entry, scale: 1, viewport: view)
        let id = entry.relay == nil ? entry.identity : entry.id
        let card = try #require(layout.card(for: entry))
        #expect(card.id == id)
        let visible = CGRect(x: (layout.width - view.width) * anchor.x,
                             y: (layout.height - view.height) * anchor.y, width: view.width, height: view.height)
        #expect(visible.contains(card.frame))
    }
}

/// A busy last relay must light only the chosen branch, including every inferred group.
@Test(arguments: [true, false]) func topologySelectedPath(compact: Bool) {
    let source = graphEntry(1, relay: 8, hops: 5)
    let other = graphEntry(1, relay: 9, hops: 3)
    let sibling = graphEntry(2, relay: 8, hops: 4)
    let relay = graphEntry(8)
    let graph = NeighbourDiagram(direct: [relay], relayed: [source, other, sibling], compact: compact)
    let layout = graph.layout(width: 732)
    let cards = layout.tiers.flatMap(\.cards)
    #expect(cards.allSatisfy { $0.item.emphasis(for: nil) == .normal })
    #expect(layout.arrows.allSatisfy { !$0.isOnPath(nil) })
    let path = layout.arrows.filter { $0.isOnPath(source) }
    #expect(path.count == source.hops)
    #expect(path.filter { $0.medium != nil }.map(\.source) == [relay.identity])
    #expect(path.filter { $0.medium == nil }.allSatisfy { $0.source == source.id })
    #expect(cards.filter { $0.item.emphasis(for: source) == .origin }.map(\.id) == [source.id])
    #expect(cards.filter { $0.item.emphasis(for: source) == .relay }.map(\.id)
            == [relay.identity, source.id, source.id, source.id])
    #expect(cards.filter { $0.item.emphasis(for: relay) != .muted }.map(\.id) == [relay.identity])
    #expect(layout.arrows.filter { $0.isOnPath(relay) }.count == 1)
    #expect(cards.filter { $0.item.emphasis(for: other) == .relay }.map(\.id) == [graphEntry(9).identity, other.id])
}

/// The same identity can use multiple media through one relay, including an alternate sidebar reading.
@Test func topologySelectedRadio() {
    let direct = graphEntry(1)
    let loRa = graphEntry(1, relay: 2, hops: 2)
    let bluetooth = graphEntry(1, relay: 2, medium: "Bluetooth", hops: 2)
    for own in [[direct], []] {
        let graph = NeighbourDiagram(direct: own, relayed: [loRa, bluetooth])
        let layout = graph.layout(width: 544)
        for reading in [loRa, bluetooth] {
            let path = layout.arrows.filter { $0.isOnPath(reading) }
            #expect(path.compactMap(\.medium) == [reading.medium])
            #expect(path.filter { $0.medium == nil }.map(\.source) == (own.isEmpty ? [reading.id] : []))
            let cards = layout.tiers.flatMap(\.cards)
            #expect(cards.filter { $0.item.emphasis(for: reading) == .origin }.map(\.id)
                    == [own.isEmpty ? reading.id : direct.identity])
            #expect(cards.filter { $0.item.emphasis(for: reading) == .relay }.map(\.id) == [graphEntry(2).identity])
        }
    }
}

/// A partial table can jump straight to 255 hops. One dashed group represents the missing stations.
@Test func topologySelectedSparsePath() {
    let source = graphEntry(1, relay: 8, hops: 255)
    let layout = NeighbourDiagram(direct: [], relayed: [source]).layout(width: 544)
    let cards = layout.tiers.flatMap(\.cards)
    #expect(cards.map { $0.item.emphasis(for: source) } == [.relay, .relay, .origin])
    #expect(layout.arrows.allSatisfy { $0.isOnPath(source) })
}
