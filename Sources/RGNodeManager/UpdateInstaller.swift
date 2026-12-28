import CryptoKit
import Darwin
import Foundation

/// Keep app updates separate from the user's profile, updater identity and firmware keys.
struct UpdateInstaller: Sendable {
    static let live: UpdateInstaller = {
        let app = Bundle.main
        let path = app.bundleURL.standardizedFileURL.path
        let id = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return UpdateInstaller(
            bundle: app.bundleURL, version: app.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            publicKey: app.infoDictionary?["RGNodeUpdatePublicKey"] as? String,
            storage: URL.applicationSupportDirectory.appending(component: "org.rgnode.manager.updates-\(id)"))
    }()

    enum Failure: LocalizedError {
        case verification, incompatible, location, locked, restart, recovery
        var errorDescription: String? {
            switch self {
            case .verification: return "The app update could not be verified. Download it again from Releases."
            case .incompatible: return "This update is incompatible with this installation or macOS version."
            case .location: return "Can’t replace this copy of RGNode Manager. Install the update manually from Releases."
            case .locked: return "Another copy of RGNode Manager is updating this app. Try again later."
            case .restart: return "Couldn’t open the update. The previous app has been restored."
            case .recovery: return "Couldn’t restart or restore the app. Reinstall RGNode Manager from Releases."
            }
        }
    }

    /// The public key always comes from the running app. Never store it with the download.
    struct Manifest: Codable {
        let tag: String
        let checksum: String
        let signature: Data
    }

    /// After exec, retain the previous bundle until the new app opens its first window.
    private struct Receipt: Codable {
        let tag: String
        let id: UUID
    }

    let bundle: URL
    let version: String
    let publicKey: String?
    private let storage: URL
    private let relaunch: @Sendable (URL) throws -> Void
    private var pending: URL { storage.appending(component: "Pending") }
    private var receipt: URL { storage.appending(component: "Installed.json") }
    var configured: Bool { signingKey != nil }

    /// Allow isolated bundle, storage and process boundaries for local tests.
    init(bundle: URL, version: String, publicKey: String?, storage: URL,
         relaunch: @escaping @Sendable (URL) throws -> Void = UpdateInstaller.execute) {
        self.bundle = bundle
        self.version = version
        self.publicKey = publicKey
        self.storage = storage
        self.relaunch = relaunch
    }

    /// Publish only a fully verified ZIP and its signed metadata. Never install during a running session.
    func stage(archive: Data, tag: String, checksum: String, signature: Data) throws {
        try Task.checkCancellation()
        let manifest = Manifest(tag: tag, checksum: checksum, signature: signature)
        try authenticate(archive, manifest)
        try checkDestination()
        try withLock {
            let draft = storage.appending(component: UUID().uuidString)
            try createPrivateDirectory(draft)
            defer { try? FileManager.default.removeItem(at: draft) }
            let zip = draft.appending(component: AppRelease.archive)
            try archive.write(to: zip, options: .withoutOverwriting)
            try JSONEncoder().encode(manifest).write(to: draft.appending(component: "Manifest.json"))
            let check = draft.appending(component: "Check")
            _ = try extract(zip, to: check, tag: tag)
            try FileManager.default.removeItem(at: check)
            try Task.checkCancellation()
            let flags = FileManager.default.fileExists(atPath: pending.path) ? RENAME_SWAP : RENAME_EXCL
            guard renamex_np(draft.path, pending.path, UInt32(flags)) == 0 else { throw Failure.location }
        }
    }

    /// Remove a queued update without touching a running installation or its backup.
    func discard() throws {
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        try withLock { try FileManager.default.removeItem(at: pending) }
    }

    /// Reopen the installed app, never an executable taken directly from the download.
    func reopen() throws {
        try checkDestination()
        guard isPrivateDirectory(pending) else { throw Failure.location }
        let process = Process()
        process.executableURL = bundle.appending(path: "Contents/MacOS/RGNodeManager")
        process.arguments = ["--wait-for-manager", String(getpid())]
        try process.run()
    }

    /// Wait only for our own parent. A stalled quit must not create a second active session.
    static func waitForPreviousManager() -> Bool {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == "--wait-for-manager",
              let parent = pid_t(arguments[2]), parent > 1 else { return true }
        let deadline = ContinuousClock.now + .seconds(30)
        while getppid() == parent {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }

    /// Called only by the pre-UI entry point. Claim the download once so a failed update never loops.
    func applyOnLaunch() -> String? {
        if let installed = installedReceipt {
            return "RGNode Manager \(installed.tag) was installed."
        }
        guard FileManager.default.fileExists(atPath: pending.path) else { return nil }
        do {
            try withLock {
                let (archive, tag) = try consumePending()
                try install(archive, tag: tag)
            }
            return nil
        } catch {
            return (error as? Failure ?? .verification).localizedDescription
        }
    }

    /// Authenticate a private copy and finish cleanup before exec replaces the process.
    private func consumePending() throws -> (Data, String) {
        let claimed = storage.appending(component: UUID().uuidString)
        guard renamex_np(pending.path, claimed.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure.location }
        defer { try? FileManager.default.removeItem(at: claimed) }
        guard isPrivateDirectory(claimed) else { throw Failure.verification }
        let metadata = try read(claimed.appending(component: "Manifest.json"), limit: 4096)
        let manifest = try JSONDecoder().decode(Manifest.self, from: metadata)
        let archive = try read(claimed.appending(component: AppRelease.archive), limit: Self.archiveLimit)
        try authenticate(archive, manifest)
        return (archive, manifest.tag)
    }

    /// Retire the backup only from the matching version, after a successful launch.
    func markSuccessfulLaunch() {
        guard let installed = installedReceipt else { return }
        try? withLock {
            let backup = workspace(installed.id)
            if isPrivateDirectory(backup) { try FileManager.default.removeItem(at: backup) }
            try FileManager.default.removeItem(at: receipt)
        }
    }

    /// Accept only a receipt for this exact running release, never a path from disk.
    private var installedReceipt: Receipt? {
        guard isPrivateDirectory(storage), let data = try? read(receipt, limit: 1024),
              let installed = try? JSONDecoder().decode(Receipt.self, from: data),
              installed.tag == "v" + version, GitHubReleases.version(installed.tag) != nil
        else { return nil }
        return installed
    }

    /// Keep both sides of the atomic exchange on the same volume.
    private func workspace(_ id: UUID) -> URL {
        bundle.deletingLastPathComponent().appending(component: ".org.rgnode.manager.update-\(id.uuidString)")
    }

    /// Extract a fresh copy of the authenticated bytes, never a previously unpacked directory.
    private func install(_ archive: Data, tag: String) throws {
        try checkDestination()
        let transaction = Receipt(tag: tag, id: UUID())
        let work = workspace(transaction.id)
        try createPrivateDirectory(work)
        var keepBackup = false
        defer { if !keepBackup { try? FileManager.default.removeItem(at: work) } }
        let zip = work.appending(component: AppRelease.archive)
        try archive.write(to: zip, options: .withoutOverwriting)
        let next = try extract(zip, to: work.appending(component: "Extracted"), tag: tag)
        try FileManager.default.removeItem(at: zip)
        try JSONEncoder().encode(transaction).write(to: receipt, options: .atomic)
        defer { if !keepBackup { try? FileManager.default.removeItem(at: receipt) } }
        guard renamex_np(bundle.path, next.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.location }
        keepBackup = true
        do {
            try relaunch(bundle.appending(path: "Contents/MacOS/RGNodeManager"))
        } catch {
            guard renamex_np(bundle.path, next.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.recovery }
            keepBackup = false
            throw Failure.restart
        }
    }

    /// Keep Launch Services' process and arguments. Only a failed exec returns.
    private static func execute(_ binary: URL) throws {
        execv(binary.path, CommandLine.unsafeArgv)
        throw Failure.restart
    }

    /// Serialize staging, cancellation and startup across processes. Release the lock at exec.
    private func withLock(_ body: () throws -> Void) throws {
        if !FileManager.default.fileExists(atPath: storage.path) { try createPrivateDirectory(storage) }
        guard isPrivateDirectory(storage) else { throw Failure.location }
        let fd = open(storage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.location }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.locked }
        // A concurrent process launch can briefly retain a duplicate descriptor.
        defer { _ = flock(fd, LOCK_UN) }
        try body()
    }

    /// Fail closed on pre-existing paths, symlinks or shared directories.
    private func createPrivateDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0, isPrivateDirectory(url) else { throw Failure.location }
    }

    /// Check the directory itself before reading or removing anything underneath it.
    private func isPrivateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    /// Reject links, devices, named pipes, oversized files and short reads.
    func read(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.verification }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count == info.st_size
        else { throw Failure.verification }
        return bytes
    }
}
