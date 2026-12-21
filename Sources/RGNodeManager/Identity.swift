import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

/// A Reticulum updater identity. Never serialize this type into the application profile.
struct UpdaterIdentity: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let material: Data
    let address: String
    var description: String { address }
    var debugDescription: String { address }

    /// Generate two independent keys in the byte order used by RNS.Identity.to_file.
    init() throws {
        try self.init(
            material: Curve25519.KeyAgreement.PrivateKey().rawRepresentation
                + Curve25519.Signing.PrivateKey().rawRepresentation)
    }

    /// Validate a local identity and derive its lxmf.delivery destination, not just its identity hash.
    init(material: Data) throws {
        guard material.count == 64 else { throw VaultError.invalid }
        let x = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: material.prefix(32))
        let ed = try Curve25519.Signing.PrivateKey(rawRepresentation: material.suffix(32))
        let publicBytes = x.publicKey.rawRepresentation + ed.publicKey.rawRepresentation
        let identityHash = Data(SHA256.hash(data: publicBytes).prefix(16))
        let aspect = Data(SHA256.hash(data: Data("lxmf.delivery".utf8)).prefix(10))
        self.address = SHA256.hash(data: aspect + identityHash).prefix(16).map { String(format: "%02x", $0) }.joined()
        self.material = material
    }
}

enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case missing, invalid, derivation, passphrase
    case mismatch, keychainConflict, fileExists, read, write, profile
    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "Keychain access failed (\(status)). Unlock your login keychain and try again."
        case .missing: return "The saved identity is unavailable. Restore its backup to continue."
        case .invalid: return "Invalid identity, damaged backup or incorrect passphrase."
        case .derivation: return "Could not protect this backup."
        case .passphrase: return "Use at least 12 characters and enter the same passphrase twice."
        case .mismatch: return "This identity does not match your saved updater address."
        case .keychainConflict: return "Keychain contains a different updater. Neither identity was changed."
        case .fileExists: return "Choose a new filename. Existing identity files can’t be replaced."
        case .read: return "Can’t open the identity file. Check its location and permissions or choose another copy."
        case .write: return "Could not save the encrypted identity. Choose a new file in a writable folder."
        case .profile: return "Could not save your storage choice. Keep any new backup and check Application Support permissions."
        }
    }
}

/// One storage choice applies to the updater shared by every saved node.
enum IdentityStorage { case keychain, file }

/// Request the destination before generating a new identity. Cancellation returns nil.
typealias IdentityFileChoice = () throws -> (url: URL, password: String)?

struct Vault {
    /// Identify only this application's local keychain item.
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.rgnode.manager.identity.v1",
            kSecAttrAccount as String: "LXMF updater",
        ]
    }

    /// Distinguish a missing key from an authorization or unlock failure.
    static func load() throws -> UpdaterIdentity? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = item as? Data else { throw VaultError.invalid }
        return try UpdaterIdentity(material: data)
    }

    /// Insert only, to avoid replacing a user's previous key if two copies run at once.
    static func insert(_ identity: UpdaterIdentity) throws {
        var request = query
        request[kSecValueData as String] = identity.material
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecAttrLabel as String] = "RGNode Manager updater"
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}

enum Backup {
    static let header = Data("RGNID01".utf8)
    static let size = header.count + 16 + 12 + 64 + 16

    /// Read a bounded regular file. Only explicit imports may accept raw Reticulum keys.
    static func read(from url: URL, allowRaw: Bool = false) throws -> Data {
        guard url.isFileURL else { throw VaultError.read }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw VaultError.read }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size == size || (allowRaw && info.st_size == 64),
            let data = try file.read(upToCount: size + 1), data.count == info.st_size
        else { throw VaultError.invalid }
        if data.count == 64 {
            guard url.pathExtension.lowercased() != "rgbackup", !data.starts(with: header) else {
                throw VaultError.invalid
            }
        } else if !data.starts(with: header) {
            throw VaultError.invalid
        }
        return data
    }

    /// Create a private backup exclusively, including when a symlink already occupies the destination.
    static func save(_ encrypted: Data, to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "rgbackup",
            encrypted.count == size, encrypted.starts(with: header)
        else { throw VaultError.write }
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? VaultError.fileExists : VaultError.write }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600 else {
                throw VaultError.write
            }
            try file.write(contentsOf: encrypted)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw VaultError.write
        }
    }

    /// Derive an AES key from a password and independent salt for each backup.
    private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = password.utf8CString.withUnsafeBufferPointer { characters in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), characters.baseAddress, characters.count - 1,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
        }
        guard status == kCCSuccess else { throw VaultError.derivation }
        return SymmetricKey(data: bytes)
    }

    /// Produce a versioned, authenticated backup with random salt and random AES-GCM nonce.
    static func seal(_ identity: UpdaterIdentity, password: String) throws -> Data {
        guard password.count >= 12 else { throw VaultError.passphrase }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let metadata = header + salt
        let box = try AES.GCM.seal(identity.material, using: derive(password, salt: salt), authenticating: metadata)
        guard let blob = box.combined else { throw VaultError.derivation }
        return metadata + blob
    }

    /// Authenticate the exact file layout before returning an identity.
    static func open(_ file: Data, password: String) throws -> UpdaterIdentity {
        guard file.count == size, file.starts(with: header) else { throw VaultError.invalid }
        let metadata = Data(file.prefix(header.count + 16))
        let key = try derive(password, salt: Data(metadata.suffix(16)))
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(metadata.count))
            return try UpdaterIdentity(material: AES.GCM.open(box, using: key, authenticating: metadata))
        } catch { throw VaultError.invalid }
    }
}
