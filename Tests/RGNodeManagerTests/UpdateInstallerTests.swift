import CryptoKit
import Darwin
import Foundation
import Testing
@testable import RGNodeManager

/// Use only temporary bundles, disposable keys and an injected restart boundary.
struct UpdateInstallerTests {
    private let key = Curve25519.Signing.PrivateKey()
    private let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    private var pin: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private var bundle: URL { folder.appending(component: "Installed.app") }
    private var storage: URL { folder.appending(component: "Updates") }
    private var pending: URL { storage.appending(component: "Pending") }
    private var candidate: URL { folder.appending(path: "Release/RGNode Manager.app") }

    /// Build a tiny, inert Apple Silicon executable without accessing a user's installed app.
    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = folder.appending(component: "main.c")
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        try tool("clang", ["-target", "arm64-apple-macos14.0", source.path, "-o", folder.appending(component: "program").path])
        try makeBundle(bundle, version: "1.0.0")
        try makeBundle(candidate, version: "1.0.1")
    }

    /// Execute only local build, signing and ZIP tools.
    private func tool(_ name: String, _ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/" + name)
        task.arguments = arguments
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        try #require(task.terminationStatus == 0)
    }

    /// Construct just enough of a sealed bundle to exercise the production verifier.
    private func makeBundle(_ app: URL, version: String) throws {
        let radio = app.appending(path: "Contents/Resources/Radio/Radio")
        for file in [radio, app.appending(path: "Contents/MacOS/RGNodeManager")] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: folder.appending(component: "program"), to: file)
        }
        try tool("codesign", ["--force", "--sign", "-", radio.path])
        let info = [
            "CFBundleIdentifier": "org.gioia.rgnodemanager", "CFBundleExecutable": "RGNodeManager",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": version,
            "RGNodeUpdatePublicKey": pin, "LSMinimumSystemVersion": "14.0",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: app.appending(path: "Contents/Info.plist"))
        try tool("codesign", ["--force", "--sign", "-", app.path])
    }

    /// Simulate process replacement or an exec failure without running a downloaded binary.
    private func installer(version: String = "1.0.0", fail: Bool = false) -> UpdateInstaller {
        UpdateInstaller(bundle: bundle, version: version, publicKey: pin, storage: storage) { url in
            #expect(url.lastPathComponent == "RGNodeManager")
            if fail { throw CocoaError(.executableLoad) }
        }
    }

    /// Package the entire release directory, including any undesired siblings added by a test.
    private func archive() throws -> Data {
        let zip = folder.appending(component: UUID().uuidString + ".zip")
        try tool("ditto", ["-c", "-k", candidate.deletingLastPathComponent().path, zip.path])
        return try Data(contentsOf: zip)
    }

    /// Create a detached signature independently of the verification implementation.
    private func stage(_ data: Data, tag: String = "v1.0.1") throws {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let message = "RGNode Manager update v1\n\(tag)\nRGNode-Manager-macOS-arm64.zip\n\(hash)\n"
        try installer().stage(archive: data, tag: tag, checksum: hash, signature: key.signature(for: Data(message.utf8)))
    }

    /// Read the on-disk bundle independently of Foundation's bundle cache.
    private func installedVersion() throws -> String? {
        let data = try Data(contentsOf: bundle.appending(path: "Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        return plist?["CFBundleShortVersionString"]
    }

    /// Staging leaves the old app and identity untouched until startup. Success retires the backup.
    @Test func stageAndInstallOnce() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = folder.appending(component: "Profile.json")
        let contents = Data(UUID().uuidString.utf8)
        try contents.write(to: profile)
        let old = installer()
        #expect(old.configured)
        #expect(old.applyOnLaunch() == nil)
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        try stage(archive())
        #expect(try installedVersion() == "1.0.0")
        #expect(old.applyOnLaunch() == nil)
        #expect(try installedVersion() == "1.0.1")
        let new = installer(version: "1.0.1")
        #expect(new.applyOnLaunch()?.contains("v1.0.1") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".org.rgnode.manager.update-") })
        new.markSuccessfulLaunch()
        #expect(new.applyOnLaunch() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)
        #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".org.rgnode.manager.update-") })
        #expect(try Data(contentsOf: profile) == contents)
    }

    /// With no pending package the current copy must remain open.
    @Test func noRestartAfterDiscard() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let current = installer()
        try stage(archive())
        try current.discard()
        #expect(throws: UpdateInstaller.Failure.location) { try current.reopen() }
        #expect(try installedVersion() == "1.0.0")
    }

    /// A failed exec restores the original app and consumes the update.
    @Test func restartFailureRollsBack() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try stage(archive())
        #expect(installer(fail: true).applyOnLaunch()?.contains("restored") == true)
        #expect(try installedVersion() == "1.0.0")
        #expect(installer().applyOnLaunch() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)
    }

    /// Both the signed archive and bounded metadata must be checked again after a restart.
    @Test func changedPendingFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try archive()
        for (name, data) in [(AppRelease.archive, zip + Data([1])), ("Manifest.json", Data(repeating: 32, count: 4097))] {
            try stage(zip)
            try data.write(to: pending.appending(component: name))
            #expect(installer().applyOnLaunch()?.contains("verified") == true)
            #expect(try installedVersion() == "1.0.0")
            #expect(installer().applyOnLaunch() == nil)
        }
        try stage(zip)
        let external = folder.appending(component: "External.zip")
        try zip.write(to: external)
        let staged = pending.appending(component: AppRelease.archive)
        try FileManager.default.removeItem(at: staged)
        try FileManager.default.createSymbolicLink(at: staged, withDestinationURL: external)
        #expect(installer().applyOnLaunch()?.contains("verified") == true)
        #expect(try installedVersion() == "1.0.0")
        #expect(try Data(contentsOf: external) == zip)
    }

    /// A key, tag, digest or signature mismatch must fail before publishing an update.
    @Test func authenticatesManifest() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try archive()
        let hash = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        for tag in ["v0.9.9", "v1.0.0", "v1.00.1", "v1.0.1\n", "v1.0.2"] {
            #expect(throws: UpdateInstaller.Failure.self) { try stage(zip, tag: tag) }
        }
        let valid = try key.signature(for: Data("RGNode Manager update v1\nv1.0.1\nRGNode-Manager-macOS-arm64.zip\n\(hash)\n".utf8))
        for bad in [Data(), Data(repeating: 0, count: 64), valid + Data([0])] {
            #expect(throws: UpdateInstaller.Failure.self) {
                try installer().stage(archive: zip, tag: "v1.0.1", checksum: hash, signature: bad)
            }
        }
        #expect(throws: UpdateInstaller.Failure.self) {
            try installer().stage(archive: zip, tag: "v1.0.1", checksum: String(repeating: "0", count: 64), signature: valid)
        }
        for pin in [nil, "invalid", Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()] {
            let other = UpdateInstaller(bundle: bundle, version: "1.0.0", publicKey: pin, storage: storage)
            #expect(throws: UpdateInstaller.Failure.self) {
                try other.stage(archive: zip, tag: "v1.0.1", checksum: hash, signature: valid)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: pending.path))
    }

    /// Even a correctly authorized release must have the expected layout, app ID, pin, version and seal.
    @Test func rejectsInvalidBundles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let extra = candidate.deletingLastPathComponent().appending(component: "Other")
        try Data([1]).write(to: extra)
        #expect(throws: UpdateInstaller.Failure.self) { try stage(archive()) }
        try FileManager.default.removeItem(at: extra)
        let link = candidate.appending(path: "Contents/Resources/Alias")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "Radio/Radio")
        try tool("codesign", ["--force", "--sign", "-", candidate.path])
        #expect(throws: UpdateInstaller.Failure.self) { try stage(archive()) }
        try FileManager.default.removeItem(at: link)
        let file = candidate.appending(path: "Contents/Info.plist")
        let data = try Data(contentsOf: file)
        let info = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        for (name, value) in [("CFBundleIdentifier", "other.app"), ("RGNodeUpdatePublicKey", "other"),
                              ("CFBundleShortVersionString", "1.0.2"), ("LSMinimumSystemVersion", "65535.0")] {
            var changed = info
            changed[name] = value
            try PropertyListSerialization.data(fromPropertyList: changed, format: .xml, options: 0).write(to: file)
            try tool("codesign", ["--force", "--sign", "-", candidate.path])
            #expect(throws: UpdateInstaller.Failure.self) { try stage(archive()) }
        }
        try data.write(to: file)
        #expect(throws: UpdateInstaller.Failure.self) { try stage(archive()) }
        #expect(!FileManager.default.fileExists(atPath: pending.path))
    }

    /// A competing transaction must keep its lock and its queued package until it finishes.
    @Test func competingInstallerKeepsPendingUpdate() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try stage(archive())
        let owner = open(storage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try #require(owner >= 0)
        defer { close(owner) }
        try #require(flock(owner, LOCK_EX | LOCK_NB) == 0)
        let other = installer()
        #expect(other.applyOnLaunch() == UpdateInstaller.Failure.locked.localizedDescription)
        #expect(throws: UpdateInstaller.Failure.self) { try other.discard() }
        #expect(FileManager.default.fileExists(atPath: pending.path))
        #expect(try installedVersion() == "1.0.0")
        try #require(flock(owner, LOCK_UN) == 0)
        try other.discard()
        #expect(!FileManager.default.fileExists(atPath: pending.path))
    }

    /// Explicit cancellation never modifies the installed app or publishes a partial request.
    @Test func cancelAndDiscard() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try archive()
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try stage(zip) }
        }
        await canceled.value
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        try stage(zip)
        try stage(zip)
        try installer().discard()
        try installer().discard()
        #expect(installer().applyOnLaunch() == nil)
        #expect(try installedVersion() == "1.0.0")
    }
}
