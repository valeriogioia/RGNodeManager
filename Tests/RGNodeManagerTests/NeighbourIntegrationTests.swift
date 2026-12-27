import CryptoKit
import Foundation
import Testing
@testable import RGNodeManager

/// Keep the board switch in the normal three-byte settings transaction, independent of permissions.
@Test @MainActor func neighbourSwitchAndReview() throws {
    let identity = try UpdaterIdentity()
    let m = Manager(file: nil, loadIdentity: { identity }, storeIdentity: { _ in })
    m.profile.identity = identity.address
    m.profile.nodes = [Device(id: try UpdaterIdentity().address)]
    let field = "telemetry_neighbours"
    let settings = ["telemetry": "Enabled", "requester1": String(repeating: "b", count: 32),
                    "requester2": "", "requester3": "", "requester4": ""]
    m.merge(EngineReply(id: "read", event: "done", values: settings, unsupported: [field]))
    m.edit(field, "Enabled")
    #expect(m.changes.isEmpty && m.telemetrySetupKnown && m.neighbourBlock != nil)
    #expect(m.received.contains(field) && m.unsupported.contains(field))
    let hash = String(repeating: "c", count: 32)
    m.merge(EngineReply(id: "new", event: "done", values: [field: "Disabled"], nodeIdentity: hash))
    #expect(m.node.nodeIdentity == hash && m.node.id != hash)
    m.edit(field, "Enabled")
    #expect(m.changes == [field: "Enabled"] && m.totalBytes == 3 && m.readyToSend)
    #expect(m.node.settings["requester1"] == settings["requester1"])
    #expect(!m.node.allowsTelemetry(from: identity.address))
    m.edit("telemetry", "Disabled")
    #expect(!m.readyToSend)
    m.edit("telemetry", "Enabled")
    m.merge(EngineReply(id: "confirmed", event: "done", values: [field: "Enabled"]))
    #expect(m.node.settings[field] == "Enabled")
}

/// Searching a relay or device and sorting missing RSSI must not merge distinct observations.
@Test func neighbourFilters() {
    let a = String(repeating: "a", count: 32)
    let b = String(repeating: "b", count: 32)
    let c = String(repeating: "c", count: 32)
    let direct = NeighbourEntry(identity: a, medium: "Bluetooth", relay: nil, device: c, hops: 1,
                                rssi: [nil,nil,nil,nil], snr: [nil,nil,nil,nil], samples: 9, first: 1, last: 10)
    let far = NeighbourEntry(identity: a, medium: "LoRa", relay: b, device: nil, hops: 3,
                             rssi: [-98,-96,-101,-85], snr: [-1.25,0,-2.5,2], samples: 3, first: 2, last: 15)
    let rows = [direct, far]
    #expect(NeighbourFilter(search: "HILL").apply(rows, names: [b: "Hill"]) == [far])
    #expect(NeighbourFilter(search: "CCc").apply(rows, names: [:]) == [direct])
    #expect(NeighbourFilter(medium: "LoRa").apply(rows, names: [:]) == [far])
    for order in NeighbourOrder.allCases {
        let first = NeighbourFilter(order: order).apply(rows, names: [:]).first
        #expect(first == (order == .samples || order == .hops ? direct : far))
    }
    #expect(direct.signal(0, ratio: true) == "—")
}

/// A retry needs identical signed bytes even when CryptoKit chooses a different signature each time.
@Test func firmwareSignatureRecovery() throws {
    let signer = Curve25519.Signing.PrivateKey()
    let other = Curve25519.Signing.PrivateKey()
    let bytes = Data("synthetic manifest".utf8)
    let signature = try FirmwarePlan.resumeSignature(for: bytes, key: signer, cached: nil)
    var profile = Profile()
    profile.nodes = [Device(id: String(repeating: "e", count: 32), firmwareSignature: signature)]
    let restored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
    let resumed = try FirmwarePlan.resumeSignature(for: bytes, key: signer, cached: restored.nodes[0].firmwareSignature)
    #expect(resumed == signature)
    let rotated = try FirmwarePlan.resumeSignature(for: bytes, key: other, cached: signature)
    #expect(rotated != signature && other.publicKey.isValidSignature(rotated, for: bytes))
    let changed = try FirmwarePlan.resumeSignature(for: bytes + Data([1]), key: signer, cached: signature)
    #expect(changed != signature && signer.publicKey.isValidSignature(changed, for: bytes + Data([1])))
    let repaired = try FirmwarePlan.resumeSignature(for: bytes, key: signer, cached: Data(count: 12))
    #expect(signer.publicKey.isValidSignature(repaired, for: bytes))
}

/// Replacement must never include a trial, build, ready, idle or malformed transaction.
@Test func firmwarePausedIdentity() {
    for state in 0...10 {
        var info = FirmwareInfo(board: "heltec_v4", imageSize: 4096, imageHash: "0011223344556677",
                                sequence: 4, state: state, route: FirmwareRoute(hops: 1, connection: .tcp),
                                updateID: "dfad0012")
        #expect(info.pausedID == ([1, 3].contains(state) ? "dfad0012" : nil))
        info.updateID = "........"
        #expect(info.pausedID == nil)
    }
}
