import CryptoKit
import Darwin
import Foundation
import MachO
import Security

extension UpdateInstaller {
    static let archiveLimit = 128 * 1024 * 1024

    /// A missing or malformed build-time pin disables unattended installation.
    var signingKey: Curve25519.Signing.PublicKey? {
        guard let publicKey, publicKey.utf8.count == 44, let bytes = Data(base64Encoded: publicKey),
              bytes.count == 32, bytes.base64EncodedString() == publicKey else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: bytes)
    }

    /// Bind the exact canonical version, architecture-specific filename and ZIP digest to the app key.
    func authenticate(_ archive: Data, _ manifest: Manifest) throws {
        guard !archive.isEmpty, archive.count <= Self.archiveLimit, let key = signingKey,
              let local = GitHubReleases.version("v" + version), let next = GitHubReleases.version(manifest.tag),
              local.lexicographicallyPrecedes(next), manifest.checksum.utf8.count == 64,
              manifest.signature.count == 64 else { throw Failure.verification }
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let message = "RGNode Manager update v1\n\(manifest.tag)\n\(AppRelease.archive)\n\(digest)\n"
        guard digest == manifest.checksum, key.isValidSignature(manifest.signature, for: Data(message.utf8))
        else { throw Failure.verification }
    }

    /// Never replace a translocated, read-only, administrator-owned or unrelated application.
    func checkDestination() throws {
        var info = stat()
        guard bundle.pathExtension == "app", !bundle.pathComponents.contains("AppTranslocation"),
              lstat(bundle.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
        else { throw Failure.location }
        try checkInfo(bundle, tag: "v" + version)
    }

    /// Only call ditto with authenticated bytes in a fresh, private directory.
    func extract(_ zip: URL, to folder: URL, tag: String) throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
        let children = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard children == ["RGNode Manager.app"] else { throw Failure.verification }
        let app = folder.appending(component: "RGNode Manager.app")
        try checkTree(app)
        try checkInfo(app, tag: tag)
        let radio = app.appending(path: "Contents/Resources/Radio/Radio")
        try checkExecutable(app.appending(path: "Contents/MacOS/RGNodeManager"))
        try checkExecutable(radio)
        try run("/usr/bin/codesign", ["--verify", "--strict", radio.path])
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try checkSigner(app)
        return app
    }

    /// Require the app metadata and update pin to survive the upgrade unchanged.
    private func checkInfo(_ app: URL, tag: String) throws {
        let data = try read(app.appending(path: "Contents/Info.plist"), limit: 65_536)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "org.gioia.rgnodemanager",
              info["CFBundlePackageType"] as? String == "APPL",
              info["CFBundleExecutable"] as? String == "RGNodeManager",
              info["CFBundleShortVersionString"] as? String == String(tag.dropFirst()),
              let publicKey, info["RGNodeUpdatePublicKey"] as? String == publicKey,
              let minimum = info["LSMinimumSystemVersion"] as? String
        else { throw Failure.verification }
        let parts = minimum.split(separator: ".", omittingEmptySubsequences: false)
        var numbers = parts.compactMap { UInt16($0).map(Int.init) }
        guard (1...3).contains(parts.count), numbers.count == parts.count,
              numbers.map(String.init).joined(separator: ".") == minimum else { throw Failure.incompatible }
        numbers += [0, 0]
        let required = OperatingSystemVersion(majorVersion: numbers[0], minorVersion: numbers[1], patchVersion: numbers[2])
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else { throw Failure.incompatible }
    }

    /// The release layout contains only directories and regular, unlinked files.
    private func checkTree(_ app: URL) throws {
        var info = stat()
        var failed = false
        guard lstat(app.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [],
                errorHandler: { _, _ in
                    failed = true
                    return false
                }) else { throw Failure.verification }
        var remaining = 768 * 1024 * 1024
        var count = 0
        for case let file as URL in files {
            count += 1
            guard count <= 20_000, lstat(file.path, &info) == 0 else { throw Failure.verification }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: break
            case S_IFREG:
                guard info.st_size <= remaining, info.st_nlink == 1,
                      info.st_mode & (S_ISUID | S_ISGID) == 0 else { throw Failure.verification }
                remaining -= Int(info.st_size)
            default: throw Failure.verification
            }
        }
        guard !failed else { throw Failure.verification }
    }

    /// The release tool produces thin, executable Apple Silicon Mach-O files.
    private func checkExecutable(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              FileManager.default.isExecutableFile(atPath: url.path) else { throw Failure.incompatible }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = MemoryLayout<mach_header_64>.size
        guard let data = try file.read(upToCount: size), data.count == size else { throw Failure.incompatible }
        let header = data.withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        guard header.magic == MH_MAGIC_64, header.cputype == CPU_TYPE_ARM64, header.filetype == MH_EXECUTE
        else { throw Failure.incompatible }
    }

    /// Enforce the installed Developer ID requirement and team in addition to the Ed25519 pin.
    private func checkSigner(_ app: URL) throws {
        let (host, current) = try signingInfo(bundle)
        guard let flags = current[kSecCodeInfoFlags as String] as? UInt32 else { throw Failure.verification }
        if SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) { return }
        let (update, candidate) = try signingInfo(app)
        var requirement: SecRequirement?
        guard let team = current[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              candidate[kSecCodeInfoTeamIdentifier as String] as? String == team,
              SecCodeCopyDesignatedRequirement(host, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(update, [], requirement) == errSecSuccess else { throw Failure.verification }
    }

    /// Retrieve the code signing identity without parsing localized command output.
    private func signingInfo(_ app: URL) throws -> (SecStaticCode, [String: Any]) {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any] else { throw Failure.verification }
        return (code, values)
    }

    /// Run fixed system tools directly, without a shell or arguments from release metadata.
    private func run(_ tool: String, _ arguments: [String]) throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.verification }
    }
}
