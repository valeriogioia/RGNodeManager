import CryptoKit
import Foundation
import Security

/// Publisher-only helper. The app, engine and firmware signer use separate keys.
enum UpdateSigner {
    typealias Key = Curve25519.Signing.PrivateKey

    enum Failure: Error {
        case invalidRequest
        case missingKey
        case keyMismatch
        case keychain(OSStatus)
        case invalidKey
        case invalidSignature
    }

    #if !UPDATE_SIGNER_TESTS
    /// Keep a single local item for Manager updates, independent of all user identities.
    static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.rgnode.manager.app-updates.v1",
            kSecAttrAccount as String: "publisher-ed25519",
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// Limit reads and writes to the login keychain, even with a custom default keychain.
    static func loginKeychain() throws -> SecKeychain {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Keychains/login.keychain-db").path
        var keychain: SecKeychain?
        let status = SecKeychainOpen(path, &keychain)
        guard status == errSecSuccess, let keychain else { throw Failure.keychain(status) }
        return keychain
    }

    /// Only a missing item permits first-time setup. Denied access always stops the operation.
    static func load() throws -> Key? {
        var query = item
        query[kSecMatchSearchList as String] = [try loginKeychain()]
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, let key = try? Key(rawRepresentation: data) else {
            throw Failure.invalidKey
        }
        return key
    }

    /// Insert once. A duplicate or concurrent setup cannot replace the original key.
    static func add(_ key: Key) throws {
        var query = item
        query[kSecUseKeychain as String] = try loginKeychain()
        query[kSecAttrLabel as String] = "RGNode Manager app update signing key"
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = key.rawRepresentation
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }
    #endif

    /// Return only the public key or a signature over the exact update protocol.
    static func run(_ args: [String], read: () throws -> Key?, insert: (Key) throws -> Void) throws -> String {
        let setup = args.first == "setup" && (1...2).contains(args.count)
        let sign = args.count == 4 && args[0] == "sign"
            && args[2].wholeMatch(of: /v(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}/) != nil
            && args[3].wholeMatch(of: /[0-9a-f]{64}/) != nil
        guard setup || sign else { throw Failure.invalidRequest }
        let key: Key
        if let existing = try read() {
            key = existing
        } else {
            guard setup && args.count == 1 else { throw Failure.missingKey }
            key = Key()
            try insert(key)
        }
        let pin = key.publicKey.rawRepresentation.base64EncodedString()
        guard args.count == 1 || args[1] == pin else { throw Failure.keyMismatch }
        if setup { return pin }
        let message = Data("RGNode Manager update v1\n\(args[2])\nRGNode-Manager-macOS-arm64.zip\n\(args[3])\n".utf8)
        let signature = try key.signature(for: message)
        guard key.publicKey.isValidSignature(signature, for: message) else { throw Failure.invalidSignature }
        return signature.base64EncodedString()
    }
}

#if !UPDATE_SIGNER_TESTS
@main
enum Publisher {
    /// Keep the private key inside this process, returning one base64 line on success.
    static func main() {
        do {
            print(try UpdateSigner.run(Array(CommandLine.arguments.dropFirst(1)),
                                       read: UpdateSigner.load, insert: UpdateSigner.add))
        } catch {
            let message = "Update signing failed (\(error)). Check the publisher login Keychain and public key.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
#endif
