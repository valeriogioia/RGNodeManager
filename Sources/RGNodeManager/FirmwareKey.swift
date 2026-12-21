import Foundation
import Security

/// This item is separate from the LXMF identity and is queried only on a user action.
enum FirmwareKeychain {
    /// Address a single local signing key by its public value, never by a node address.
    private static func query(_ key: ReleasePublicKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.rgnode.manager.firmware.v1",
            kSecAttrAccount as String: key.hex,
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// Treat a missing item separately from denied access or invalid signing material.
    static func load(_ key: ReleasePublicKey) throws -> UnlockedReleaseKey? {
        var request = query(key)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let seed = item as? Data else { throw ReleaseKeyError.invalid }
        return try UnlockedReleaseKey(publicKey: key, seed: seed)
    }

    /// Save a verified signer on explicit opt-in. Never store the backup passphrase.
    static func save(_ key: UnlockedReleaseKey) throws {
        var request = query(key.publicKey)
        request[kSecValueData as String] = try key.signingKey(matching: key.publicKey).rawRepresentation
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecAttrLabel as String] = "RGNode Manager firmware signing key"
        let status = SecItemAdd(request as CFDictionary, nil)
        if status == errSecDuplicateItem, try load(key.publicKey) != nil { return }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    /// Remove only the selected local signing key, preserving the public value and all backups.
    static func forget(_ key: ReleasePublicKey) throws -> Bool {
        let status = SecItemDelete(query(key) as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        return true
    }
}
