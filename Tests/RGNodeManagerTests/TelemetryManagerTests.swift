import Foundation
import Testing
@testable import RGNodeManager

/// Build an isolated profile without opening the real network, delivery identity or Keychain.
@MainActor private func telemetryManager(_ folder: URL) throws -> Manager {
    let identity = try UpdaterIdentity()
    let model = Manager(file: folder.appendingPathComponent("profile.json"), loadIdentity: { identity },
                        storeIdentity: { _ in Issue.record("Unexpected identity replacement") })
    model.profile.configured = true
    model.profile.link = LinkConfig(mode: .instance)
    model.profile.nodes = try (1...2).map { _ in
        Device(id: try UpdaterIdentity().address, settings: [
            "telemetry": "Enabled", "requester1": "", "requester2": identity.address,
            "requester3": "", "requester4": "",
        ])
    }
    model.received = Set(model.telemetrySetupFields)
    model.page = .settings
    model.section = .telemetry
    model.phase = .ready
    return model
}

/// Preparing telemetry permissions must reuse the draft and preserve other requesters.
@Test @MainActor func telemetrySetupRespectsSlotsAndDraft() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = try telemetryManager(dir)
    let other = model.profile.nodes[1].id
    model.profile.nodes[0].settings["telemetry"] = "Disabled"
    for slot in TelemetrySchedule.requesters { model.profile.nodes[0].settings[slot] = other }
    model.stageTelemetrySetup()
    #expect(model.changes.isEmpty)
    model.profile.nodes[0].settings["requester4"] = ""
    model.received.remove("requester4")
    model.stageTelemetrySetup()
    #expect(model.changes.isEmpty)
    model.received.insert("requester4")
    model.changes["name"] = "Relay"
    model.stageTelemetrySetup()
    #expect(model.changes == ["name": "Relay", "telemetry": "Enabled", "requester4": model.profile.identity])
    #expect(model.node.settings["telemetry"] == "Disabled")
    #expect(model.node.settings["requester4"] == "")
    #expect(model.panel == nil)
    model.changes.removeAll()
    model.profile.nodes[0].settings["requester2"] = model.profile.identity.uppercased()
    model.stageTelemetrySetup()
    #expect(model.changes == ["telemetry": "Enabled"])
    #expect(model.readyToSend)
}

/// An opted-in destination is due only after its full polling interval and any transmission cooldown.
@Test @MainActor func telemetryScheduleIsOptInAndPerNode() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    let now = Date()
    #expect(TelemetrySchedule.due(in: m.profile, now: now) == nil)
    m.setTelemetryInterval(1)
    #expect(m.node.telemetryInterval == nil)
    m.setTelemetryInterval(900)
    #expect(TelemetrySchedule.due(in: m.profile, now: now)?.id == m.node.id)
    m.profile.nodes[0].telemetryLastRequest = now
    m.profile.nodes[0].telemetryLastAttempt = now
    #expect(TelemetrySchedule.cooldown(for: m.node, now: now.addingTimeInterval(59.3)) == 1)
    #expect(TelemetrySchedule.cooldown(for: m.node, now: now.addingTimeInterval(60)) == 0)
    #expect(TelemetrySchedule.due(in: m.profile, now: now.addingTimeInterval(899)) == nil)
    #expect(TelemetrySchedule.due(in: m.profile, now: now.addingTimeInterval(900))?.id == m.node.id)
    m.profile.nodes[0].settings["telemetry"] = "Disabled"
    #expect(TelemetrySchedule.due(in: m.profile, now: now.addingTimeInterval(900)) == nil)
    m.setTelemetryInterval(nil)
    #expect(try Profile.load(dir.appendingPathComponent("profile.json")).nodes[0].telemetryInterval == nil)
}

/// A settings operation or firmware install always owns the engine exclusively.
@Test @MainActor func telemetryNeverCompetesWithFirmwareOrSettings() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    m.setTelemetryInterval(900)
    m.panel = .firmware
    m.firmware.phase = .installing
    m.readTelemetry()
    m.readTelemetry(automatic: m.node.id)
    m.stopTelemetry()
    #expect(m.telemetryRequest == nil)
    #expect(m.firmwareBusy)
    #expect(!m.firmware.stopping)
    m.panel = .sending
    #expect(!m.canPollTelemetry)
    m.panel = nil
    m.phase = .waiting
    #expect(!m.canPollTelemetry)
    m.phase = .ready
    m.changes["name"] = "Draft"
    #expect(!m.canPollTelemetry)
    m.changes.removeAll()
    #expect(m.canPollTelemetry)
    m.readTelemetry { _, _ in
        Issue.record("A cancelled request was started")
        throw CancellationError()
    }
    #expect(m.telemetryRequest != nil)
    m.checkFirmware()
    m.read()
    #expect(m.panel == nil)
    #expect(!m.reading)
    m.stopTelemetry()
    await m.telemetryTask?.value
    #expect(m.telemetryRequest == nil && m.telemetryLog.samples.isEmpty)
}

/// Exercise the signed response bridge, transient failure, stale data and isolated history files.
@Test @MainActor func telemetryHistoryRoundTripAndFailures() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    let address = m.node.id
    let updater = m.profile.identity
    m.readTelemetry { target, update in
        #expect(target == address)
        update(EngineReply(id: "", event: "progress", step: 1))
        let reply = #"{"id":"test","event":"done","telemetry":{"3":3975,"11":-17,"49":4294967295},"route":{"hops":2,"connection":"tcp"},"duration":0.55,"batteryPercent":77}"#
        return try JSONDecoder().decode(EngineReply.self, from: Data(reply.utf8))
    }
    await m.telemetryTask?.value
    #expect(m.telemetryLog.samples.count == 1)
    #expect(m.telemetryLog.samples.first?.values["11"] == -17)
    #expect(m.telemetryLog.samples.first?.batteryPercent == 77)
    #expect(m.telemetryLog.samples.first?.duration == 0.55)
    #expect(m.telemetryLog.samples.first?.requestRoute == ReticulumRoute(hops: 2, connection: .tcp))
    #expect(m.node.telemetryLastRequest != nil)
    m.readTelemetry { _, _ in
        Issue.record("Cooldown allowed a second request")
        throw CancellationError()
    }
    #expect(m.telemetryRequest == nil)
    m.profile.nodes[0].telemetryLastRequest = nil
    m.readTelemetry { _, _ in throw EngineFailure.rejected("Timed out") }
    await m.telemetryTask?.value
    #expect(m.telemetryLog.samples.count == 2)
    #expect(m.telemetryLog.samples.last?.failure == "Timed out")
    #expect(m.telemetryLog.samples.last?.requestRoute == nil)
    #expect(m.telemetryLog.samples.last?.values == [:])
    let file = dir.appendingPathComponent("profile.json")
    let store = TelemetryStore(profile: file)
    #expect(try await store.load(updater: updater, node: address) == m.telemetryLog.samples)
    #expect(try await store.load(updater: updater, node: m.profile.nodes[1].id).isEmpty)
    #expect(try await store.load(updater: m.profile.nodes[1].id, node: address).isEmpty)
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(!text.contains("batteryPercent"))
    let location = dir.appendingPathComponent("Telemetry/\(updater)-\(address).json")
    let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    try await store.remove(updater: updater, node: address)
    #expect(try await store.load(updater: updater, node: address).isEmpty)
}

/// Polling another saved node cannot replace the selected device, its last reading or its draft.
@Test @MainActor func telemetryPollOtherNode() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    let other = m.profile.nodes[1].id
    m.profile.nodes[1].telemetryInterval = 900
    await m.loadTelemetryHistory()
    m.readTelemetry(automatic: other) { address, update in
        #expect(address == other)
        update(EngineReply(id: "", event: "progress", step: 1))
        return EngineReply(id: "", event: "done", telemetry: ["2": 14], duration: 0.2)
    }
    await m.telemetryTask?.value
    #expect(m.telemetryLog.address == m.node.id && m.telemetryLog.samples.isEmpty)
    #expect(m.profile.current == 0)
    #expect(m.node.telemetryLastRequest == nil)
    #expect(m.profile.nodes[1].telemetryLastRequest != nil)
    m.profile.current = 1
    await m.loadTelemetryHistory()
    #expect(m.telemetryLog.samples.first?.interval == 900)
    #expect(m.telemetryLog.samples.first?.values["2"] == 14)
}

/// Validate bounds on both the bridge and local persistence paths.
@Test func invalidTelemetryIsRejected() {
    #expect(!TelemetrySample(values: [:], duration: 1).valid)
    #expect(!TelemetrySample(values: ["49": 10], duration: -1).valid)
    #expect(!TelemetrySample(values: ["0": 1], duration: 1).valid)
    #expect(!TelemetrySample(values: ["3": 3], duration: 1, batteryPercent: 101).valid)
    #expect(!TelemetrySample(values: ["3": 3], duration: 1, failure: "Failed").valid)
    #expect(!TelemetrySample(values: ["2": Int64.max], duration: 1).valid)
}

/// No send path can remove this Mac without reviewing the same node, address and proposed list.
@Test @MainActor func telemetryRemovalRequiresMatchingConsent() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    m.profile.nodes[0].settings["requester2"] = m.profile.identity.uppercased()
    m.edit("requester2", "")
    let removal = try #require(m.telemetryRemoval)
    #expect(removal.address == m.profile.identity && removal.nodeID == m.node.id && m.readyToSend)
    #expect(!m.canSubmitReview(confirmedRemoval: removal))
    m.panel = .review
    m.send()
    #expect(m.panel == .review && m.changes == ["requester2": ""])
    #expect(!m.canSubmitReview(confirmedRemoval: nil))
    #expect(m.canSubmitReview(confirmedRemoval: removal))
    m.profile.current = 1
    #expect(!m.canSubmitReview(confirmedRemoval: removal))
    m.profile.current = 0
    m.edit("requester2", m.profile.nodes[1].id)
    #expect(!m.canSubmitReview(confirmedRemoval: removal))
    #expect(!m.canSubmitReview(confirmedRemoval: nil))
    let replacement = try #require(m.telemetryRemoval)
    #expect(m.canSubmitReview(confirmedRemoval: replacement))
    m.panel = nil
    #expect(!m.canSubmitReview(confirmedRemoval: replacement))
    #expect(m.node.allowsTelemetry(from: m.profile.identity))
}

/// Keep ordinary reviews unchanged when an address moves, has a duplicate, or is restored in the draft.
@Test @MainActor func telemetryRemovalFollowsAllFourSlots() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    let address = m.profile.identity
    m.panel = .review
    m.edit("requester1", m.profile.nodes[1].id)
    #expect(m.telemetryRemoval == nil && m.canSubmitReview(confirmedRemoval: nil))
    m.edit("requester2", "")
    m.edit("requester4", address.uppercased())
    #expect(m.telemetryRemoval == nil && m.canSubmitReview(confirmedRemoval: nil))
    m.edit("requester4", "")
    #expect(m.telemetryRemoval != nil)
    m.profile.nodes[0].settings["requester3"] = address
    #expect(m.telemetryRemoval == nil)
    m.edit("requester3", "")
    #expect(m.telemetryRemoval != nil)
    m.edit("requester2", address)
    #expect(m.telemetryRemoval == nil)
    m.changes.removeAll()
    #expect(m.telemetryRemoval == nil && !m.readyToSend)
}

/// An old duplicate in the cache cannot silently bypass the warning after a partial settings read.
@Test @MainActor func telemetryRemovalIgnoresUnverifiedDuplicates() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = try telemetryManager(dir)
    m.profile.nodes[0].settings["requester4"] = m.profile.identity
    m.received.remove("requester4")
    m.edit("requester2", "")
    #expect(m.telemetryRemoval != nil)
    m.received.insert("requester4")
    m.unsupported.insert("requester4")
    #expect(m.telemetryRemoval != nil)
    m.unsupported.remove("requester4")
    #expect(m.telemetryRemoval == nil)
    m.changes.removeAll()
    m.edit("telemetry", "Disabled")
    #expect(m.telemetryRemoval == nil)
}
