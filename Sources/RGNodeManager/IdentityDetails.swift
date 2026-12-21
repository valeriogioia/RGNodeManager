import SwiftUI

/// Stage storage for a new identity, or explicitly switch the same updater for every node.
struct IdentityStoragePicker: View {
    @EnvironmentObject var m: Manager
    var compact = false

    var body: some View {
        if compact {
            HStack {
                Caption("Storage for all nodes")
                picker
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Caption("Where should the identity for all nodes be saved?")
                picker
                if m.identityStorage == .keychain {
                    Note("Keychain unlocks your LXMF identity automatically on this Mac.", "lock")
                } else if let path = m.profile.identityFile {
                    Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "lock.doc")
                        .font(.subheadline).foregroundStyle(Color.pale).lineLimit(1).truncationMode(.middle).help(path)
                } else {
                    Note("Choose a new .rgbackup file. Enter its passphrase each time you open the app.", "lock.doc")
                }
            }
        }
    }

    private var picker: some View {
        Picker("LXMF identity storage for all nodes", selection: Binding(
            get: { m.identityStorage }, set: { m.chooseIdentityStorage($0) })
        ) {
            Text("Mac Keychain").tag(IdentityStorage.keychain)
            Text("Encrypted file").tag(IdentityStorage.file)
        }
        .pickerStyle(.segmented).labelsHidden()
        .help(m.profile.identityFile ?? "This choice applies to every node on this Mac.")
    }
}

/// The same setup controls are available on first launch and from Local identity.
struct IdentityDetails: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label("LXMF identity", systemImage: "person.crop.circle").font(.headline)
                    Spacer()
                    Action("Back up identity…", "arrow.down.to.line", .link, 28) { m.backup() }
                }
                Text("Updater 1 · LXMF address").font(.subheadline).foregroundStyle(Color.pale)
                AddressRow(address: m.profile.identity)
                IdentityStoragePicker(compact: true)
            }
            Line()
            VStack(alignment: .leading, spacing: 9) {
                Label("Firmware release key", systemImage: "key").font(.headline)
                if let key = m.profile.releasePublicKey {
                    Text("Release key 1 · Ed25519 public key").font(.subheadline).foregroundStyle(Color.pale)
                    PublicKeyRow(key: key)
                    HStack {
                        Action("Copy public key", "doc.on.doc", .outline, 36) { m.copyReleaseKey() }
                        Spacer()
                        Menu("Manage key") {
                            Button("Load encrypted backup…") { m.manageReleaseKey(generate: false) }
                            Button("Generate and back up a new key…") { m.manageReleaseKey(generate: true) }
                            Divider()
                            Button("Forget signing key on this Mac…") { m.forgetFirmwareSigningKey() }
                        }.fixedSize()
                    }
                    Note("Keep the encrypted .key file offline. When you load it, you can save the signing key in Keychain for future firmware updates.", "lock")
                } else {
                    Text("Your board needs a trusted public key for remote settings. Skip this if you already have one on the board.")
                        .font(.system(size: 14)).foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
                    Action("Generate & back up release key…", "key", .outline, 40, wide: true) {
                        m.manageReleaseKey(generate: true)
                    }
                    Action("Load encrypted release key…", "folder", .link, 28) {
                        m.manageReleaseKey(generate: false)
                    }
                }
                if m.managingKey {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking release key…").foregroundStyle(Color.pale)
                    }
                }
            }
        }
        .padding(16).background(Color.sidebar, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fine))
        .disabled(m.managingKey)
    }
}

/// Show all 64 hexadecimal digits in two balanced lines. Copy always uses the unbroken value.
struct PublicKeyRow: View {
    let key: String

    var body: some View {
        Text(String(key.prefix(32)) + "\n" + String(key.suffix(32)))
            .font(.system(size: 15, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.ice).lineSpacing(3)
            .accessibilityLabel("Release public key").accessibilityValue(key)
            .fixedSize(horizontal: false, vertical: true)
    }
}
