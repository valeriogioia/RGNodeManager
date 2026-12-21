import CryptoKit
import Darwin
import Foundation

/// A verified public value for the board's Release key field. No signing material is stored here.
struct ReleasePublicKey: Equatable, Sendable {
    let hex: String

    /// Accept only a nonzero, 32-byte hexadecimal public key.
    init?(_ value: String) {
        guard value.utf8.count == 64, value.allSatisfy({ $0.isASCII && $0.isHexDigit }),
            value.contains(where: { $0 != "0" })
        else { return nil }
        hex = value.lowercased()
    }
}

enum ReleaseKeyError: LocalizedError {
    case unavailable, invalid, generation, password, fileExists, write, timeout, mismatch

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Open the complete RGNode Manager app to manage release keys."
        case .invalid: return "Check the passphrase and choose an encrypted Ed25519 release key file."
        case .generation: return "Could not generate and verify the encrypted release key."
        case .password: return "Use at least 12 characters, up to 1,023 UTF-8 bytes."
        case .fileExists: return "Choose a new filename to avoid replacing an existing backup."
        case .write: return "Could not save the release key. Check your destination and try again."
        case .timeout: return "The key operation timed out. Check the file and try again."
        case .mismatch:
            return "The signing key does not match your release public key. Choose the matching backup or change the key in Identity & release key."
        }
    }
}

/// A checked credential for a single operation. Only its public value belongs in the profile.
struct UnlockedReleaseKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let publicKey: ReleasePublicKey
    let signer: Curve25519.Signing.PrivateKey?
    var description: String { publicKey.hex }
    var debugDescription: String { description }

    /// Validate the seed against its advertised public value regardless of where it was stored.
    init(publicKey: ReleasePublicKey, seed: Data?) throws {
        self.publicKey = publicKey
        guard let seed else {
            signer = nil
            return
        }
        guard seed.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        else { throw ReleaseKeyError.invalid }
        let derived = key.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
        guard derived == publicKey.hex else { throw ReleaseKeyError.mismatch }
        signer = key
    }

    /// Refuse a different backup when a release public key has already been selected.
    func signingKey(matching expected: ReleasePublicKey?) throws -> Curve25519.Signing.PrivateKey {
        guard expected == nil || expected == publicKey else { throw ReleaseKeyError.mismatch }
        guard let signer else { throw ReleaseKeyError.invalid }
        return signer
    }
}

/// Run the bundled PKCS#8 implementation in an independent process with no Reticulum session.
struct ReleaseKeyTool: Sendable {
    let executable: URL
    private static let limit = 4096

    private struct Request: Encodable {
        let operation: String
        let password: String
        let backup: Data?
        let forSigning: Bool
    }

    private struct Response: Decodable {
        let publicKey: String
        let backup: Data?
        let seed: Data?

        /// A public-only request must never receive signing material.
        func checked(forSigning: Bool) throws -> UnlockedReleaseKey {
            guard let key = ReleasePublicKey(publicKey), (seed != nil) == forSigning
            else { throw ReleaseKeyError.invalid }
            return try UnlockedReleaseKey(publicKey: key, seed: seed)
        }
    }

    /// Use the signed bundle's helper or an explicitly supplied executable for integration tests.
    init(executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Radio/Radio")) {
        self.executable = executable
    }

    /// Expose the key only after its encrypted backup has been successfully written.
    func generate(to url: URL, password: String, forSigning: Bool = false) throws -> UnlockedReleaseKey {
        guard password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 else {
            throw ReleaseKeyError.password
        }
        let response = try perform(Request(operation: "generate", password: password, backup: nil, forSigning: forSigning))
        let key = try response.checked(forSigning: forSigning)
        guard let backup = response.backup,
            backup.count <= Self.limit, backup.starts(with: Data("-----BEGIN ENCRYPTED PRIVATE KEY-----".utf8))
        else { throw ReleaseKeyError.generation }
        try Self.save(backup, to: url)
        return key
    }

    /// Recover the public value and request a private signer only for an explicit signing operation.
    func restore(from url: URL, password: String, forSigning: Bool = false) throws -> UnlockedReleaseKey {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...Self.limit).contains(size) else {
            throw ReleaseKeyError.invalid
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Self.limit + 1), data.count == size,
            data.starts(with: Data("-----BEGIN ENCRYPTED PRIVATE KEY-----".utf8))
        else { throw ReleaseKeyError.invalid }
        let response = try perform(Request(operation: "restore", password: password, backup: data, forSigning: forSigning))
        guard response.backup == nil else { throw ReleaseKeyError.invalid }
        return try response.checked(forSigning: forSigning)
    }

    /// Create an owner-only file without replacing an older backup or following a symlink.
    private static func save(_ encrypted: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? ReleaseKeyError.fileExists : ReleaseKeyError.write }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: encrypted)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw ReleaseKeyError.write
        }
    }

    /// Pass credentials through stdin only, with bounded input, output and runtime.
    private func perform(_ request: Request) throws -> Response {
        guard (1...1023).contains(request.password.utf8.count), !request.password.utf8.contains(0) else {
            throw ReleaseKeyError.password
        }
        var input = try JSONEncoder().encode(request)
        defer { input.resetBytes(in: 0..<input.count) }
        guard input.count <= 16_384 else { throw ReleaseKeyError.invalid }
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        child.executableURL = executable
        child.arguments = ["--release-key"]
        child.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "TMPDIR", "LANG", "LC_ALL", "PATH"].contains($0.key)
        }
        let writer = stdin.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw ReleaseKeyError.unavailable }
        do { try child.run() } catch { throw ReleaseKeyError.unavailable }
        let timeout = DispatchWorkItem {
            if child.isRunning { child.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer {
            timeout.cancel()
            try? writer.close()
            try? stdout.fileHandleForReading.close()
            if child.isRunning { child.terminate() }
        }
        try writer.write(contentsOf: input)
        try writer.close()
        var output = Data()
        defer { output.resetBytes(in: 0..<output.count) }
        while let chunk = try stdout.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
            output.append(chunk)
            guard output.count <= 8192 else { throw ReleaseKeyError.invalid }
        }
        child.waitUntilExit()
        if child.terminationReason == .uncaughtSignal { throw ReleaseKeyError.timeout }
        guard child.terminationStatus == 0, let response = try? JSONDecoder().decode(Response.self, from: output)
        else { throw request.backup == nil ? ReleaseKeyError.generation : ReleaseKeyError.invalid }
        return response
    }
}
