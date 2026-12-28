import Foundation
import Testing

@testable import RGNodeManager

/// Use only deterministic synthetic identities. Repeated origins can name different relays.
private func graphEntry(_ index: Int, relay: Int? = nil, medium: String = "LoRa", hops: Int = 4) -> NeighbourEntry {
    NeighbourEntry(identity: String(format: "%032x", index + 1), medium: medium,
                   relay: relay.map { String(format: "%032x", $0 + 1) }, device: nil,
                   hops: relay == nil ? 1 : hops, rssi: [-96, -95, -97, -94], snr: [nil, nil, nil, nil],
                   samples: 1, first: 600, last: 600)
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
    let groups = graph.groups
    #expect(groups.count == 5)
    #expect(groups.contains([throughOne, sameRelay]))
    #expect(groups.contains([otherMedium]))
    #expect(groups.contains([otherRelay]))
    #expect(groups.contains([source]))
    #expect(groups.contains([bluetooth]))
    let reordered = NeighbourDiagram(direct: Array(direct.reversed()), relayed: Array(relayed.reversed()))
    #expect(graph.groups == reordered.groups)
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
                #expect(branches.allSatisfy { abs($0.start.x - hub.midX) > abs($0.end.x - hub.midX) })
            }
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
    #expect(layout.branches.count == 1 && branch.start.x == relay.maxX)
    #expect(branch.end.x < layout.receiver.minX && branch.end.x > branch.start.x)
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
