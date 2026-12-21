import AppKit
import CryptoKit
import UniformTypeIdentifiers

extension Manager {
    /// Collect a passphrase in native secure fields, never in the app profile.
    private func passphrase(export: Bool, release: Bool = false) throws -> (password: String, remember: Bool)? {
        let prompt = NSAlert()
        let item = release ? "release key" : "identity backup"
        prompt.messageText = export ? "Protect your \(item)" : "Unlock your \(item)"
        prompt.informativeText = release && export
            ? "Choose a unique passphrase of at least 12 characters. Keep the encrypted .key file offline. Anyone with the file and passphrase can sign firmware for your node."
            : export
            ? "Use at least 12 characters. If you forget this passphrase, the backup cannot be recovered."
            : "Enter the passphrase used when this backup was created."
        if release {
            prompt.informativeText += "\n\nKeychain lets this Mac sign future firmware updates without opening the backup. The passphrase is never saved."
            prompt.showsSuppressionButton = true
            prompt.suppressionButton?.title = "Save signing key in Keychain on this Mac"
            prompt.suppressionButton?.state = .off
        }
        let entry = NSSecureTextField(frame: NSRect(x: 0, y: export ? 34 : 0, width: 340, height: 25))
        entry.placeholderString = "Passphrase"
        let confirmation = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 25))
        confirmation.placeholderString = "Repeat passphrase"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: export ? 59 : 25))
        view.addSubview(entry)
        if export {
            view.addSubview(confirmation)
            entry.nextKeyView = confirmation
        }
        prompt.accessoryView = view
        prompt.window.initialFirstResponder = entry
        prompt.addButton(withTitle: export ? "Encrypt" : "Unlock")
        prompt.addButton(withTitle: "Cancel")
        defer {
            entry.stringValue = ""
            confirmation.stringValue = ""
        }
        guard prompt.runModal() == .alertFirstButtonReturn else { return nil }
        if export && (entry.stringValue.count < 12 || !entry.stringValue.utf8.elementsEqual(confirmation.stringValue.utf8)) {
            throw VaultError.passphrase
        }
        return (entry.stringValue, release && prompt.suppressionButton?.state == .on)
    }

    /// Export only encrypted identity data to a user-selected file.
    func backup() {
        let destination = NSSavePanel()
        destination.nameFieldStringValue = "RGNode Manager.rgbackup"
        if let type = UTType(filenameExtension: "rgbackup") { destination.allowedContentTypes = [type] }
        guard destination.runModal() == .OK, let url = destination.url else { return }
        do {
            guard let password = try passphrase(export: true)?.password else { return }
            try exportIdentity(password: password).write(to: url, options: .atomic)
            message("Encrypted backup saved")
        } catch { NSAlert(error: error).runModal() }
    }

    /// Preview the address before accepting a raw Reticulum key or encrypted backup.
    func importIdentity() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        discardImport()
        do {
            let resource = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard resource.isRegularFile == true, resource.fileSize == 64 || resource.fileSize == Backup.size else {
                throw VaultError.invalid
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: Backup.size + 1) ?? Data()
            let preview: UpdaterIdentity
            if data.count == 64 && url.pathExtension.lowercased() != "rgbackup" && !data.starts(with: Backup.header) {
                preview = try UpdaterIdentity(material: data)
            } else {
                guard let password = try passphrase(export: false)?.password else { return }
                preview = try Backup.open(data, password: password)
            }
            issue = ""
            imported = preview
            restored = preview.address
            filename = url.lastPathComponent
        } catch { issue = error.localizedDescription }
    }

    /// Open a backup for signing only when requested by an install or an explicit Keychain choice.
    private func requestReleaseKey(generate: Bool, signing: Bool = false) async throws
        -> (key: UnlockedReleaseKey, remember: Bool)?
    {
        let url: URL
        if generate {
            let destination = NSSavePanel()
            destination.title = "Save encrypted release key"
            destination.message = "Choose a new file and keep this backup offline."
            destination.nameFieldStringValue = "RGNode-release.key"
            destination.canCreateDirectories = true
            guard destination.runModal() == .OK, let selected = destination.url else { return nil }
            guard !FileManager.default.fileExists(atPath: selected.path) else { throw ReleaseKeyError.fileExists }
            url = selected
        } else {
            let picker = NSOpenPanel()
            picker.title = signing ? "Sign firmware with your release key" : "Open encrypted release key"
            picker.message = signing
                ? "Choose the encrypted .key file that matches the public key on the board. The LXMF identity alone cannot sign firmware."
                : "Choose an encrypted Ed25519 .key file from RGNode Manager or rgnode_bundle.py."
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK, let selected = picker.url else { return nil }
            url = selected
        }
        guard let (password, remember) = try passphrase(export: generate, release: true) else { return nil }
        let tool = ReleaseKeyTool()
        let key = try await Task.detached(priority: .userInitiated) {
            if generate {
                return try tool.generate(to: url, password: password, forSigning: remember)
            }
            return try tool.restore(from: url, password: password, forSigning: signing || remember)
        }.value
        try Task.checkCancellation()
        return (key, remember)
    }

    /// Keep a private signing key in Keychain only when the user requested it.
    private func saveSigningKey(_ key: UnlockedReleaseKey) async throws {
        try await Task.detached(priority: .userInitiated) { try FirmwareKeychain.save(key) }.value
    }

    /// Create an encrypted release backup or recover its public key without replacing a saved file.
    func manageReleaseKey(generate: Bool) {
        guard !managingKey, !profile.identity.isEmpty, panel == nil || panel == .identity else { return }
        managingKey = true
        Task {
            defer { managingKey = false }
            do {
                guard let (key, remember) = try await requestReleaseKey(generate: generate) else { return }
                if let previous = profile.releasePublicKey, previous != key.publicKey.hex {
                    let confirm = NSAlert()
                    confirm.messageText = "Use this release public key?"
                    confirm.informativeText = """
                        \(generate ? "The new backup has been saved." : "The backup was unlocked.")
                        This changes the public key shown on this Mac. Existing backups, saved keys and board settings stay unchanged.

                        Current    \(previous.abbreviated)
                        New          \(key.publicKey.hex.abbreviated)
                        """
                    confirm.addButton(withTitle: "Keep Current")
                    confirm.addButton(withTitle: "Use New Key")
                    guard confirm.runModal() == .alertSecondButtonReturn else { return }
                }
                rememberReleaseKey(key.publicKey)
                if remember {
                    try await saveSigningKey(key)
                    message("Signing key saved in Keychain on this Mac")
                } else {
                    message(generate ? "Encrypted release key saved" : "Release public key restored")
                }
            } catch { NSAlert(error: error).runModal() }
        }
    }

    /// Resolve a signer only for an explicit firmware update. Missing keys can be imported once.
    func firmwareSigningKey(
        load: @escaping @Sendable (ReleasePublicKey) throws -> UnlockedReleaseKey? = FirmwareKeychain.load
    ) async throws -> Curve25519.Signing.PrivateKey? {
        guard !managingKey, !profile.identity.isEmpty else { return nil }
        managingKey = true
        defer { managingKey = false }
        let expected = profile.releasePublicKey.flatMap(ReleasePublicKey.init)
        try Task.checkCancellation()
        if let expected {
            let saved = try await Task.detached(priority: .userInitiated) { try load(expected) }.value
            try Task.checkCancellation()
            if let saved { return try saved.signingKey(matching: expected) }
        }
        guard let (key, remember) = try await requestReleaseKey(generate: false, signing: true) else { return nil }
        let signer = try key.signingKey(matching: expected)
        if remember { try await saveSigningKey(key) }
        try Task.checkCancellation()
        if expected == nil { rememberReleaseKey(key.publicKey) }
        return signer
    }

    /// Forget the selected private key only after confirming that its encrypted backup is still available.
    func forgetFirmwareSigningKey() {
        guard !managingKey, let key = profile.releasePublicKey.flatMap(ReleasePublicKey.init) else { return }
        let prompt = NSAlert()
        prompt.messageText = "Forget the signing key on this Mac?"
        prompt.informativeText = """
            Make sure you have the encrypted .key file and its passphrase for \(key.hex.abbreviated). \
            You’ll need them for the next firmware update. Your public key, backup and LXMF identity stay unchanged.
            """
        prompt.addButton(withTitle: "Cancel")
        prompt.addButton(withTitle: "Forget Signing Key")
        guard prompt.runModal() == .alertSecondButtonReturn else { return }
        managingKey = true
        Task {
            defer { managingKey = false }
            do {
                let removed = try await Task.detached(priority: .userInitiated) {
                    try FirmwareKeychain.forget(key)
                }.value
                message(removed ? "Signing key removed from Keychain" : "No signing key was saved for this public key")
            } catch { NSAlert(error: error).runModal() }
        }
    }
}
