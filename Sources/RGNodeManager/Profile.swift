import Foundation
import Network

enum Mode: String, CaseIterable, Codable {
    case tcp = "TCP servers"
    case instance = "Local instance"
    case usb = "LoRa USB"
    var icon: String {
        switch self {
        case .tcp: "server.rack"
        case .instance: "desktopcomputer"
        case .usb: "antenna.radiowaves.left.and.right"
        }
    }
}

struct Gateway: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var host = ""
    var port = "4242"

    var valid: Bool {
        guard (1...5).contains(port.count), port.allSatisfy({ $0.isASCII && $0.isNumber }),
            let number = UInt16(port), number > 0, (1...253).contains(host.utf8.count)
        else { return false }
        if host.contains(":") { return !host.contains("%") && IPv6Address(host) != nil }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return IPv4Address(host) != nil }
        return host.components(separatedBy: ".").allSatisfy {
            (1...63).contains($0.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-")
                && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    var endpoint: String {
        let canonical = IPv6Address(host).map { $0.rawValue.base64EncodedString() } ?? host.lowercased()
        return canonical + ":" + String(Int(port) ?? 0)
    }
}

struct LinkConfig: Codable, Equatable, Sendable {
    var mode: Mode = .tcp
    var servers = [Gateway()]
    var usb = ""
    var usbFreq = "868.000"
    var usbSF = "SF8"
    var usbBW = "125 kHz"
    var usbCR = "4/5"
    var usbPower = "14"
    var valid: Bool {
        switch mode {
        case .tcp:
            return (1...64).contains(servers.count) && servers.allSatisfy(\.valid)
                && Set(servers.map(\.endpoint)).count == servers.count && Set(servers.map(\.id)).count == servers.count
        case .usb:
            return usb.wholeMatch(of: #/\/dev\/(cu|tty)\.[A-Za-z0-9_.-]+/#) != nil
                && usbFreq.wholeMatch(of: #/[0-9]{1,4}(\.[0-9]{1,6})?/#) != nil
                && (137...3000).contains(Double(usbFreq) ?? 0) && usbBW.hasSuffix(" kHz")
                && (7.8...1625).contains(Double(usbBW.dropLast(4)) ?? 0) && (5...12).map { "SF\($0)" }.contains(usbSF)
                && (5...8).map { "4/\($0)" }.contains(usbCR) && (0...37).contains(Int(usbPower) ?? -1)
        case .instance: return true
        }
    }
}

/// Keep local display preferences separate from the settings exchanged with the board.
struct NodeDraft {
    var address = ""
    var friendlyName = ""

    var destination: String { address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    var alias: String? {
        let value = friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Check the Telemetry Address format before using it as an LXMF destination.
    func isValid(updater: String) -> Bool {
        validHash(destination) && destination != updater
    }
}

/// Keep each public address, local name and previously read settings together.
struct Device: Codable, Identifiable {
    var id: String
    var settings = [String: String]()
    var lastRead: Date?
    var friendlyName: String?
    var telemetryInterval: Int?
    var telemetryLastRequest: Date?
    var telemetryLastAttempt: Date?
    // Reticulum identity observed during an authenticated settings read, distinct from the LXMF address.
    var nodeIdentity: String?
    // A public signature, reusable only when the verified release key and signed bytes still match.
    var firmwareSignature: Data?
    var canCorrectAddress: Bool { settings.isEmpty && lastRead == nil }
    var name: String {
        if let friendlyName, !friendlyName.isEmpty { return friendlyName }
        if let name = settings["name"], !name.isEmpty { return name }
        return "Node " + id.prefix(6)
    }
}

struct Profile: Codable {
    var identity = ""
    /// Only the path is persisted. Profiles without it use the original login Keychain item.
    var identityFile: String?
    var releasePublicKey: String?
    var link = LinkConfig()
    var configured = false
    var nodes = [Device]()
    var current = 0

    /// Validate persisted selections before opening any network resource.
    static func load(_ file: URL) throws -> Profile {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return Profile() }
        var profile = try JSONDecoder().decode(Self.self, from: data)
        if let path = profile.identityFile {
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw VaultError.invalid }
        }
        guard validHash(profile.identity), !profile.configured || profile.link.valid,
            profile.nodes.isEmpty || profile.nodes.indices.contains(profile.current),
            profile.nodes.allSatisfy({ validHash($0.id) && $0.id != profile.identity }),
            Set(profile.nodes.map(\.id)).count == profile.nodes.count
        else { throw VaultError.invalid }
        if let value = profile.releasePublicKey { profile.releasePublicKey = ReleasePublicKey(value)?.hex }
        return profile
    }

    /// Restrict local configuration to the current user and redact protected values defensively.
    func persist(to file: URL) throws {
        var safe = self
        safe.releasePublicKey = releasePublicKey.flatMap(ReleasePublicKey.init)?.hex
        for index in nodes.indices {
            for field in fields where field.secret {
                if let value = nodes[index].settings[field.id] {
                    safe.nodes[index].settings[field.id] = value.isEmpty ? "" : "set"
                }
            }
        }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(safe).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
