import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general = "General"
    case identity = "Local identity"
    case connection = "Connection"
}

extension EnvironmentValues {
    @Entry var managerSettings: SettingsWindow?
}

/// One native window for every entry point. The close button, Escape and ⌘W share the draft guard.
@MainActor final class SettingsWindow: NSObject, ObservableObject, NSWindowDelegate {
    @Published var pane: SettingsPane = .general
    private(set) var window: NSWindow?
    private weak var manager: Manager?
    private weak var updates: AppUpdates?

    /// Use the same profile and update coordinator as the main window.
    func attach(model: Manager, updates: AppUpdates) {
        self.manager = model
        self.updates = updates
    }

    /// Reuse an open window so menu shortcuts never reset a partially edited link.
    func show(_ requested: SettingsPane? = nil) {
        guard let model = manager, let updates else { return }
        if let requested, !model.managingKey, !(model.settingsConnectionActive && model.connecting) {
            pane = requested
        }
        if window == nil {
            let content = AppSettings(updates: updates, settings: self).environmentObject(model)
            let host = NSHostingController(rootView: content)
            let panel = NSWindow(contentViewController: host)
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.title = "Settings"
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.delegate = self
            panel.setContentSize(host.view.fittingSize)
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Use the native close path for pane actions as well as window controls.
    func close() {
        window?.performClose(nil)
    }

    /// Do not end a connection attempt or silently throw away server edits.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let manager else { return true }
        if Self.canClose(manager) { return true }
        if manager.settingsConnectionDirty { pane = .connection }
        return false
    }

    /// Ask about the shared link separately from any unsent changes on the selected node.
    static func canClose(_ model: Manager) -> Bool {
        guard !model.managingKey, !(model.settingsConnectionActive && model.connecting) else {
            NSSound.beep()
            return false
        }
        guard model.settingsConnectionDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved connection changes?"
        alert.informativeText = "All nodes will keep using the last saved Reticulum connection."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Forget test results and the transient draft only after the user has finished with the window.
    func windowWillClose(_ notification: Notification) {
        manager?.endSettingsConnection()
        window = nil
    }
}
