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
        .sheet(
            isPresented: Binding(
                get: { m.panel != nil },
                set: { shown in
                    if !shown && m.panel != .sending && !m.managingKey { m.panel = nil }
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
                        if m.page == .restore {
                            restore
                        } else if !m.profile.identity.isEmpty {
                            Heading("Identity & release key")
                            IdentityDetails()
                            Action("Continue to connection", "arrow.right", .primary, 46, wide: true) {
                                m.openConnection()
                            }.keyboardShortcut(.defaultAction)
                        } else {
                            Heading("Set up your identity")
                            Text("Use a local LXMF identity to read and change your RGNode settings.")
                                .foregroundStyle(Color.pale).font(.system(size: geo.size.width > 1200 ? 23 : 19))
                                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                            VStack(spacing: 13) {
                                Action("Create new identity", "key", .primary, 54, wide: true) {
                                    m.createIdentity()
                                }
                                Action("Restore from backup", "folder", .outline, 54, wide: true) {
                                    m.issue = ""
                                    m.page = .restore
                                }
                            }.padding(.vertical, 10)
                            Note("Your identity loads automatically on this Mac. Once it’s ready, you can generate or restore a firmware release key here.", "lock")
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
            Action("Restore identity", "arrow.counterclockwise", .primary, 48, wide: true) { m.restoreIdentity() }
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
            if !m.editingLink || m.page == .add {
                SideRow(title: "Add node", icon: "plus.circle", active: m.page == .add) {
                    if m.page == .connection { m.saveLink() }
                }
                .disabled(m.page == .connection && !m.connection.valid)
                .opacity(m.page == .add || m.connection.valid ? 1 : 0.85)
                .help(m.page == .add ? "Enter the node address." : "Save the connection and continue.")
            }
            Spacer()
        }
        .disabled(m.connecting || m.otherCheck == .testing)
        .padding(.vertical, 27).padding(.horizontal, 14)
        .frame(width: max(228, min(320, size.width * 0.225))).frame(maxHeight: .infinity).background(Color.sidebar)
    }
}

struct AddNode: View {
    @EnvironmentObject var m: Manager
    private var address: String { m.newAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var valid: Bool { validHash(address) && address != m.profile.identity }
    private var existing: Bool { m.profile.nodes.contains { $0.id == address } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Add node").padding(.bottom, 8)
            Text("Use the Telemetry Address shown in RGNode Setup.").foregroundStyle(Color.pale)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Band("Your updater address", "key")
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
                    Band("Node details", "antenna.radiowaves.left.and.right").padding(.top, 14)
                    Caption("Node LXMF address")
                    HStack {
                        Entry(
                            title: "Node LXMF address", text: $m.newAddress, hint: "32 hexadecimal characters",
                            mono: true, invalid: !address.isEmpty && !valid)
                        IconTap(symbol: "doc.on.clipboard", hint: "Paste address") {
                            if let text = NSPasteboard.general.string(forType: .string) {
                                m.newAddress = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                    }
                    if !address.isEmpty && !valid {
                        Note(
                            "Enter a 32-character node address different from your updater address.",
                            "exclamationmark.triangle", .amber)
                    } else if existing {
                        Note("This node is already saved. Continue to refresh its settings.")
                    } else {
                        Note(
                            "Settings arrive in groups. On a slow radio link, the first read can take several minutes.")
                    }
                }.padding(.vertical, 25)
            }
            Line()
            HStack {
                Action(m.hasNode ? "Cancel" : "Back", "arrow.left", .muted) {
                    if m.hasNode { m.backFromSetup() } else { m.openConnection() }
                }
                Spacer()
                Action("Read via LXMF", "arrow.triangle.2.circlepath", .primary, 40) {
                    m.newAddress = address
                    m.add()
                }.disabled(!valid).keyboardShortcut(.defaultAction)
            }.padding(.top, 16)
        }.disabled(m.connecting).padding(.horizontal, 30).padding(.vertical, 24)
    }
}
