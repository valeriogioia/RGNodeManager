import Foundation
import Testing
@testable import RGNodeManager

/// Keep both persistence and any follow-up read confined to an isolated local fixture.
@MainActor private func settingsModel(file: URL? = nil) throws -> Manager {
    let identity = try UpdaterIdentity()
    let engine = file.map { EngineClient(storage: $0.deletingLastPathComponent(), executable: $0.appendingPathComponent("none")) }
    let model = Manager(file: file, loadIdentity: { identity }, storeIdentity: { _ in }, client: engine)
    model.profile.configured = true
    model.profile.link = LinkConfig(servers: [Gateway(host: "127.0.0.1")])
    model.profile.nodes = [Device(id: try UpdaterIdentity().address)]
    model.page = .settings
    model.section = .radio
    model.phase = .paused
    model.received = ["name"]
    return model
}

/// Opening Settings repeatedly must not wipe a draft, navigate the main window or clear node feedback.
@Test @MainActor func settingsConnectionLifetime() throws {
    let model = try settingsModel()
    let original = model.profile.link
    model.issue = "Node problem"
    model.beginSettingsConnection()
    #expect(model.settingsConnectionActive && !model.settingsConnectionDirty)
    #expect(model.connection == original)
    model.connection.servers[0].host = ""
    model.checks[model.connection.servers[0].id] = .testing
    model.beginSettingsConnection()
    model.openConnection()
    #expect(model.page == .settings && model.section == .radio)
    #expect(model.settingsConnectionDirty && !model.connection.valid)
    #expect(model.connect(testOnly: false) == nil)
    model.endSettingsConnection()
    #expect(!model.settingsConnectionActive && !model.settingsConnectionDirty)
    #expect(model.connection == original && model.checks.isEmpty)
    #expect(model.issue == "Node problem")
    #expect(model.phase == .paused && model.received == ["name"])
}

/// Onboarding and Settings never edit the connection at the same time.
@Test @MainActor func settingsConnectionSetupGuards() throws {
    let fresh = Manager(file: nil, loadIdentity: { try UpdaterIdentity() })
    fresh.beginSettingsConnection()
    #expect(!fresh.settingsConnectionActive)
    fresh.openConnection()
    fresh.connection.servers[0].host = "127.0.0.1"
    fresh.beginSettingsConnection()
    fresh.endSettingsConnection()
    #expect(fresh.page == .connection && fresh.connection.valid)
    let model = try settingsModel()
    model.beginSettingsConnection()
    model.connection.mode = .instance
    model.phase = .fetching
    #expect(model.connect(testOnly: false) == nil)
    model.phase = .paused
    model.changes["name"] = "Draft"
    #expect(model.connect(testOnly: true) == nil)
    #expect(model.changes["name"] == "Draft")
    model.changes = [:]
    model.panel = .remove
    model.removeNode()
    #expect(model.hasNode && model.settingsConnectionDirty && !model.issue.isEmpty)
}

/// Failed and test-only connections leave the saved configuration and Add node form intact.
@Test @MainActor func settingsConnectionCommit() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("profile.json")
    let model = try settingsModel(file: file)
    model.beginAdd()
    model.nodeDraft.friendlyName = "Roof"
    model.issue = "Node feedback"
    let original = model.profile.link
    model.beginSettingsConnection()
    model.connection.mode = .instance
    let failure = model.connect(testOnly: false) { _ in throw EngineFailure.unavailable }
    model.endSettingsConnection()
    #expect(model.connecting && model.settingsConnectionActive)
    await failure?.value
    #expect(!model.settingsConnectionIssue.isEmpty && !model.settingsConnectionSaved)
    #expect(model.issue == "Node feedback" && model.profile.link == original)
    await model.connect(testOnly: true, startup: { _ in })?.value
    #expect(model.settingsConnectionIssue.isEmpty && !model.settingsConnectionSaved)
    #expect(model.profile.link == original && model.settingsConnectionDirty)
    await model.connect(testOnly: false, startup: { link in #expect(link.mode == .instance) })?.value
    #expect(model.settingsConnectionSaved && !model.settingsConnectionDirty)
    #expect(model.page == .add && model.nodeDraft.friendlyName == "Roof")
    #expect(model.issue == "Node feedback" && model.profile.link.mode == .instance)
    #expect(try Profile.load(file).link == model.connection)
    model.connection.mode = .tcp
    #expect(!model.settingsConnectionSaved)
    model.endSettingsConnection()
    #expect(model.connection.mode == .instance)
}

/// Saving from the node editor refreshes the same section without carrying over old read permissions.
@Test @MainActor func settingsConnectionRefresh() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try settingsModel(file: folder.appendingPathComponent("profile.json"))
    let destination = model.node.id
    model.beginSettingsConnection()
    model.connection.servers[0].port = "4321"
    await model.connect(testOnly: false, startup: { _ in })?.value
    #expect(model.settingsConnectionSaved && model.profile.link.servers[0].port == "4321")
    #expect(model.page == .settings && model.node.id == destination && model.section == .radio)
    #expect(model.received.isEmpty)
    model.stopRead()
}

/// Use two local sockets to cover individual and batch checks without touching Reticulum.
@Test @MainActor func tcpTestsDuringNeighbourRefresh() async throws {
    let (firstFD, first) = try makeListener()
    defer { Darwin.close(firstFD) }
    let (secondFD, second) = try makeListener()
    defer { Darwin.close(secondFD) }
    let model = try settingsModel()
    let saved = model.profile.link
    let refresh = NeighbourRequest(node: model.node.id, updater: model.profile.identity, full: true)
    model.neighbourRequest = refresh
    model.beginSettingsConnection()
    model.connection.servers = [first, second]
    model.settingsConnectionIssue = "Previous save failed"
    #expect(model.connect(testOnly: false) == nil)
    #expect(model.canTestTCP(first) && model.canTestAllTCP)
    model.test(first)
    #expect(model.checks[first.id] == .testing && !model.canTestTCP(first))
    #expect(model.canTestTCP(second) && !model.canTestAllTCP)
    model.testAllTCP()
    #expect(model.checks[second.id] == nil)
    for _ in 0..<200 where model.checks[first.id] == .testing { try await Task.sleep(for: .milliseconds(10)) }
    guard case .ready = model.checks[first.id] else {
        Issue.record("Individual test failed")
        return
    }
    model.testAllTCP()
    #expect(model.checks[first.id] == .testing && model.checks[second.id] == .testing)
    for _ in 0..<200 where model.checks.values.contains(.testing) { try await Task.sleep(for: .milliseconds(10)) }
    for server in [first, second] {
        guard case .ready = model.checks[server.id] else {
            Issue.record("Batch test failed")
            return
        }
    }
    #expect(model.neighbourRequest?.id == refresh.id && model.canTestAllTCP)
    #expect(model.profile.link == saved && model.settingsConnectionDirty)
    #expect(model.settingsConnectionIssue == "Previous save failed")
    model.connection.mode = .instance
    #expect(model.connect(testOnly: true) == nil && !model.canTestTCP(first) && !model.canTestAllTCP)
}

/// TCP reachability does not depend on navigation, but still requires an active editor and valid targets.
@Test @MainActor func tcpTestsPreserveOperationGuards() throws {
    let model = try settingsModel()
    model.beginSettingsConnection()
    let server = model.connection.servers[0]
    model.phase = .waiting
    #expect(model.canTestTCP(server) && model.canTestAllTCP && model.connect(testOnly: false) == nil)
    model.phase = .ready
    model.telemetryRequest = TelemetryRequest(node: model.node.id, interval: nil)
    #expect(model.canTestTCP(server) && model.canTestAllTCP && model.connect(testOnly: false) == nil)
    model.telemetryRequest = nil
    model.panel = .firmware
    #expect(model.canTestAllTCP && model.connect(testOnly: false) == nil)
    model.panel = .sending
    #expect(model.canTestAllTCP && model.connect(testOnly: false) == nil)
    model.panel = nil
    model.changes["name"] = "Draft"
    #expect(model.canTestAllTCP && model.connect(testOnly: false) == nil)
    model.connection.servers.append(Gateway())
    #expect(model.canTestTCP(server) && !model.canTestTCP(model.connection.servers[1]) && !model.canTestAllTCP)
    model.connection.servers[0].port = "4321"
    #expect(!model.canTestTCP(server))
    model.endSettingsConnection()
    #expect(!model.canTestTCP(server) && !model.canTestAllTCP)
    #expect(model.changes["name"] == "Draft")
}
