import Foundation
import Testing

@testable import RGNodeManager

/// Use only deterministic synthetic identities. Repeated origins can name different relays.
private func graphEntry(_ index: Int, relay: Int? = nil, medium: String = "LoRa") -> NeighbourEntry {
    NeighbourEntry(identity: String(format: "%032x", index + 1), medium: medium,
                   relay: relay.map { String(format: "%032x", $0 + 1) }, device: nil,
                   hops: relay == nil ? 1 : 4, rssi: [-96, -95, -97, -94], snr: [nil, nil, nil, nil],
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
    let groups = graph.left + graph.right
    #expect(groups.count == 5)
    #expect(groups.contains([throughOne, sameRelay]))
    #expect(groups.contains([otherMedium]))
    #expect(groups.contains([otherRelay]))
    #expect(groups.contains([source]))
    #expect(groups.contains([bluetooth]))
    let reordered = NeighbourDiagram(direct: Array(direct.reversed()), relayed: Array(relayed.reversed()))
    #expect(graph.left == reordered.left)
    #expect(graph.right == reordered.right)
}

/// The receiver and all observation cards must remain visible and disjoint, even with 32 origins on one relay.
@Test func topologyFramesStaySeparated() {
    let direct = (0..<16).map { graphEntry($0) }
    for relayCount in [1, 2, 3, 5, 16, 32] {
        let relayed = (0..<32).map { graphEntry($0 + 16, relay: 60 + $0 % relayCount) }
        let graph = NeighbourDiagram(direct: direct, relayed: relayed)
        for width in [CGFloat(544), 732, 876] {
            for scale in [CGFloat(0.4), 0.75, 1] {
                let (hub, branches) = graph.layout(width: width, scale: scale)
                let bounds = CGRect(x: 0, y: 0, width: width, height: graph.height * scale)
                #expect(bounds.contains(hub))
                #expect(hub.midX == bounds.midX)
                #expect(abs(hub.midY - bounds.midY) < 0.001)
                #expect(branches.count == 16 + relayCount)
                #expect(branches.flatMap(\.entries).count == 48)
                let frames = branches.map(\.frame)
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
    #expect(partial.branches.first?.entries == [entry])
    #expect(partial.receiver == empty.receiver)
}
