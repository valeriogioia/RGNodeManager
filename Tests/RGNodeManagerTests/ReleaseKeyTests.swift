import CryptoKit
import Foundation
import Testing
@testable import RGNodeManager

/// Keep the board key distinct from an LXMF destination and reject malformed stored values.
@Test func publicReleaseKeyFormat() {
    let candidate = String(repeating: "A1", count: 32)
    #expect(ReleasePublicKey(candidate)?.hex == candidate.lowercased())
    #expect(!validHash(candidate))
    #expect(ReleasePublicKey(String(candidate.prefix(32))) == nil)
    #expect(ReleasePublicKey(String(repeating: "0", count: 64)) == nil)
    #expect(ReleasePublicKey(candidate + "\n") == nil)
    #expect(ReleasePublicKey(String(repeating: "g", count: 64)) == nil)
}

/// Migrate a profile created before release keys and reopen without a new identity.
@Test @MainActor func releaseKeyPersistence() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("profile.json")
    let identity = try UpdaterIdentity()
    let node = try UpdaterIdentity()
    var old = Profile(identity: identity.address, nodes: [Device(id: node.address)])
    try old.persist(to: file)
    #expect(try !String(contentsOf: file, encoding: .utf8).contains("releasePublicKey"))
    let manager = Manager(file: file, loadIdentity: { identity }, storeIdentity: { _ in Issue.record("Key replaced") })
    #expect(manager.profile.releasePublicKey == nil)
    let key = try #require(ReleasePublicKey(String(repeating: "1b", count: 32)))
    manager.rememberReleaseKey(key)
    let reopened = Manager(file: file, loadIdentity: { identity }, storeIdentity: { _ in Issue.record("Key replaced") })
    #expect(reopened.profile.releasePublicKey == key.hex)
    #expect(reopened.profile.identity == identity.address)
    #expect(reopened.node.id == node.address)
    old.releasePublicKey = "invalid"
    try old.persist(to: file)
    #expect(try Profile.load(file).releasePublicKey == nil)
}

/// Reuse a matching signing key without accessing a real Keychain, backup file or node.
@Test @MainActor func cachedFirmwareSigner() async throws {
    let identity = try UpdaterIdentity()
    let manager = Manager(file: nil, loadIdentity: { identity }, storeIdentity: { _ in Issue.record("Key replaced") })
    let signer = Curve25519.Signing.PrivateKey()
    let hex = signer.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    let expected = try #require(ReleasePublicKey(hex))
    manager.rememberReleaseKey(expected)
    let saved = try UnlockedReleaseKey(publicKey: expected, seed: signer.rawRepresentation)
    let key = try await manager.firmwareSigningKey { requested in
        #expect(requested == expected)
        return saved
    }
    let resolved = try #require(key)
    let message = Data(UUID().uuidString.utf8)
    let signature = try resolved.signature(for: message)
    #expect(signer.publicKey.isValidSignature(signature, for: message))
    let profile = try JSONEncoder().encode(manager.profile)
    #expect(!String(decoding: profile, as: UTF8.self).contains(signer.rawRepresentation.base64EncodedString()))
    #expect(!manager.managingKey)
    #expect(manager.profile.identity == identity.address)

    let different = try #require(ReleasePublicKey(String(repeating: "1b", count: 32)))
    #expect(throws: ReleaseKeyError.self) {
        try UnlockedReleaseKey(publicKey: different, seed: signer.rawRepresentation)
    }
    #expect(throws: ReleaseKeyError.self) { try UnlockedReleaseKey(publicKey: expected, seed: Data()) }
    #expect(throws: ReleaseKeyError.self) {
        try UnlockedReleaseKey(publicKey: expected, seed: nil).signingKey(matching: expected)
    }
    manager.rememberReleaseKey(different)
    do {
        _ = try await manager.firmwareSigningKey { _ in saved }
        Issue.record("Accepted another account’s signing key")
    } catch ReleaseKeyError.mismatch {}
    do {
        _ = try await manager.firmwareSigningKey { _ in throw VaultError.keychain(-1) }
        Issue.record("Ignored a Keychain failure")
    } catch VaultError.keychain(-1) {}
    #expect(!manager.managingKey)
    #expect(manager.profile.releasePublicKey == different.hex)
}

/// Check the packaged helper, encrypted output, restricted permissions and safe failure modes.
@Test func bundledReleaseKey() throws {
    guard let path = ProcessInfo.processInfo.environment["RGNODE_TEST_ENGINE"] else { return }
    let tool = ReleaseKeyTool(executable: URL(fileURLWithPath: path))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("release.key")
    let password = UUID().uuidString + "é"
    #expect(throws: ReleaseKeyError.self) { try tool.generate(to: file, password: "") }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    let key = try tool.generate(to: file, password: password, forSigning: true)
    let signer = try key.signingKey(matching: key.publicKey)
    let contents = try Data(contentsOf: file)
    #expect(contents.starts(with: Data("-----BEGIN ENCRYPTED PRIVATE KEY-----".utf8)))
    #expect(contents.range(of: Data(password.utf8)) == nil)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    let publicOnly = try tool.restore(from: file, password: password)
    #expect(publicOnly.publicKey == key.publicKey)
    #expect(publicOnly.signer == nil)
    let restored = try tool.restore(from: file, password: password, forSigning: true)
    let signingKey = try restored.signingKey(matching: key.publicKey)
    #expect(signingKey.publicKey.rawRepresentation == signer.publicKey.rawRepresentation)
    #expect(throws: ReleaseKeyError.self) { try tool.restore(from: file, password: UUID().uuidString) }
    #expect(throws: ReleaseKeyError.self) { try tool.generate(to: file, password: password) }
    #expect(try Data(contentsOf: file) == contents)
    let other = folder.appendingPathComponent("alias.key")
    try FileManager.default.createSymbolicLink(at: other, withDestinationURL: file)
    #expect(throws: ReleaseKeyError.self) { try tool.generate(to: other, password: password) }
    #expect(try Data(contentsOf: file) == contents)
    try Data(contents.prefix(50)).write(to: file)
    #expect(throws: ReleaseKeyError.self) { try tool.restore(from: file, password: password) }
}
