import SwiftUI

struct Shell: View {
    @EnvironmentObject var m: Manager
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        GeometryReader { geo in
            content.environment(\.managerSize, geo.size)
        }
    }

    var content: some View {
        VStack(spacing: 0) {
            Header().disabled(m.managingKey)
            Line()
            if !m.issue.isEmpty && m.panel == nil {
                HStack {
                    Note(m.issue, "exclamationmark.triangle", .amber)
                    Spacer(minLength: 10)
                    IconTap(symbol: "xmark", hint: "Dismiss message", color: .pale) { m.issue = "" }
                }
                .padding(.horizontal, 24).padding(.vertical, 6)
                .background(Color.amber.opacity(0.07))
            }
            Group {
                switch m.page {
                case .welcome, .restore:
                    Welcome()
                case .connection, .add:
                    HStack(spacing: 0) {
                        SetupSidebar()
                        RailLine()
                        if m.page == .connection { Connections() } else { AddNode() }
                    }
                case .settings:
                    SettingsView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.base).foregroundStyle(.white).font(.system(size: 15))
        .overlay(alignment: .top) {
            if !m.notice.isEmpty && m.panel == nil {
                Text(m.notice).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10).background(Color.navy, in: Capsule())
                    .overlay(Capsule().stroke(Color.ice.opacity(0.55))).shadow(radius: 8)
                    .padding(.top, 66).allowsHitTesting(false)
            }
        }
        .animation(reduce ? nil : .easeInOut(duration: 0.16), value: m.notice)
        .confirmationDialog(
            "Discard unsaved connection changes?",
            isPresented: Binding(
                get: { m.pendingDestination != nil },
                set: { if !$0 { m.pendingDestination = nil } }),
            titleVisibility: .visible, presenting: m.pendingDestination
        ) { destination in
            Button("Discard Changes", role: .destructive) {
                m.openNode(destination, discardDraft: true)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in
            Text("The node will use your last saved Reticulum connection.")
        }
        .sheet(
            isPresented: Binding(
                get: { m.panel != nil },
                set: { shown in
                    if !shown && !m.firmwareBusy && m.panel != .sending && !m.managingKey { m.panel = nil }
                })
        ) {
            PanelView().environmentObject(m).preferredColorScheme(.dark)
        }
        .tint(Color.coral).preferredColorScheme(.dark)
    }
}

struct Header: View {
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.coral)
            (Text("RGNode").fontWeight(.heavy).foregroundColor(.coral)
                + Text(" Manager").fontWeight(.medium).foregroundColor(.white))
                .font(.system(size: 23)).tracking(-0.45)
            Spacer()
            if !m.profile.identity.isEmpty {
                if m.hasNode {
                    Menu {
                        SavedNodeMenuItems()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "list.bullet")
                            Text("Nodes")
                            Image(systemName: "chevron.down").font(.caption)
                        }
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(TapStyle(kind: .link, height: 32))
                    .disabled(!m.canNavigate)
                    .help("Open a saved node")
                }
                if m.page == .settings {
                    Action("Connection", "network", .link, 32) { m.openConnection() }
                        .disabled(!m.canNavigate)
                        .help("Finish reading and review or discard pending changes before switching connections.")
                }
                Divider().frame(height: 18)
                Menu {
                    Button("Identity & release key…") { m.panel = .identity }
                    Button("Copy updater address") { m.copy(m.profile.identity) }
                    Button("Back up identity…") { m.backup() }
                    if m.profile.releasePublicKey != nil {
                        Button("Copy release public key") { m.copyReleaseKey() }
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "key")
                        Text("Local identity")
                        Text(String(m.profile.identity.prefix(4)) + "…" + String(m.profile.identity.suffix(4)))
                            .font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(Color.ice)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .disabled(m.managingKey)
            }
            SettingsLink {
                Image(systemName: "gearshape").font(.system(size: 17)).foregroundStyle(Color.ice)
                    .frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("RGNode Manager Settings").accessibilityLabel("App settings")
        }
        .menuStyle(.borderlessButton).font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 23).frame(height: size.roomy ? 70 : 60).background(Color.sidebar)
    }
}

struct Welcome: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width * 0.56, geo.size.height * 1.04)
            ZStack(alignment: .bottomTrailing) {
                if let url = Bundle.main.url(forResource: "Mast", withExtension: "png"),
                    let art = NSImage(contentsOf: url)
                {
                    Image(nsImage: art).resizable().interpolation(.high).scaledToFit()
                        .frame(width: side, height: side).allowsHitTesting(false).accessibilityHidden(true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if m.profileUnavailable {
                            Heading("Profile unavailable")
                            Note("Check your saved configuration and reopen the app. Your identity and nodes have been left unchanged.", "lock")
                        } else if m.page == .restore {
                            restore
                        } else if !m.profile.identity.isEmpty {
                            Heading("Identity & release key")
                            IdentityDetails()
                            Action("Continue to connection", "arrow.right", .primary, 46, wide: true) {
                                m.openConnection()
                            }.keyboardShortcut(.defaultAction)
                        } else if let path = m.profile.identityFile {
                            unlock(URL(fileURLWithPath: path))
                        } else {
                            if m.expectedAddress.isEmpty {
                                Heading("Set up your identity")
                                Text("Use a local LXMF identity to read and change your RGNode settings.")
                                    .foregroundStyle(Color.pale).font(.system(size: geo.size.width > 1200 ? 23 : 19))
                                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                                IdentityStoragePicker()
                            } else {
                                Heading("Recover your identity")
                                Note("Restore the identity for this updater address to keep your saved nodes.", "lock")
                                AddressRow(address: m.expectedAddress)
                            }
                            VStack(spacing: 13) {
                                if m.expectedAddress.isEmpty {
                                    Action("Create new identity", "key", .primary, 54, wide: true) {
                                        m.createIdentity { try m.chooseIdentityFile() }
                                    }
                                }
                                Action("Restore from backup", "folder", .outline, 54, wide: true) {
                                    m.issue = ""
                                    m.page = .restore
                                }
                            }.padding(.vertical, 10)
                        }
                    }
                    .disabled(m.connecting || m.managingKey)
                    .frame(width: min(550, geo.size.width * (m.profile.identity.isEmpty ? 0.405 : 0.458)), alignment: .leading)
                    .padding(.leading, geo.size.width * 0.074).padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }.clipped()
    }

    /// Ask for the saved file on launch without accessing the network or the login Keychain.
    @ViewBuilder private func unlock(_ file: URL) -> some View {
        Heading("Unlock your identity")
        Note("Enter the file passphrase to use this LXMF identity for all nodes.", "lock")
        Label(file.lastPathComponent, systemImage: "lock.doc")
            .lineLimit(1).truncationMode(.middle).help(file.path)
        AddressRow(address: m.expectedAddress)
        Action("Unlock identity…", "key", .primary, 48, wide: true) {
            m.requestIdentityUnlock()
        }.keyboardShortcut(.defaultAction)
        Action("Locate encrypted file…", "folder", .outline, 48, wide: true) {
            m.requestIdentityUnlock(locate: true)
        }
        Note("If you moved the file, choose its new location or another encrypted copy of the same identity.")
    }

    @ViewBuilder private var restore: some View {
        Action("Back", "arrow.left", .link, 30) {
            m.discardImport()
            m.issue = ""
            m.page = .welcome
        }.keyboardShortcut(.cancelAction)
        Heading("Restore identity")
        Text("Choose an encrypted RGNode Manager backup or a 64-byte Reticulum identity file.")
            .foregroundStyle(Color.pale).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        if m.restored.isEmpty {
            Action("Choose backup…", "folder", .outline, 46, wide: true) { m.importIdentity() }
            Note("Keep your backup private. Anyone with your identity can act as you.", "lock")
        } else {
            HStack {
                Image(systemName: "doc")
                Text(m.filename).lineLimit(1).truncationMode(.middle)
                Spacer()
                IconTap(symbol: "xmark", hint: "Remove backup") { m.discardImport() }
            }.padding(.horizontal, 12).padding(.vertical, 5).background(
                Color.navy, in: RoundedRectangle(cornerRadius: 7))
            Note("Check your updater address before restoring.", "checkmark.circle", .ok)
            AddressRow(address: m.restored)
            IdentityStoragePicker()
            Action("Restore identity", "arrow.counterclockwise", .primary, 48, wide: true) {
                m.restoreIdentity { try m.chooseIdentityFile() }
            }
        }
    }
}

struct SetupSidebar: View {
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SETUP").font(.system(size: 12, weight: .bold)).tracking(1).foregroundStyle(Color.pale)
                .padding(.leading, 12).padding(.bottom, 8)
            SideRow(title: "Identity", icon: "key", active: false, done: true) { m.panel = .identity }
            SideRow(title: "Connection", icon: "network", active: m.page == .connection, done: m.page == .add) {
                if m.page != .connection { m.openConnection() }
            }
            SideRow(title: "Add node", icon: "plus.circle", active: m.page == .add) {
                if m.page == .connection {
                    if m.editingLink { m.openNode(.add) } else { m.saveLink() }
                }
            }
            .disabled(m.page == .connection && !m.editingLink && !m.connection.valid)
            .help(m.editingLink || m.page == .add ? "Enter the Telemetry Address (LXMF)." : "Save the connection and continue.")
            if m.hasNode {
                SavedNodeList()
            } else {
                Spacer()
            }
        }
        .disabled(m.connecting || m.otherCheck == .testing)
        .padding(.vertical, 27).padding(.horizontal, 14)
        .frame(width: max(228, min(320, size.width * 0.225))).frame(maxHeight: .infinity).background(Color.sidebar)
    }
}

struct AddNode: View {
    @EnvironmentObject var m: Manager
    private var valid: Bool { m.nodeDraft.isValid(updater: m.profile.identity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Add node").padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    NodeDetailsFields()
                    IdentityStoragePicker()
                    Band("Board authorization", "key").padding(.top, 10)
                    Caption("Updater 1 · LXMF address")
                    HStack {
                        AddressRow(address: m.profile.identity)
                        Spacer()
                        Action("Back up identity", "arrow.down.to.line", .link, 30) { m.backup() }
                    }
                    if let key = m.profile.releasePublicKey {
                        Caption("Release key 1 · Public key")
                        HStack {
                            PublicKeyRow(key: key)
                            Spacer()
                            Action("Copy public key", "doc.on.doc", .link, 32) { m.copyReleaseKey() }
                        }
                    } else {
                        Action("Set up a release key…", "key", .link, 30) { m.panel = .identity }
                    }
                    Note("In Firmware updates (LXMF), enable updates and set Updater 1 and a trusted Release key. Keep any existing trusted entries.")
                }.padding(.vertical, 12)
            }
            Line()
            HStack {
                Action(m.hasNode ? "Cancel" : "Back", "arrow.left", .muted) {
                    if m.hasNode { m.backFromSetup() } else { m.openConnection() }
                }
                Spacer()
                Action("Read via LXMF", "arrow.triangle.2.circlepath", .primary, 40) {
                    m.add()
                }.disabled(!valid).keyboardShortcut(.defaultAction)
            }.padding(.top, 16)
        }.disabled(m.connecting).padding(.horizontal, 30).padding(.vertical, 24)
    }
}
