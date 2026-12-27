import Darwin
import Foundation
import Testing

@testable import RGNodeManager

/// Generate a fresh working directory without using the user's profile.
private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Check that a backup restores the original address, including after a file round trip.
@Test func authenticatedBackup() throws {
    let identity = try UpdaterIdentity()
    let password = UUID().uuidString
    let encrypted = try Backup.seal(identity, password: password)
    #expect(encrypted.count == Backup.size)
    #expect(validHash(identity.address))
    #expect(try Backup.open(encrypted, password: password).address == identity.address)
    #expect(try Backup.seal(identity, password: password) != encrypted)
    #expect(throws: VaultError.self) { try Backup.open(encrypted, password: UUID().uuidString) }
    var corrupted = encrypted
    corrupted[24] ^= 1
    #expect(throws: VaultError.self) { try Backup.open(corrupted, password: password) }
    #expect(throws: VaultError.self) { try Backup.seal(identity, password: "") }
    #expect(throws: VaultError.self) { try UpdaterIdentity(material: Data(count: 63)) }
}

/// Validate manual entries before they reach the TCP and serial interfaces.
@Test func validation() {
    #expect(!LinkConfig().valid)
    #expect(Gateway(host: "127.0.0.1").valid)
    #expect(Gateway(host: "::1").valid)
    #expect(!Gateway(host: "256.1.1.1").valid)
    #expect(!Gateway(host: "bad\nother=true").valid)
    #expect(!Gateway(host: "localhost", port: "65536").valid)
    #expect(!LinkConfig(servers: [Gateway(host: "LocalHost"), Gateway(host: "localhost")]).valid)
    #expect(LinkConfig(servers: [Gateway(host: "localhost"), Gateway(host: "localhost", port: "4243")]).valid)
    #expect(LinkConfig(mode: .usb, usb: "/dev/cu.usbserial").valid)
    #expect(!LinkConfig(mode: .usb, usb: "/dev/cu.a/other").valid)
    #expect(!LinkConfig(mode: .usb, usb: "/dev/cu.usbserial", usbFreq: "1e3").valid)
    #expect(LinkConfig(mode: .instance).valid)
}

/// Cover unit conversions, bounds and encoded lengths used in the review sheet.
@Test func fieldLimits() throws {
    #expect(Set(fields.map(\.id)).count == 53)
    let frequency = try #require(fields.first { $0.id == "freq" })
    #expect(frequency.error("868.123456") == nil)
    #expect(frequency.error("868.1234567") != nil)
    #expect(frequency.error("nan") != nil)
    #expect(frequency.size("868.0") == 6)
    let address = try #require(fields.first { $0.id == "requester1" })
    #expect(address.size("") == 2)
    #expect(address.size(String(repeating: "0", count: 32)) == 18)
    let ssid = try #require(fields.first { $0.id == "ssid" })
    #expect(ssid.size("à") == 4)
    #expect(ssid.error(String(repeating: "à", count: 17)) != nil)
    #expect(ssid.error("x\n") != nil)
}

/// Simulate relaunch, a missing key and restoration without accessing Keychain.
@Test @MainActor func persistence() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("profile.json")
    var stored: UpdaterIdentity?
    let first = Manager(file: file, loadIdentity: { nil }, storeIdentity: { stored = $0 })
    #expect(first.page == .welcome)
    first.createIdentity()
    let identity = try #require(stored)
    #expect(first.page == .welcome)
    #expect(first.profile.identity == identity.address)
    first.openConnection()
    #expect(first.page == .connection)
    let profile = try Data(contentsOf: file)
    #expect(profile.range(of: identity.material) == nil)
    #expect(!String(decoding: profile, as: UTF8.self).contains(identity.material.base64EncodedString()))
    let second = Manager(file: file, loadIdentity: { stored }, storeIdentity: { _ in Issue.record("Key replaced") })
    #expect(second.profile.identity == identity.address)
    #expect(second.page == .welcome)
    let recover = Manager(file: file, loadIdentity: { nil }, storeIdentity: { stored = $0 })
    recover.createIdentity()
    #expect(!recover.issue.isEmpty)
    recover.imported = try UpdaterIdentity()
    recover.restoreIdentity()
    #expect(recover.profile.identity.isEmpty)
    recover.imported = identity
    recover.restoreIdentity()
    #expect(recover.profile.identity == identity.address)
    #expect(recover.imported == nil)
}

/// Cached data and unsupported fields must stay read-only. Secrets must never appear in JSON.
@Test @MainActor func draftsAndRedaction() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("profile.json")
    let model = Manager(file: nil, loadIdentity: { try UpdaterIdentity() }, storeIdentity: { _ in })
    model.profile.nodes = [Device(id: try UpdaterIdentity().address, settings: ["ssid": "cached"])]
    model.edit("ssid", "unsent")
    #expect(model.changes.isEmpty)
    let sensitive = UUID().uuidString
    model.merge(
        EngineReply(
            id: "", event: "progress", values: ["ssid": "live", "wifiPassword": sensitive], unsupported: ["ble"]))
    model.edit("ble", "Enabled")
    #expect(model.changes.isEmpty)
    #expect(model.node.settings["wifiPassword"] == "set")
    #expect(model.value("wifiPassword").isEmpty)
    model.edit("wifiPassword", "")
    #expect(model.changes.isEmpty)
    model.edit("ssid", "updated")
    #expect(model.readyToSend)
    #expect(!model.canNavigate)
    model.phase = .waiting
    #expect(!model.readyToSend)
    model.stopRead()
    #expect(model.phase == .paused)
    #expect(model.value("ssid") == "updated")
    model.profile.nodes[0].settings["passphrase"] = sensitive
    try model.profile.persist(to: file)
    let saved = try String(contentsOf: file, encoding: .utf8)
    #expect(!saved.contains(sensitive))
    #expect(!saved.contains("updated"))
    #expect(try Profile.load(file).nodes[0].settings["passphrase"] == "set")
}

/// Open a listening socket bound exclusively to an ephemeral loopback port.
private func makeListener() throws -> (Int32, Gateway) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    try #require(fd >= 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(address.sin_len)
    let result = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
            guard Darwin.bind(fd, raw, length) == 0, listen(fd, 8) == 0 else { return Int32(-1) }
            return getsockname(fd, raw, &length)
        }
    }
    try #require(result == 0)
    return (fd, Gateway(host: "127.0.0.1", port: String(UInt16(bigEndian: address.sin_port))))
}

/// Verify the app's TCP probe against an actual loopback listener.
@Test @MainActor func tcpHandshake() async throws {
    let (fd, server) = try makeListener()
    defer { Darwin.close(fd) }
    let probe = try #require(TCPProbe(server: server))
    guard case .ready(let elapsed) = await probe.run() else {
        Issue.record("Loopback TCP probe failed")
        return
    }
    #expect(elapsed > 0)
}

/// In packaging jobs, validate the embedded RNS identity derivation and private pipe.
@Test @MainActor func packagedRuntime() async throws {
    guard let path = ProcessInfo.processInfo.environment["RGNODE_TEST_ENGINE"] else { return }
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (fd, server) = try makeListener()
    defer { Darwin.close(fd) }
    let client = EngineClient(storage: directory, executable: URL(fileURLWithPath: path))
    defer { client.shutdown() }
    let key = try UpdaterIdentity()
    let link = LinkConfig(servers: [server])
    try await client.connect(identity: key, link: link) { _ in }
    var receivedNames = false
    client.requestNames([String(repeating: "a", count: 32)], updater: key.address, link: link) { reply in
        receivedNames = reply.values?.isEmpty == true
    }
    do {
        _ = try await client.request(EngineCommand(op: "read", node: "invalid", keys: ["name"]))
        Issue.record("Invalid destination accepted")
    } catch EngineFailure.rejected(let message) {
        #expect(message.contains("address"))
    }
    #expect(receivedNames)
}
