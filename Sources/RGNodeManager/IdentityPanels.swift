import AppKit
import UniformTypeIdentifiers

extension Manager {
    /// Collect a passphrase in native secure fields, never in the app profile.
    private func passphrase(export: Bool) throws -> String? {
        let prompt = NSAlert()
        prompt.messageText = export ? "Protect your identity backup" : "Unlock identity backup"
        prompt.informativeText =
            export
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
        if export && (entry.stringValue.count < 12 || entry.stringValue != confirmation.stringValue) {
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
}
