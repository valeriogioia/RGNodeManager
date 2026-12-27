import Foundation
import Testing
@testable import RGNodeManager

private let epoch = 1_800_000_000.0

/// A synthetic observation with signed quarter-dB ratios and optional device identity.
private func heard(
    _ number: Int, relay: Int? = nil, bluetooth: Bool = false,
    samples: Int = 5, first: Double = epoch - 20
) -> NeighbourEntry {
    NeighbourEntry(
        identity: String(format: "%032x", number), medium: bluetooth ? "Bluetooth" : "LoRa",
        relay: relay.map { String(format: "%032x", $0) },
        device: relay == nil && bluetooth ? String(repeating: "d", count: 32) : nil,
        hops: relay == nil ? 1 : 3, rssi: [-81, -83, -89, -77],
        snr: bluetooth ? [nil, nil, nil, nil] : [-1.25, -0.5, -2.5, 0],
        samples: samples, first: first, last: epoch - 10)
}

/// Match the v2.0.11 table capacities and progressively older wire offsets.
private func tablePage(
    _ name: String, _ rows: [NeighbourEntry], total: Int? = nil, offset: Int = 0,
    time: Double = epoch, since: Double = epoch - 300, evicted: Int = 0
) -> NeighbourPage {
    NeighbourPage(table: name, total: total ?? rows.count, capacity: name == "direct" ? 16 : 32,
                  offset: offset, evicted: evicted, time: time, since: since, entries: rows)
}

/// An isolated local profile has no Keychain, network or real destinations.
@MainActor private func neighbourManager(_ directory: URL) throws -> Manager {
    let identity = try UpdaterIdentity()
    let model = Manager(file: directory.appendingPathComponent("profile.json"), loadIdentity: { identity })
    model.profile.configured = true
    model.profile.link = LinkConfig(mode: .instance)
    model.profile.nodes = try (1...2).map { _ in
        Device(id: try UpdaterIdentity().address, settings: [
            "telemetry": "Enabled", "telemetry_neighbours": "Enabled",
            "requester1": "", "requester2": identity.address, "requester3": "", "requester4": "",
        ])
    }
    model.received = Set(model.telemetrySetupFields + ["telemetry_neighbours"])
    model.page = .settings
    model.section = .telemetry
    model.phase = .ready
    return model
}

/// All table slots can be delivered in several responses without dropping rows.
@Test func neighbourFullTables() throws {
    var collection = NeighbourCollection(full: true)
    var pages = 0
    while let next = collection.pending.first {
        let direct = next.table == "direct"
        let total = direct ? 16 : 32
        let end = min(total, next.offset + (direct ? 8 : 7))
        let rows = (next.offset..<end).map { heard($0 + 1, relay: direct ? nil : 128) }
        let page = tablePage(next.table, rows, total: total, offset: next.offset, time: epoch + Double(pages * 60))
        try collection.receive(page, duration: 1)
        pages += 1
        #expect(pages <= 7)
    }
    #expect(pages == 7)
    #expect(collection.snapshot.valid && collection.snapshot.complete)
    #expect(collection.snapshot.count == 48)
    #expect(collection.snapshot.relayed?.entries.first?.hops == 3)
    let encoded = try JSONEncoder().encode(collection.snapshot)
    #expect(try JSONDecoder().decode(NeighbourSnapshot.self, from: encoded) == collection.snapshot)
}

/// Reordering replaces repeated entries but retains distinct media and relay routes.
@Test func neighbourDuplicatesAndRoutes() throws {
    var collection = NeighbourCollection(full: true)
    try collection.receive(tablePage("direct", [heard(1), heard(1, bluetooth: true)], total: 3), duration: 1)
    try collection.receive(tablePage("relayed", [heard(1, relay: 2), heard(1, relay: 3)]), duration: 1)
    try collection.receive(tablePage("direct", [heard(1, samples: 9)], total: 3, offset: 2), duration: 1)
    #expect(collection.pending.isEmpty)
    #expect(collection.snapshot.valid && !collection.snapshot.complete)
    let direct = try #require(collection.snapshot.direct)
    #expect(direct.entries.count == 2)
    let lora = try #require(direct.entries.first { $0.medium == "LoRa" })
    #expect(lora.samples == 9 && lora.rssi[0] == -81 && lora.snr[0] == -1.25)
    let bluetooth = try #require(direct.entries.first { $0.medium == "Bluetooth" })
    #expect(bluetooth.device != nil && bluetooth.snr.compactMap { $0 }.isEmpty)
    #expect(collection.snapshot.relayed?.entries.count == 2)
}

/// Saturated ages on an earlier page can exceed the 24-bit age after merging later pages.
@Test func neighbourSaturatedAges() throws {
    var collection = NeighbourCollection(full: true)
    let first = heard(1, first: epoch - 16_777_215)
    try collection.receive(tablePage("direct", [first], total: 2, since: epoch - 20_000_000), duration: 1)
    try collection.receive(tablePage("relayed", [], time: epoch + 60, since: epoch - 20_000_000), duration: 1)
    try collection.receive(
        tablePage("direct", [heard(2)], total: 2, offset: 1, time: epoch + 120, since: epoch - 20_000_000),
        duration: 1)
    #expect(collection.snapshot.valid && collection.snapshot.complete)
}

/// Reject malformed entries, stale offsets, an incompatible restart and table turnover.
@Test func neighbourInvalidPages() throws {
    for page in [
        tablePage("relayed", []), tablePage("direct", [heard(1, relay: 3)]),
        tablePage("direct", [heard(0)]), tablePage("direct", [heard(1), heard(1)]),
        tablePage("direct", [], total: 1), tablePage("direct", [], total: Int.max),
        tablePage("direct", [heard(1)], total: 2, offset: 1),
        tablePage("direct", [heard(1, samples: 0)]), tablePage("direct", [heard(1, first: epoch + 10)]),
        tablePage("direct", [], time: .infinity),
    ] {
        var collection = NeighbourCollection(full: true)
        #expect(throws: NeighbourError.self) { try collection.receive(page, duration: 0.1) }
        #expect(collection.snapshot.direct == nil)
    }
    var collection = NeighbourCollection(full: true)
    try collection.receive(tablePage("direct", [heard(1)], total: 2, since: epoch - 1), duration: 90)
    let restarted = tablePage("relayed", [], time: epoch + 60, since: epoch + 59)
    #expect(throws: NeighbourError.self) { try collection.receive(restarted, duration: 90) }
    #expect(collection.snapshot.relayed == nil)
    try collection.receive(tablePage("relayed", [], time: epoch + 60, since: epoch - 2), duration: 1)
    let replaced = tablePage("direct", [heard(1)], total: 2, offset: 1, time: epoch + 120, since: epoch - 1, evicted: 1)
    #expect(throws: NeighbourError.self) { try collection.receive(replaced, duration: 1) }
}

/// Known settings explain blocked queries. A requester can still ask without updater authorization.
@Test @MainActor func neighbourPrerequisites() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try neighbourManager(directory)
    #expect(model.canRefreshNeighbours)
    model.unsupported.insert("telemetry_neighbours")
    #expect(model.neighbourBlock?.contains("firmware") == true)
    #expect(model.canPollTelemetry && !model.canRefreshNeighbours)
    model.unsupported = []
    model.profile.nodes[0].settings["telemetry"] = "Disabled"
    #expect(model.neighbourBlock?.contains("Telemetry is off") == true)
    model.profile.nodes[0].settings["telemetry"] = "Enabled"
    model.profile.nodes[0].settings["telemetry_neighbours"] = "Disabled"
    #expect(model.neighbourBlock?.contains("Radio neighbours is off") == true)
    model.profile.nodes[0].settings["telemetry_neighbours"] = "Enabled"
    model.profile.nodes[0].settings["requester2"] = ""
    #expect(model.neighbourBlock?.contains("requester") == true)
    model.received = []
    #expect(model.canRefreshNeighbours && model.neighbourBlock == nil)
}

/// Ordinary and neighbour requests consume the same minute, including after relaunch.
@Test @MainActor func neighbourSharedCooldown() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try neighbourManager(directory)
    model.setTelemetryInterval(300)
    model.readTelemetry { _, progress in
        progress(EngineReply(id: "", event: "progress", step: 1))
        return EngineReply(id: "", event: "done", telemetry: ["2": 14], duration: 0.1)
    }
    await model.telemetryTask?.value
    var waits = 0
    var requested = [String]()
    model.refreshNeighbours(wait: { seconds in
        #expect((1...60).contains(seconds))
        #expect(model.neighbourRequest?.waiting == true)
        #expect(!model.canPollTelemetry)
        waits += 1
        // Advance the persisted budget instead of sleeping for real minutes.
        model.profile.nodes[0].telemetryLastRequest = Date().addingTimeInterval(-61)
    }, transport: { address, table, offset, progress in
        #expect(address == model.node.id && offset == 0)
        requested.append(table)
        progress(EngineReply(id: "", event: "progress", step: 1))
        #expect(TelemetrySchedule.cooldown(for: model.node, now: .now) > 0)
        if table == "relayed" {
            #expect(model.neighbourLog.partial?.direct?.entries.count == 8)
            #expect(model.neighbourLog.partial?.relayed == nil)
        }
        let rows = table == "direct" ? (1...8).map { heard($0) } : []
        let page = tablePage(table, rows, total: table == "direct" ? 9 : 0)
        return EngineReply(id: "", event: "done", duration: 1, neighbours: page)
    })
    await model.neighbourTask?.value
    #expect(waits == 2 && requested == ["direct", "relayed"])
    #expect(model.neighbourRequest == nil && model.neighbourLog.partial == nil)
    #expect(model.neighbourLog.snapshot?.complete == false)
    #expect(model.neighbourLog.snapshot?.relayed?.entries.isEmpty == true)
    #expect(model.neighbourLog.issue.isEmpty)
    model.readTelemetry { _, _ in
        Issue.record("Ordinary telemetry bypassed the neighbour cooldown")
        throw CancellationError()
    }
    #expect(model.telemetryRequest == nil)
    model.profile.nodes[0].telemetryLastAttempt = nil
    #expect(TelemetrySchedule.due(in: model.profile, now: .now) == nil)
    let file = directory.appendingPathComponent("profile.json")
    let stored = try Profile.load(file)
    #expect(TelemetrySchedule.cooldown(for: stored.nodes[0], now: .now) > 0)
    #expect(TelemetrySchedule.cooldown(for: stored.nodes[1], now: .now) == 0)
    let cached = try await NeighbourStore(profile: file).load(updater: model.profile.identity, node: model.node.id)
    #expect(cached == model.neighbourLog.snapshot)
}

/// Cancel a cooldown after receiving a partial page. A late reply cannot follow a selection change.
@Test @MainActor func neighbourCancellationAndSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try neighbourManager(directory)
    model.refreshNeighbours(full: true, wait: { _ in
        model.stopNeighbours()
    }, transport: { _, table, _, progress in
        #expect(table == "direct")
        progress(EngineReply(id: "", event: "progress", step: 1))
        return EngineReply(id: "", event: "done", neighbours: tablePage("direct", []))
    })
    await model.neighbourTask?.value
    #expect(model.neighbourLog.issue.contains("cancelled"))
    #expect(model.neighbourLog.partial?.direct?.entries.isEmpty == true)
    #expect(model.neighbourLog.partial?.relayed == nil)
    #expect(TelemetrySchedule.cooldown(for: model.node, now: .now) > 0)

    model.profile.nodes[0].telemetryLastRequest = nil
    model.refreshNeighbours(transport: { _, _, _, progress in
        progress(EngineReply(id: "", event: "progress", step: 1))
        model.resetNeighbours()
        model.profile.current = 1
        await model.loadNeighbours()
        progress(EngineReply(id: "", event: "progress", message: "Late reply", step: 1))
        return EngineReply(id: "", event: "done", neighbours: tablePage("direct", [heard(1)]))
    })
    await model.neighbourTask?.value
    #expect(model.profile.current == 1)
    #expect(model.neighbourLog.address == model.node.id)
    #expect(model.neighbourRequest == nil && model.neighbourLog.partial == nil)
    #expect(model.neighbourLog.snapshot == nil && model.node.telemetryLastRequest == nil)
}

/// Invalid pages and timeouts cannot replace a prior snapshot or infer a disabled feature.
@Test @MainActor func neighbourFailedRefreshRetainsSnapshot() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try neighbourManager(directory)
    let old = NeighbourSnapshot(direct: tablePage("direct", []), relayed: tablePage("relayed", []))
    try await model.neighbourStore.save(old, updater: model.profile.identity, node: model.node.id)
    await model.loadNeighbours()
    #expect(model.neighbourLog.snapshot?.complete == true && model.neighbourLog.snapshot?.count == 0)
    model.refreshNeighbours(wait: { _ in
        model.profile.nodes[0].telemetryLastRequest = nil
    }, transport: { _, table, _, progress in
        progress(EngineReply(id: "", event: "progress", step: 1))
        if table == "relayed" { throw EngineFailure.timedOut }
        return EngineReply(id: "", event: "done", neighbours: tablePage("direct", [heard(1)]))
    })
    await model.neighbourTask?.value
    #expect(model.neighbourLog.issue.contains("Timed out"))
    #expect(model.neighbourLog.partial?.count == 1 && model.neighbourLog.snapshot == old)
    #expect(model.neighbourBlock == nil)
    model.profile.nodes[0].telemetryLastRequest = nil
    model.refreshNeighbours(transport: { _, _, _, _ in
        EngineReply(id: "", event: "done", neighbours: tablePage("relayed", []))
    })
    await model.neighbourTask?.value
    #expect(model.neighbourLog.issue.contains("malformed"))
    #expect(model.neighbourLog.partial == nil && model.neighbourLog.snapshot == old)
    let saved = try await model.neighbourStore.load(updater: model.profile.identity, node: model.node.id)
    #expect(saved == old)
}

/// A valid archive belongs to exactly one updater and one LXMF destination.
@Test func neighbourArchiveIsolation() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = NeighbourStore(profile: directory.appendingPathComponent("profile.json"))
    let owner = String(repeating: "1", count: 32)
    let node = String(repeating: "2", count: 32)
    let other = String(repeating: "3", count: 32)
    let pair = NeighbourSnapshot(direct: tablePage("direct", [heard(1)]), relayed: tablePage("relayed", []))
    try await store.save(pair, updater: owner, node: node)
    #expect(try await store.load(updater: owner, node: node) == pair)
    #expect(try await store.load(updater: other, node: node) == nil)
    #expect(try await store.load(updater: owner, node: other) == nil)
    let folder = directory.appendingPathComponent("Neighbours")
    let original = folder.appendingPathComponent("\(owner)-\(node).json")
    let copy = folder.appendingPathComponent("\(owner)-\(other).json")
    let attributes = try FileManager.default.attributesOfItem(atPath: original.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    try FileManager.default.copyItem(at: original, to: copy)
    await #expect(throws: EngineFailure.self) { try await store.load(updater: owner, node: other) }
    try await store.remove(updater: owner, node: node)
    #expect(try await store.load(updater: owner, node: node) == nil)
}

/// A full read must pay the shared cooldown before both relay and continuation requests.
@Test @MainActor func neighbourFullRefreshWithCooldown() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try neighbourManager(directory)
    var requests: [String] = []
    var waits = 0
    model.refreshNeighbours(full: true, wait: { _ in
        #expect(model.neighbourLog.partial != nil)
        #expect(model.neighbourRequest?.waiting == true)
        waits += 1
        model.profile.nodes[0].telemetryLastRequest = nil
    }, transport: { _, name, offset, progress in
        requests.append("\(name) \(offset)")
        progress(EngineReply(id: "", event: "progress", step: 1))
        let direct = name == "direct"
        let total = direct ? 12 : 9
        let end = min(offset + (direct ? 8 : 7), total)
        let rows = (offset..<end).map { heard($0 + 1, relay: direct ? nil : 42) }
        let page = tablePage(name, rows, total: total, offset: offset, time: epoch + Double(requests.count * 60))
        return EngineReply(id: "", event: "done", duration: 1, neighbours: page)
    })
    await model.neighbourTask?.value
    #expect(requests == ["direct 0", "relayed 0", "direct 8", "relayed 7"])
    #expect(waits == 3)
    #expect(model.neighbourLog.snapshot?.complete == true && model.neighbourLog.snapshot?.count == 21)

    model.profile.nodes[0].telemetryLastRequest = nil
    model.refreshNeighbours(transport: { _, _, _, progress in
        progress(EngineReply(id: "", event: "progress", step: 1))
        model.profile.nodes[0].telemetryLastRequest = Date().addingTimeInterval(-61)
        progress(EngineReply(id: "", event: "progress", step: 2))
        throw EngineFailure.rejected("Malformed radio neighbours reply from the node.")
    })
    await model.neighbourTask?.value
    #expect(model.neighbourLog.issue.contains("Malformed"))
    #expect(TelemetrySchedule.cooldown(for: model.node, now: .now) > 0)
    #expect(model.neighbourLog.snapshot?.count == 21)
}

/// Resolve exact observed identities, keeping associated devices and relays distinct.
@Test func neighbourAnnouncedNames() {
    let source = heard(1, bluetooth: true)
    let relayed = heard(2, relay: 3)
    let snapshot = NeighbourSnapshot(
        direct: tablePage("direct", [source, heard(1)]), relayed: tablePage("relayed", [relayed]))
    let hashes = snapshot.identities
    #expect(hashes == [source.identity, source.device!, relayed.identity, relayed.relay!])
    let unknown = heard(9).identity
    let response = [source.identity: "Café", source.device!: "Roof", relayed.relay!: "Hill", unknown: "Other"]
    let names = NeighbourNames.checked(response, requested: hashes)
    #expect(names.count == 3 && names[unknown] == nil)
    #expect(NeighbourFilter(search: "hill").apply([source, relayed], names: names) == [relayed])
    for unsafe in ["", "  ", "row\nbreak", "a\u{202e}b", String(repeating: "é", count: 49)] {
        #expect(NeighbourNames.checked([source.identity: unsafe], requested: hashes).isEmpty)
    }
}

/// A saved board's authenticated identity is authoritative, regardless of announce order.
@Test func neighbourSavedNamesWin() {
    let hash = heard(1).identity
    let address = heard(2).identity
    var node = Device(id: address, settings: ["name": "Board"], friendlyName: "Local")
    #expect(NeighbourNames.local([node]).isEmpty)
    node.nodeIdentity = hash
    var other = node
    other.friendlyName = nil
    #expect(NeighbourNames.local([other]) == [hash: "Board"])
    let local = NeighbourNames.local([node, other])
    #expect(local == [hash: "Local"])
    let merged = [hash: "Announced"].merging(local) { _, saved in saved }
    #expect(merged[hash] == "Local" && merged[address] == nil)
}

/// Count each identity once across media and routes, and distinguish scheduled checks from work in progress.
@Test func neighbourRefreshLanguage() {
    var request = NeighbourRequest(node: "node", updater: "updater", full: true)
    request.waiting = true
    #expect(request.headline(after: nil) == "Waiting to check for nearby nodes")
    request.table = "relayed"
    let empty = NeighbourSnapshot(direct: tablePage("direct", []))
    #expect(request.headline(after: empty) == "Your node hasn’t heard any neighbours directly.")
    var snapshot = NeighbourSnapshot(direct: tablePage("direct", [heard(1), heard(1, bluetooth: true)]))
    #expect(request.headline(after: snapshot) == "Your node heard 1 neighbour directly.")
    #expect(request.nextCheck(in: 51) == "Checking for neighbours heard through a relay in 51 seconds.")
    snapshot.relayed = tablePage("relayed", [heard(1, relay: 2), heard(3, relay: 2)])
    #expect(request.headline(after: snapshot) == "Found 2 neighbours so far.")
    request.table = "direct"
    request.offset = 2
    #expect(request.nextCheck(in: 1) == "Checking for more direct neighbours in 1 second.")
    request.waiting = false
    #expect(request.headline(after: snapshot) == "Checking for more direct neighbours…")
    request.stopping = true
    #expect(request.headline(after: snapshot) == "Stopping the neighbour check…")
}
