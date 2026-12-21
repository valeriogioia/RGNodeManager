import SwiftUI

@MainActor final class ManagerDelegate: NSObject, NSApplicationDelegate {
    weak var model: Manager?

    /// Close a single-window utility when its last window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Keep a trial alive through confirmation and protect unsent edits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.managingKey { return .terminateCancel }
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
        model.close()
        return .terminateNow
    }
}

@main struct ManagerApp: App {
    @NSApplicationDelegateAdaptor(ManagerDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage("automaticAppUpdates") private var automatic = true
    @StateObject private var updates = AppUpdates()
    @StateObject private var model = Manager(file: Manager.location)
    var body: some Scene {
        Window("RGNode Manager", id: "main") {
            VStack(spacing: 0) {
                if let result = updates.result {
                    AppUpdateBanner(result: result) { updates.result = nil }
                }
                Shell().environmentObject(model)
            }
                .task { await model.scheduleTelemetry() }
                .task(id: automatic) {
                    if automatic { await updates.monitor() }
                }
                .frame(minWidth: 940, minHeight: 620)
                .preferredColorScheme(.dark)
                .onAppear { delegate.model = model }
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
                }.disabled(updates.checking)
                Toggle("Automatically Check for App Updates", isOn: $automatic)
            }
            CommandMenu("Node") {
                Button("Reticulum Connection…") { model.openConnection() }.keyboardShortcut(",")
                    .disabled(!model.canNavigate || model.page == .connection)
                Button("Add Node…") { model.beginAdd() }.keyboardShortcut("n")
                    .disabled(!model.canNavigate || !model.profile.configured || model.page != .settings)
                Button("Edit Saved Node…") { model.editSavedNode() }
                    .disabled(!model.canNavigate || !model.hasNode || model.page != .settings)
                Button("Identity & Release Key…") { model.panel = .identity }.keyboardShortcut("i")
                    .disabled(!model.canNavigate)
                Divider()
                Button("Check for Firmware Updates…") { model.checkFirmware() }
                    .disabled(!model.canNavigate || !model.hasNode || model.page != .settings)
                Button("Read Settings") { model.read(resume: model.phase == .partial || model.phase == .paused) }
                    .keyboardShortcut("r")
                    .disabled(!model.canNavigate || model.page != .settings)
            }
        }

        Window("About RGNode Manager", id: "about") {
            AboutManager().preferredColorScheme(.dark)
        }
        .defaultSize(width: 650, height: 480)
        .windowResizability(.contentMinSize)
    }
}
