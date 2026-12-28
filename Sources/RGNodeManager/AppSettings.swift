import SwiftUI

/// Keep app preferences and the shared Reticulum profile separate from the active node editor.
struct AppSettings: View {
    @ObservedObject var updates: AppUpdates
    @ObservedObject var settings: SettingsWindow
    @EnvironmentObject private var model: Manager

    private var canShowConnection: Bool {
        !model.profile.identity.isEmpty && model.profile.configured && model.hasNode && model.page != .connection
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $settings.pane) {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    Text(pane.rawValue).tag(pane)
                }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large).frame(width: 440)
            .padding(.vertical, 16).frame(maxWidth: .infinity).background(Color.sidebar)
            .disabled(model.managingKey || (model.settingsConnectionActive && model.connecting))
            Line()
            Group {
                switch settings.pane {
                case .general:
                    ScrollView { GeneralSettings(updates: updates) }
                case .identity:
                    if model.profile.identity.isEmpty {
                        setupMessage("Create, restore or unlock your LXMF identity in the main window first.")
                    } else {
                        ScrollView { localIdentity }
                    }
                case .connection:
                    if canShowConnection {
                        Connections(closeSettings: settings.close)
                    } else {
                        setupMessage("Finish setting up your first node in the main window. You can then change the shared Reticulum connection here.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: settings.pane == .connection && canShowConnection, initial: true) { _, visible in
            if visible { model.beginSettingsConnection() }
        }
        .onExitCommand { settings.close() }
        .frame(width: 740, height: 592)
        .font(.system(size: 15)).foregroundStyle(.white).background(Color.base)
        .tint(Color.coral).preferredColorScheme(.dark)
    }

    private var localIdentity: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Heading("Local identity")
                Text("All nodes on this Mac use this LXMF identity.").foregroundStyle(Color.pale)
            }
            IdentityDetails().disabled(model.panel != nil || model.connecting)
            if let message = identityNotice {
                Note(message, "info.circle")
            } else if !model.notice.isEmpty {
                Note(model.notice, "checkmark.circle", .ok)
            }
        }.padding(.horizontal, 30).padding(.vertical, 23)
    }

    private var identityNotice: String? {
        if model.panel != nil { return "Finish the open task in the main window to manage this identity." }
        if model.connecting { return "Wait for Reticulum to finish connecting." }
        return nil
    }

    /// The main setup assistant owns initial profile creation and recovery.
    private func setupMessage(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(settings.pane.rawValue)
            Note(text)
            Action("Return to setup", "arrow.left") { settings.close() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(30)
    }
}

/// Application updates are independent of node firmware and connection changes.
private struct GeneralSettings: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 58, height: 58)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("RGNode Manager").font(.system(size: 23, weight: .bold))
                    Text("Version \(updates.installed) · Apple Silicon").foregroundStyle(Color.pale)
                }
                Spacer()
                Action(updates.checking ? "Checking…" : "Check now", "arrow.clockwise", .outline, 34) {
                    Task { await updates.check(manual: true) }
                }.disabled(!updates.canCheck)
            }
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: $updates.automatic) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Automatically check for app updates").font(.headline)
                        Text("Check once a day while Manager is open. You decide whether to download each update.")
                            .foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.switch).controlSize(.regular)
                Line()
                UpdateStatus(updates: updates, compact: false)
                if let date = updates.lastCheck {
                    Text("Last check \(date.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(Color.pale).font(.system(size: 13))
                }
            }
            .padding(18).background(Color.sidebar, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.fine))
            HStack {
                Link("Release notes", destination: AppRelease.latest)
                Spacer()
                Text("Node firmware is managed separately.").font(.system(size: 13)).foregroundStyle(Color.pale)
            }
        }
        .font(.system(size: 14)).padding(.horizontal, 30).padding(.vertical, 23)
    }
}

/// Keep consent, progress and cancellation identical in the main window and Settings.
private struct UpdateStatus: View {
    @EnvironmentObject private var model: Manager
    @ObservedObject var updates: AppUpdates
    let compact: Bool
    @State private var confirmation: AppRelease?

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 14) {
                    summary
                    Spacer(minLength: 4)
                    actions
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    summary
                    actions
                }
            }
        }
        .alert("Download app update?", isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { release in
            Button("Download Update") { updates.confirm(release) }
            Button("Cancel", role: .cancel) {}
        } message: { release in
            Text("RGNode Manager \(release.tag) (\(Self.size(release))) will download now and install the next time you open the app. You can keep working while it downloads.")
        }
    }

    /// Show the exact asset size provided by the release catalog.
    private static func size(_ release: AppRelease) -> String {
        Int64(release.size).formatted(.byteCount(style: .file))
    }

    @ViewBuilder private var summary: some View {
        if updates.checking {
            Label("Checking for updates…", systemImage: "arrow.clockwise")
        } else {
            switch updates.phase {
            case .idle:
                Label(updates.automatic ? "Daily checks are on." : "Automatic checks are off.", systemImage: "calendar")
                    .foregroundStyle(Color.pale)
            case .launch(let text):
                Label(text, systemImage: "info.circle")
            case .current:
                Label("RGNode Manager is up to date.", systemImage: "checkmark.circle").foregroundStyle(Color.ok)
            case .available(let release):
                VStack(alignment: .leading, spacing: 5) {
                    Label("RGNode Manager \(release.tag) is available.", systemImage: "arrow.down.circle")
                    if !compact {
                        Text(updates.configured && release.signed
                            ? "\(Self.size(release)) · Installs when you next open Manager."
                            : "This update requires a manual installation from GitHub.")
                            .foregroundStyle(Color.pale)
                    }
                }
            case .downloading(let release):
                HStack(spacing: 12) {
                    Text("Downloading \(release.tag)")
                    ProgressView(value: updates.progress).progressViewStyle(.linear)
                        .frame(maxWidth: 240).tint(Color.ice)
                    Text(updates.progress.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().frame(minWidth: 42, alignment: .trailing)
                }
            case .verifying:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Verifying the update…")
                }
            case .ready(let release):
                if updates.restartFailed {
                    Label("Couldn’t restart Manager. Quit and reopen the app to install the update.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.amber)
                } else if updates.discardFailed {
                    Label("Couldn’t remove the update. It’s still scheduled.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.amber)
                } else if let reason = model.restartBlocker {
                    Label("\(release.tag) is ready. \(reason)", systemImage: "info.circle").foregroundStyle(Color.pale)
                } else {
                    Label("\(release.tag) is ready. It will install the next time you open Manager.", systemImage: "checkmark.circle")
                        .foregroundStyle(Color.ok)
                }
            case .failed(_, let detail):
                Label(detail, systemImage: "exclamationmark.triangle").foregroundStyle(Color.amber)
            case .unavailable:
                Label("Couldn’t check for updates. Check your connection or try again later.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(Color.amber)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if !updates.checking {
            switch updates.phase {
            case .available(let release), .failed(let release, _):
                HStack(spacing: 16) {
                    if compact { Link("Release notes", destination: AppRelease.latest) }
                    if updates.configured && release.signed {
                        Action("Update…", "arrow.down.circle", .primary, 32) { confirmation = release }
                    } else {
                        Link("Open GitHub", destination: AppRelease.latest)
                    }
                }
            case .downloading:
                Action("Cancel", "xmark.circle", .link, 30) { updates.cancelDownload() }
            case .ready:
                HStack(spacing: 16) {
                    Action("Restart now", "arrow.clockwise", .primary, 32) { updates.restartNow() }
                        .disabled(model.restartBlocker != nil)
                        .accessibilityHint("Restart RGNode Manager to install the app update.")
                    Action("Cancel update", "xmark.circle", .link, 30) { updates.removePending() }
                }
            case .unavailable:
                if compact {
                    Action("Try again", "arrow.clockwise", .link, 30) {
                        Task { await updates.check(manual: true) }
                    }.disabled(!updates.canCheck)
                }
            default: EmptyView()
            }
        }
    }
}

struct AppUpdateBanner: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        HStack(spacing: 16) {
            UpdateStatus(updates: updates, compact: true)
            if !updates.transferActive {
                IconTap(symbol: "xmark", hint: "Dismiss app update", color: .pale) { updates.dismiss() }
            }
        }
        .font(.system(size: 14, weight: .medium)).foregroundStyle(.white).tint(Color.ice)
        .padding(.horizontal, 22).padding(.vertical, 6).background(Color.navy)
    }
}
