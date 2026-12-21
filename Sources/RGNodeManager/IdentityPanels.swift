import AppKit
import UniformTypeIdentifiers

extension Manager {
    /// Collect a passphrase in native secure fields, never in the app profile.
    private func passphrase(export: Bool, release: Bool = false) throws -> String? {
        let prompt = NSAlert()
        let item = release ? "release key" : "identity backup"
        prompt.messageText = export ? "Protect your \(item)" : "Unlock your \(item)"
        prompt.informativeText = release && export
            ? "Choose a unique passphrase of at least 12 characters. Keep the encrypted .key file offline. Anyone with the file and passphrase can sign firmware for your node."
            : export
            ? "Use at least 12 characters. If you forget this passphrase, the backup cannot be recovered."
            : "Enter the passphrase used when this backup was created."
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
        guard prompt.runModal() == .alertFirstButtonReturn else { return nil }
        if export && (entry.stringValue.count < 12 || !entry.stringValue.utf8.elementsEqual(confirmation.stringValue.utf8)) {
            throw VaultError.passphrase
        }
        return entry.stringValue
    }

    /// Export only encrypted identity data to a user-selected file.
    func backup() {
        let destination = NSSavePanel()
        destination.nameFieldStringValue = "RGNode Manager.rgbackup"
        if let type = UTType(filenameExtension: "rgbackup") { destination.allowedContentTypes = [type] }
        guard destination.runModal() == .OK, let url = destination.url else { return }
        do {
            guard let password = try passphrase(export: true) else { return }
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
                guard let password = try passphrase(export: false) else { return }
                preview = try Backup.open(data, password: password)
            }
            issue = ""
            imported = preview
            restored = preview.address
            filename = url.lastPathComponent
        } catch { issue = error.localizedDescription }
    }

    /// Create an encrypted release backup or recover its public key without replacing a saved file.
    func manageReleaseKey(generate: Bool) {
        guard !managingKey, !profile.identity.isEmpty, panel == nil || panel == .identity else { return }
        let url: URL
        if generate {
            let destination = NSSavePanel()
            destination.title = "Save encrypted release key"
            destination.message = "Choose a new file. This is the only copy of your private signing key."
            destination.nameFieldStringValue = "RGNode-release.key"
            destination.canCreateDirectories = true
            guard destination.runModal() == .OK, let selected = destination.url else { return }
            if FileManager.default.fileExists(atPath: selected.path) {
                NSAlert(error: ReleaseKeyError.fileExists).runModal()
                return
            }
            url = selected
        } else {
            let picker = NSOpenPanel()
            picker.title = "Open encrypted release key"
            picker.message = "Choose an encrypted Ed25519 .key file from RGNode Manager or rgnode_bundle.py."
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK, let selected = picker.url else { return }
            url = selected
        }

        do {
            guard let password = try passphrase(export: generate, release: true) else { return }
            managingKey = true
            let tool = ReleaseKeyTool()
            Task {
                defer { managingKey = false }
                do {
                    let key = try await Task.detached(priority: .userInitiated) {
                        if generate { return try tool.generate(to: url, password: password) }
                        return try tool.restore(from: url, password: password)
                    }.value
                    if let previous = profile.releasePublicKey, previous != key.hex {
                        let confirm = NSAlert()
                        confirm.messageText = "Use this release public key?"
                        confirm.informativeText = """
                            \(generate ? "The new backup has been saved." : "The backup was unlocked.")
                            This replaces the public key shown on this Mac. Existing backups and board settings stay unchanged.

                            Current    \(previous.abbreviated)
                            New          \(key.hex.abbreviated)
                            """
                        confirm.addButton(withTitle: "Keep Current")
                        confirm.addButton(withTitle: "Use New Key")
                        guard confirm.runModal() == .alertSecondButtonReturn else { return }
                    }
                    rememberReleaseKey(key)
                    message(generate ? "Encrypted release key saved" : "Release public key restored")
                } catch { NSAlert(error: error).runModal() }
            }
        } catch { NSAlert(error: error).runModal() }
    }
}
