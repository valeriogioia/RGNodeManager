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

/// Hearing the host separately does not turn an app into a relayed observation.
@Test(arguments: [false, true]) func directAppKeepsItsOwnDeviceLine(compact: Bool) throws {
    let host = graphEntry(1)
    let app = graphEntry(2, device: 1)
    let graph = NeighbourDiagram(direct: [app, host], relayed: [], compact: compact)
    for scale in [NeighbourDiagram.minimumScale, 1] {
        let branches = graph.layout(width: 544, scale: scale).branches
        #expect(branches.count == 2)
        #expect(branches.allSatisfy { $0.relayFrame == nil && $0.links.count == 1 })
        let program = try #require(branches.first { $0.first == app }?.origins.first)
        let radio = try #require(branches.first { $0.first == host }?.origins.first)
        #expect(program.entry.device == radio.entry.identity)
        #expect(program.unknownFrame == nil && program.target == nil)
        #expect(program.frame.height >= radio.frame.height + 15)
        #expect(!program.frame.intersects(radio.frame))
    }
}

/// A relay is a group with its own last-leg medium. Drawing it creates no direct observation.
@Test func topologyPreservesObservedBranches() {
    let source = graphEntry(1)
    let bluetooth = graphEntry(1, medium: "Bluetooth")
    let throughOne = graphEntry(2, relay: 1)
    let sameRelay = graphEntry(3, relay: 1)
    let otherMedium = graphEntry(2, relay: 1, medium: "Bluetooth")
    let otherRelay = graphEntry(2, relay: 12)
    let direct = [source, bluetooth]
    let relayed = [throughOne, sameRelay, otherMedium, otherRelay]
    let graph = NeighbourDiagram(direct: direct, relayed: relayed)
    let branches = graph.layout(width: 732, scale: 1).branches
    #expect(branches.count == 2)
    let shared = branches.first { $0.first.relay == source.identity }
    #expect(shared?.origins.map(\.entry) == [throughOne, sameRelay, otherMedium])
    #expect(shared?.links.compactMap(\.direct) == [source, bluetooth])
    #expect(shared?.links.allSatisfy(\.forwards) == true)
    #expect(branches.contains { $0.first == otherRelay && $0.links.first?.direct == nil })
    let reordered = NeighbourDiagram(direct: Array(direct.reversed()), relayed: Array(relayed.reversed()))
    #expect(graph.groups == reordered.groups)
}

/// One directly heard relay replaces its standalone origin, preserving all seven forwarded signals.
@Test(arguments: [false, true]) func directRelayHasOneCardAndOneLink(compact: Bool) throws {
    let source = graphEntry(40)
    let rows = (0..<7).map { graphEntry($0, relay: 40, hops: $0 < 4 ? 3 : 2) }
    let snapshot = [source] + rows
    let graph = NeighbourDiagram(direct: [source], relayed: rows, compact: compact)
    let layout = graph.layout(width: 732, scale: 0.82)
    #expect(layout.branches.count == 1)
    let branch = try #require(layout.branches.first)
    let relay = try #require(branch.relayFrame)
    #expect(branch.origins.map(\.entry) == rows)
    #expect(branch.origins.compactMap(\.unknownFrame).count == 4)
    #expect(branch.links.count == 1)
    let link = try #require(branch.links.first)
    #expect(link.direct == source && link.forwards)
    #expect(link.start.x == relay.maxX && link.end.x < layout.receiver.minX)
    #expect(Set(branch.origins.map(\.entry) + branch.links.compactMap(\.direct)) == Set(snapshot))
}

/// Two media share a name and a card, but each arrow retains its own role and signal source.
@Test func directRelaySeparatesRadioLinks() throws {
    let direct = graphEntry(1, device: 2)
    let forwarded = graphEntry(7, relay: 1, medium: "Bluetooth")
    let mixed = NeighbourDiagram(direct: [direct], relayed: [forwarded], compact: true)
    let layout = mixed.layout(width: 544, scale: 0.55)
    #expect(layout.branches.count == 1)
    let branch = try #require(layout.branches.first)
    let frame = try #require(branch.relayFrame)
    let lora = try #require(branch.links.first { $0.medium == "LoRa" })
    let bluetooth = try #require(branch.links.first { $0.medium == "Bluetooth" })
    #expect(lora.direct == direct && !lora.forwards)
    #expect(bluetooth.direct == nil && bluetooth.forwards)
    #expect(abs(bluetooth.start.y - lora.start.y - lora.rowHeight) < 0.001)
    #expect(lora.start.y < bluetooth.start.y && lora.end.y < bluetooth.end.y)
    #expect(lora.start.y > frame.minY && bluetooth.start.y < frame.maxY)
    #expect(branch.origins.first?.target?.y == bluetooth.start.y)
    let filtered = NeighbourDiagram(direct: [direct], relayed: []).layout(width: 544, scale: 1)
    #expect(filtered.branches.first?.relayFrame == nil)
    #expect(filtered.branches.first?.origins.first?.entry == direct)
}

/// A shortened ID or a shared display name cannot associate a direct signal with a different relay.
@Test func topologyUsesFullIdentities() throws {
    let direct = graphEntry(1)
    let other = graphEntry(65_537)
    let row = graphEntry(8, relay: 65_537)
    let labels = [direct.identity: "Same name", other.identity: "Same name"]
    let search = NeighbourFilter(search: "Same name")
    let graph = NeighbourDiagram(direct: search.apply([direct], names: labels),
                                  relayed: search.apply([row], names: labels))
    let layout = graph.layout(width: 732, scale: 1)
    #expect(layout.branches.count == 2)
    let relay = try #require(layout.branches.first { $0.relayFrame != nil })
    #expect(relay.links.first?.direct == nil)
    #expect(layout.branches.contains { $0.first == direct })
}

/// The receiver and all observation cards must remain visible and disjoint, even with 32 origins on one relay.
@Test(arguments: [false, true]) func topologyFramesStaySeparated(compact: Bool) {
    let direct = (0..<16).map { graphEntry($0) }
    for relayCount in [1, 2, 3, 5, 16, 32] {
        let relayed = (0..<32).map { graphEntry($0 + 16, relay: 60 + $0 % relayCount) }
        let graph = NeighbourDiagram(direct: direct, relayed: relayed, compact: compact)
        for width in [CGFloat(544), 732, 876] {
            for scale in [CGFloat(0.4), 0.75, 1] {
                let (hub, branches) = graph.layout(width: width, scale: scale)
                let bounds = CGRect(x: 0, y: 0, width: width, height: graph.height * scale)
                #expect(bounds.contains(hub))
                #expect(hub.maxX == bounds.maxX - 1)
                #expect(abs(hub.midY - bounds.midY) < 0.001)
                #expect(branches.count == 16 + relayCount)
                #expect(branches.flatMap(\.origins).count == 48)
                let origins = branches.flatMap(\.origins)
                let frames = origins.map(\.frame) + origins.compactMap(\.unknownFrame) + branches.compactMap(\.relayFrame)
                #expect(branches.compactMap(\.relayFrame).count == relayCount)
                #expect(frames.allSatisfy { bounds.contains($0) && !hub.intersects($0) })
                let overlap = frames.enumerated().contains { index, frame in
                    frames.dropFirst(index + 1).contains { $0.intersects(frame) }
                }
                #expect(!overlap)
                #expect(branches.flatMap(\.links).allSatisfy { abs($0.start.x - hub.midX) > abs($0.end.x - hub.midX) })
            }
        }
    }
}

/// Every direct row remains selectable when all 16 identities also relay on both media.
@Test(arguments: [false, true]) func dualRoleCardsPreserveFullTables(compact: Bool) throws {
    let direct = (0..<16).map { graphEntry($0) }
    let relayed = (0..<32).map { graphEntry($0 + 100, relay: $0 % 16, medium: $0 < 16 ? "LoRa" : "Bluetooth") }
    let graph = NeighbourDiagram(direct: direct, relayed: relayed, compact: compact)
    for scale in [CGFloat(0.55), 1] {
        let layout = graph.layout(width: 544, scale: scale)
        let bounds = CGRect(x: 0, y: 0, width: 544, height: graph.height * scale)
        let branches = layout.branches
        #expect(branches.count == 16)
        #expect(branches.flatMap(\.links).count == 32)
        #expect(Set(branches.flatMap(\.links).compactMap(\.direct)) == Set(direct))
        #expect(Set(branches.flatMap(\.origins).map(\.entry)) == Set(relayed))
        var previous: CGFloat = 0
        for branch in branches {
            let frame = try #require(branch.relayFrame)
            #expect(bounds.contains(frame) && frame.minY > previous)
            #expect(branch.links.allSatisfy { $0.start.y > frame.minY && $0.start.y < frame.maxY })
            #expect(branch.links.first?.direct?.identity == branch.first.relay)
            #expect(branch.links.last?.direct == nil)
            previous = frame.maxY
        }
    }
}

/// A missing table does not generate any paths. A single relay stays separate from the receiver.
@Test func topologyPartialTables() {
    let empty = NeighbourDiagram(direct: [], relayed: []).layout(width: 544, scale: 1)
    #expect(empty.branches.isEmpty)
    let entry = graphEntry(2, relay: 9)
    let partial = NeighbourDiagram(direct: [], relayed: [entry]).layout(width: 544, scale: 1)
    #expect(partial.branches.count == 1)
    #expect(partial.branches.first?.origins.map(\.entry) == [entry])
    #expect(partial.receiver == empty.receiver)
}

/// A long route still takes one row. The count excludes the named relay and the last radio link.
@Test func topologyBoundsUnknownHops() throws {
    let rows = [2, 3, 6, 255].map { graphEntry($0, relay: 99, hops: $0) }
    let graph = NeighbourDiagram(direct: [], relayed: rows)
    let layout = graph.layout(width: 732, scale: 1)
    let branch = try #require(layout.branches.first)
    let relay = try #require(branch.relayFrame)
    let link = try #require(branch.links.first)
    #expect(layout.branches.count == 1 && link.start.x == relay.maxX)
    #expect(link.end.x < layout.receiver.minX && link.end.x > link.start.x)
    #expect(branch.origins.map(\.unknownCount) == [253, 4, 1, 0])
    #expect(branch.origins.compactMap(\.unknownFrame).count == 3)
    for origin in branch.origins {
        let target = try #require(origin.target)
        #expect(target.x < relay.minX && target.x > origin.frame.maxX)
        #expect((origin.unknownFrame == nil) == (origin.entry.hops == 2))
    }
    let direct = NeighbourDiagram(direct: [graphEntry(0)], relayed: []).layout(width: 544, scale: 1)
    #expect(direct.branches[0].relayFrame == nil && direct.branches[0].origins[0].unknownFrame == nil)
}
