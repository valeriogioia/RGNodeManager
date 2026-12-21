import Foundation
import Testing
@testable import RGNodeManager

/// Use two synthetic peers with the same name to verify selection by LXMF address.
@MainActor private func navigationModel(file: URL? = nil) throws -> Manager {
    let identity = try UpdaterIdentity()
    let model = Manager(file: file, loadIdentity: { identity }, storeIdentity: { _ in })
    model.profile.link = LinkConfig(servers: [Gateway(host: "relay.example.org")])
    model.profile.configured = true
    model.profile.nodes = [
        Device(id: try UpdaterIdentity().address, settings: ["name": "Relay"]),
        Device(id: try UpdaterIdentity().address, settings: ["name": "Relay"]),
    ]
    model.page = .settings
    model.section = .radio
    model.received = ["name", "freq"]
    model.unsupported = ["freq"]
    model.phase = .paused
    return model
}

/// Going back to the same node must preserve the read state and the last open section.
@Test @MainActor func backToNodeWithoutSaving() throws {
    let model = try navigationModel()
    let original = model.node.id
    model.openConnection()
    model.checks[model.connection.servers[0].id] = .testing
    model.backFromSetup()
    #expect(model.page == .settings)
    #expect(model.node.id == original)
    #expect(model.section == .radio)
    #expect(model.phase == .paused)
    #expect(model.received == ["name", "freq"])
    #expect(model.unsupported == ["freq"])
    #expect(model.pendingDestination == nil)
    #expect(model.checks.isEmpty)
    model.openConnection()
    model.openNode(.saved(original))
    #expect(model.page == .settings)
    #expect(model.section == .radio)
    #expect(!model.reading)
}

/// Navigation from an invalid draft must never persist that draft or reuse another node's read state.
@Test @MainActor func switchNodeWithConnectionDraft() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("profile.json")
    let model = try navigationModel(file: file)
    let link = model.profile.link
    let other = model.profile.nodes[1].id
    model.openConnection()
    model.connection.servers = []
    model.openNode(.saved(other))
    #expect(model.pendingDestination == .saved(other))
    #expect(model.page == .connection)
    #expect(model.profile.current == 0)
    model.pendingDestination = nil
    #expect(!model.connection.valid)
    model.openNode(.saved(other), discardDraft: true)
    #expect(model.page == .settings)
    #expect(model.node.id == other)
    #expect(model.connection == link)
    #expect(model.section == .ip)
    #expect(model.received.isEmpty && model.unsupported.isEmpty)
    #expect(model.reading)
    // Invalidate the queued read before the main actor yields. No network request is made.
    model.stopRead()
    let saved = try Profile.load(file)
    #expect(saved.link == link)
    #expect(saved.current == 1)
}

/// Reuse the saved link for adding a node, protect unsent edits and keep onboarding independent.
@Test @MainActor func savedNodeNavigationGuards() throws {
    let model = try navigationModel()
    model.openConnection()
    model.connection.mode = .instance
    model.backFromSetup()
    #expect(model.pendingDestination == .saved(model.node.id))
    model.pendingDestination = nil
    model.openNode(.add)
    #expect(model.pendingDestination == .add)
    model.openNode(.add, discardDraft: true)
    #expect(model.page == .add)
    #expect(model.connection == model.profile.link)
    model.openNode(.saved("unknown"))
    #expect(model.page == .add)
    model.openNode(.saved(model.node.id))
    #expect(model.page == .settings)
    #expect(model.phase == .paused)
    model.changes["name"] = "New name"
    model.openNode(.saved(model.profile.nodes[1].id))
    #expect(model.profile.current == 0)
    #expect(model.changes["name"] == "New name")
    let fresh = Manager(file: nil, loadIdentity: { try UpdaterIdentity() })
    fresh.openConnection()
    fresh.openNode(.add)
    #expect(fresh.page == .connection)
    fresh.backFromSetup()
    #expect(fresh.page == .welcome)
}

/// A local name survives refresh and relaunch without changing the board's name or sending a request.
@Test @MainActor func friendlyNameIsLocal() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("profile.json")
    let model = try navigationModel(file: file)
    #expect(model.node.name == "Relay")
    model.editSavedNode()
    model.nodeDraft.friendlyName = "  Rooftop  "
    model.saveNode()
    #expect(model.node.name == "Rooftop")
    #expect(model.phase == .paused)
    #expect(model.changes.isEmpty)
    #expect(model.node.settings["name"] == "Relay")
    #expect(try Profile.load(file).nodes.first?.name == "Rooftop")
    model.merge(EngineReply(id: "", event: "progress", values: ["name": "Tower"]))
    #expect(model.node.name == "Rooftop")
    #expect(model.value("name") == "Tower")
    model.editSavedNode()
    model.nodeDraft.friendlyName = "  "
    model.saveNode()
    #expect(model.node.name == "Tower")
    #expect(try Profile.load(file).nodes.first?.friendlyName == nil)
}

/// Duplicate addresses reuse the same record. Only unread records can be corrected in place.
@Test @MainActor func telemetryAddressAndName() throws {
    let model = try navigationModel()
    let destination = try UpdaterIdentity().address
    model.editSavedNode()
    model.nodeDraft.address = destination
    #expect(!model.canSaveNode)
    model.panel = nil
    model.beginAdd()
    model.nodeDraft = NodeDraft(address: model.profile.identity, friendlyName: "Roof")
    model.add()
    #expect(model.page == .add)
    model.nodeDraft.address = destination.uppercased()
    model.add()
    model.stopRead()
    #expect(model.profile.nodes.count == 3)
    #expect(model.node.name == "Roof")
    #expect(model.node.id == destination)
    model.beginAdd()
    #expect(model.nodeDraft.friendlyName.isEmpty)
    model.nodeDraft.address = destination
    model.add()
    model.stopRead()
    #expect(model.profile.nodes.count == 3)
    #expect(model.node.name == "Roof")
    model.editSavedNode()
    model.nodeDraft.address = model.profile.nodes[0].id
    #expect(!model.canSaveNode)
    let corrected = try UpdaterIdentity().address
    model.nodeDraft.address = corrected
    #expect(model.canSaveNode)
    model.saveNode()
    #expect(model.reading)
    model.stopRead()
    #expect(model.node.id == corrected)
    #expect(model.node.name == "Roof")
    #expect(model.profile.nodes.count == 3)
}
