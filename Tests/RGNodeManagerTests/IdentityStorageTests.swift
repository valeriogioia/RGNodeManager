import Foundation
import Testing

@testable import RGNodeManager

/// Keep profiles, destinations and passphrases unique to each test. No production Keychain is used.
@MainActor struct IdentityStorageTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let password = UUID().uuidString
    var file: URL { folder.appendingPathComponent("profile.json") }
    var backup: URL { folder.appendingPathComponent("Updater.rgbackup") }

    /// Create a private working directory for one synthetic identity.
    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Reject Keychain access during file launches, unlock attempts and profile recovery.
    private func lockedManager() -> Manager {
        Manager(
            file: file, loadIdentity: {
                Issue.record("Unexpected updater lookup")
                return nil
            }, storeIdentity: { _ in Issue.record("Unexpected updater write") })
    }

    /// Cancelling a prompt or entering a short password must not create either a key or a profile.
    @Test func createAndUnlock() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = Manager(file: file, loadIdentity: { nil }, storeIdentity: { _ in Issue.record("Keychain write") })
        try model.selectIdentityStorage(.file)
        model.createIdentity { nil }
        #expect(model.profile.identity.isEmpty && model.issue.isEmpty)
        model.createIdentity { (backup, "short") }
        #expect(!model.issue.isEmpty && model.profile.identity.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

        model.createIdentity { (backup, password) }
        let encrypted = try Backup.read(from: backup)
        let key = try Backup.open(encrypted, password: password)
        #expect(model.profile.identity == key.address)
        let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.contains(password))
        #expect(!saved.contains(key.material.base64EncodedString()))
        #expect(try Profile.load(file).identityFile == backup.path)

        let next = lockedManager()
        #expect(next.identityStorage == .file && next.profile.identity.isEmpty && !next.canNavigate)
        #expect(next.expectedAddress == key.address)
        try next.unlockIdentity(from: backup, password: password)
        #expect(next.profile.identity == key.address && next.canNavigate)
    }

    /// Require the saved address even after a file move, and preserve the original profile until success.
    @Test func restoreAndRelocate() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try UpdaterIdentity()
        let other = try UpdaterIdentity()
        let model = Manager(file: file, loadIdentity: { nil }, storeIdentity: { _ in Issue.record("Keychain write") })
        try model.selectIdentityStorage(.file)
        model.imported = original
        model.restoreIdentity { nil }
        #expect(model.imported?.address == original.address && model.profile.identity.isEmpty)
        model.restoreIdentity { (backup, password) }
        #expect(model.imported == nil && model.profile.identity == original.address)
        model.profile.nodes = [Device(id: other.address, friendlyName: "Roof")]
        model.profile.releasePublicKey = String(repeating: "a", count: 64)
        try model.profile.persist(to: file)

        let moved = folder.appendingPathComponent("Moved.rgbackup")
        try FileManager.default.moveItem(at: backup, to: moved)
        let saved = try Data(contentsOf: file)
        let next = lockedManager()
        next.createIdentity()
        next.imported = other
        next.restoreIdentity()
        next.discardImport()
        #expect(throws: VaultError.self) { try next.selectIdentityStorage(.keychain) }
        #expect(throws: VaultError.self) { try next.unlockIdentity(from: backup, password: password) }
        #expect(throws: VaultError.self) { try next.unlockIdentity(from: moved, password: UUID().uuidString) }
        try Backup.save(Backup.seal(other, password: password), to: backup)
        #expect(throws: VaultError.self) { try next.unlockIdentity(from: backup, password: password) }
        #expect(next.profile.identity.isEmpty && !next.canNavigate)
        #expect(try Data(contentsOf: file) == saved)

        try next.unlockIdentity(from: moved, password: password)
        let recovered = try Profile.load(file)
        #expect(recovered.identity == original.address && recovered.identityFile == moved.path)
        #expect(recovered.nodes.first?.friendlyName == "Roof")
        #expect(recovered.releasePublicKey == model.profile.releasePublicKey)
    }

    /// Copy an existing updater without losing an Add node draft, replacing another key or deleting either copy.
    @Test func changeStorage() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try UpdaterIdentity()
        var stored: UpdaterIdentity? = original
        let model = Manager(file: file, loadIdentity: { stored }, storeIdentity: { _ in Issue.record("Key replaced") })
        model.profile.configured = true
        model.profile.link.mode = .instance
        model.beginAdd()
        model.nodeDraft.friendlyName = "Roof"
        try model.selectIdentityStorage(.file) { nil }
        #expect(model.identityStorage == .keychain && model.profile.identityFile == nil)
        try model.selectIdentityStorage(.file) { (backup, password) }
        #expect(model.identityStorage == .file && model.page == .add && model.nodeDraft.friendlyName == "Roof")
        #expect(stored?.material == original.material)
        let encrypted = try Backup.read(from: backup)
        #expect(try Backup.open(encrypted, password: password).material == original.material)

        stored = try UpdaterIdentity()
        #expect(throws: VaultError.self) { try model.selectIdentityStorage(.keychain) }
        #expect(try Profile.load(file).identityFile == backup.path)
        stored = original
        try model.selectIdentityStorage(.keychain)
        #expect(model.identityStorage == .keychain && model.profile.identity == original.address)
        #expect(try Profile.load(file).identityFile == nil)
        #expect(try Backup.read(from: backup) == encrypted)
    }

    /// Retry after a failed save, then explicitly switch a file-only user to an empty Keychain.
    @Test func retryFileAndSaveToKeychain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var stored: UpdaterIdentity?
        let model = Manager(file: file, loadIdentity: { stored }, storeIdentity: { stored = $0 })
        try model.selectIdentityStorage(.file)
        let existing = Data("Already here".utf8)
        try existing.write(to: backup)
        model.createIdentity { (backup, password) }
        #expect(!model.issue.isEmpty && model.profile.identity.isEmpty && stored == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: backup) == existing)
        let destination = folder.appendingPathComponent("New.rgbackup")
        model.createIdentity { (destination, password) }
        #expect(stored == nil && model.profile.identityFile == destination.path)
        try model.selectIdentityStorage(.keychain)
        let key = try #require(stored)
        #expect(try Backup.open(Backup.read(from: destination), password: password).material == key.material)
        #expect(try Profile.load(file).identityFile == nil)
    }

    /// Refuse existing paths, symlinks, raw unlocks and truncated backups even during explicit import.
    @Test func exclusiveFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try UpdaterIdentity()
        let encrypted = try Backup.seal(key, password: password)
        try Backup.save(encrypted, to: backup)
        #expect(throws: VaultError.self) { try Backup.save(encrypted, to: backup) }
        let alias = folder.appendingPathComponent("Link.rgbackup")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: backup)
        #expect(throws: VaultError.self) { try Backup.save(encrypted, to: alias) }
        #expect(throws: VaultError.self) { try Backup.read(from: alias) }
        #expect(try Backup.read(from: backup) == encrypted)
        let raw = folder.appendingPathComponent("Raw")
        let fixture = Data(repeating: 1, count: 64)
        try fixture.write(to: raw)
        #expect(throws: VaultError.self) { try Backup.read(from: raw) }
        #expect(try Backup.read(from: raw, allowRaw: true) == fixture)
        try encrypted.prefix(64).write(to: backup)
        #expect(throws: VaultError.self) { try Backup.read(from: backup, allowRaw: true) }
    }

    /// Neither a mismatched legacy Keychain item nor a damaged file profile may reset saved nodes.
    @Test func rejectUnrelatedUpdater() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try UpdaterIdentity()
        let unrelated = try UpdaterIdentity()
        var profile = Profile(identity: key.address, nodes: [Device(id: unrelated.address)])
        try profile.persist(to: file)
        let next = Manager(file: file, loadIdentity: { unrelated }, storeIdentity: { _ in Issue.record("Key replaced") })
        #expect(next.profile.identity.isEmpty && !next.canNavigate)
        #expect(try Profile.load(file).identity == key.address)
        profile.identityFile = "relative-path.rgbackup"
        try profile.persist(to: file)
        let saved = try Data(contentsOf: file)
        let malformed = lockedManager()
        malformed.createIdentity()
        #expect(malformed.profileUnavailable && !malformed.canNavigate)
        #expect(try Data(contentsOf: file) == saved)
    }
}
