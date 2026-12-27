import SwiftUI

@MainActor final class ManagerDelegate: NSObject, NSApplicationDelegate {
    weak var model: Manager?
    weak var updates: AppUpdates?

    /// Close a single-window utility when its last window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Keep a trial alive through confirmation and protect unsent edits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.managingKey { return .terminateCancel }
        if model.settingsConnectionActive && model.connecting { return .terminateCancel }
        if model.firmwareBusy && model.firmware.phase == .installing {
            let alert = NSAlert()
            alert.messageText = "Firmware update in progress"
            alert.informativeText = "Keep the app open until the node confirms the update or stop the transfer first."
            alert.runModal()
            return .terminateCancel
        }
        if model.panel == .sending {
            let alert = NSAlert()
            alert.messageText = "A settings change is in progress"
            alert.informativeText = "Wait for confirmation or cancel the trial before quitting."
            alert.runModal()
            return .terminateCancel
        }
        if !model.changes.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Discard unsent changes?"
            alert.informativeText = "Your draft will be lost when you quit."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Discard and Quit")
            if alert.runModal() != .alertSecondButtonReturn { return .terminateCancel }
        }
        guard SettingsWindow.canClose(model) else { return .terminateCancel }
        if let updates, updates.transferActive {
            if case .verifying = updates.phase {
                let alert = NSAlert()
                alert.messageText = "Verifying the app update"
                alert.informativeText = "Wait for verification to finish before quitting Manager."
                alert.runModal()
                return .terminateCancel
            }
            let alert = NSAlert()
            alert.messageText = "Quit before the download finishes?"
            alert.informativeText = "Quitting now cancels the app update download."
            alert.addButton(withTitle: "Keep Downloading")
            alert.addButton(withTitle: "Cancel Download and Quit")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            updates.cancelDownload()
        }
        model.close()
        return .terminateNow
    }
}

/// Process a confirmed package before asking for the identity or starting Reticulum.
@main @MainActor enum LaunchManager {
    /// Transfer control to SwiftUI only once the next-launch installer has finished.
    static func main() {
        launchNotice = UpdateInstaller.live.applyOnLaunch()
        ManagerApp.main()
    }

    private(set) static var launchNotice: String?
}

struct ManagerApp: App {
    @NSApplicationDelegateAdaptor(ManagerDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var updates = AppUpdates(launchNotice: LaunchManager.launchNotice)
    @StateObject private var model = Manager(file: Manager.location)
    @StateObject private var settings = SettingsWindow()

    var body: some Scene {
        Window("RGNode Manager", id: "main") {
            VStack(spacing: 0) {
                if updates.bannerVisible && !model.firmwareBusy && model.panel != .sending {
                    AppUpdateBanner(updates: updates)
                }
                Shell().environmentObject(model)
            }
                .environment(\.managerSettings, settings)
                .task { await model.scheduleTelemetry() }
                .task(id: updates.automatic) { await updates.monitor() }
                .frame(minWidth: 940, minHeight: 620)
                .preferredColorScheme(.dark)
                .onAppear {
                    settings.attach(model: model, updates: updates)
                    delegate.model = model
                    delegate.updates = updates
                    UpdateInstaller.live.markSuccessfulLaunch()
                }
                .onChange(of: model.managingKey || model.firmwareBusy || model.panel == .sending || !model.changes.isEmpty) { _, busy in
                    NSApp.windows.first(where: { $0.contentView?.window?.title == "RGNode Manager" })?
                        .standardWindowButton(.closeButton)?.isEnabled = !busy
                }
        }
        .defaultSize(width: 1120, height: 710)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About RGNode Manager") { openWindow(id: "about") }
                Button(updates.checking ? "Checking for App Updates…" : "Check for App Updates…") {
                    Task { await updates.check(manual: true) }
                }.disabled(!updates.canCheck)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { settings.show() }.keyboardShortcut(",")
                Button("Local Identity…") { settings.show(.identity) }.keyboardShortcut("i")
                Button("Reticulum Connection…") { settings.show(.connection) }
                    .keyboardShortcut(",", modifiers: [.command, .option])
            }
            CommandMenu("Node") {
                Button("Add Node…") { model.beginAdd() }.keyboardShortcut("n")
                    .disabled(!model.canNavigate || !model.profile.configured || model.page != .settings)
                Button("Edit Saved Node…") { model.editSavedNode() }
                    .disabled(!model.canNavigate || !model.hasNode || model.page != .settings)
                Divider()
                Button("Check for Firmware Updates…") { model.checkFirmware() }
                    .disabled(model.neighbourRequest != nil || !model.canNavigate || !model.hasNode || model.page != .settings)
                Button("Read Settings") { model.read(resume: model.phase == .partial || model.phase == .paused) }
                    .keyboardShortcut("r")
                    .disabled(model.neighbourRequest != nil || !model.canNavigate || model.page != .settings)
            }
        }

        Window("About RGNode Manager", id: "about") {
            AboutManager().preferredColorScheme(.dark)
        }
        .defaultSize(width: 650, height: 480)
        .windowResizability(.contentMinSize)
    }
}
