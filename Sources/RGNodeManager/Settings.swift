import Foundation

enum Area: String, CaseIterable, Identifiable {
    case name = "Node Name"
    case ip = "IP Network"
    case peers = "TCP Backbones"
    case local = "Local TCP Server"
    case ble = "Bluetooth"
    case diag = "Diagnostics"
    case telemetry = "Telemetry (LXMF)"
    case battery = "Battery Guard"
    case radio = "LoRa Radio"
    case ifac = "Network Access (IFAC)"
    case advert = "Device Advertisement"
    case options = "Options"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .name: "tag"
        case .ip: "wifi"
        case .peers: "square.3.layers.3d"
        case .local: "server.rack"
        case .ble: "wave.3.right"
        case .diag: "waveform.path.ecg"
        case .telemetry: "chart.bar"
        case .battery: "battery.75percent"
        case .radio: "antenna.radiowaves.left.and.right"
        case .ifac: "network"
        case .advert: "megaphone"
        case .options: "gearshape"
        }
    }
}

struct Field: Identifiable {
    let id: String
    let label: String
    let choices: [String]
    let limits: ClosedRange<Double>?
    let bytes: Int
    let capacity: Int
    var secret: Bool { id == "wifiPassword" || id == "passphrase" }
    var address: Bool { id.hasPrefix("requester") }

    /// Describe a field without seeding a value before a node responds.
    init(
        _ key: String, _ label: String, _ options: [String] = [],
        range: ClosedRange<Double>? = nil, bytes: Int = 0, capacity: Int = 32
    ) {
        id = key
        self.label = label
        choices = options
        limits = range
        self.bytes = options.isEmpty ? bytes : max(1, bytes)
        self.capacity = capacity
    }

    /// Count a setting's encoded bytes, including its type and length.
    func size(_ value: String) -> Int {
        2 + (bytes > 0 ? bytes : (address && !value.isEmpty ? 16 : value.utf8.count))
    }

    /// Check the input against the wire representation before review.
    func error(_ s: String) -> String? {
        if !choices.isEmpty && !choices.contains(s) { return "Select a listed value." }
        if let limits {
            guard s.utf8.count <= 24,
                s.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
                let n = Double(s), n.isFinite, limits.contains(n)
            else {
                return "Enter \(limits.lowerBound.formatted())–\(limits.upperBound.formatted())."
            }
            let precision: Int
            if ["sleep", "wake"].contains(id) {
                precision = 3
            } else if ["freq", "lat", "lon"].contains(id) {
                precision = 6
            } else if id.hasPrefix("air") {
                precision = 1
            } else {
                precision = 0
            }
            if let point = s.firstIndex(of: ".") {
                if precision == 0 { return "Use a whole number." }
                let fraction = s[s.index(after: point)...]
                if fraction.dropFirst(precision).contains(where: { $0 != "0" }) {
                    return "Use up to \(precision) decimal places."
                }
            }
        }
        if address && !s.isEmpty && !validHash(s) { return "Enter 32 hexadecimal characters." }
        if id == "name" && s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a name." }
        if id == "hostname"
            && (s.hasPrefix("-") || s.hasSuffix("-") || s.range(of: "[^a-z0-9-]", options: .regularExpression) != nil)
        {
            return "Use lowercase letters, digits and internal hyphens."
        }
        if s.utf8.contains(where: { $0 < 32 || $0 == 127 }) { return "Remove control characters." }
        return s.utf8.count > capacity ? "Maximum \(capacity) bytes." : nil
    }
}

/// Validate a complete LXMF destination hash without accepting Unicode lookalikes.
func validHash(_ s: String) -> Bool {
    s.utf8.count == 32 && s.allSatisfy { $0.isHexDigit && $0.isASCII }
}

private let flags = ["Enabled", "Disabled"]

struct Block {
    var area: Area
    var title: String
    var icon: String
    var rows: [[Field]]
    var note: String

    /// Group related settings and their explanatory text for a sidebar section.
    init(_ area: Area, _ rows: [[Field]], title: String? = nil, icon: String? = nil, note: String = "") {
        self.area = area
        self.rows = rows
        self.title = title ?? area.rawValue
        self.icon = icon ?? area.symbol
        self.note = note
    }

    var fields: [Field] { rows.flatMap { $0 } }
}

let blocks: [Block] = {
    typealias F = Field
    var items = [
        Block(.name, [[F("name", "Name")]]),
        Block(
            .ip,
            [
                [F("eth", "Ethernet (USB adapter)", flags), F("wifi", "Wi-Fi", flags)],
                [F("ssid", "SSID")], [F("wifiPassword", "Password")],
            ]),
    ]
    for i in 0..<4 {
        items.append(
            Block(
                .peers,
                [
                    [
                        F("peer\(i)", "Backbone \(i)", flags),
                        F("host\(i)", "Host", capacity: 63),
                        F("port\(i)", "Port", range: 1...65535, bytes: 2),
                    ]
                ], title: "TCP Backbone \(i)"))
    }
    items += [
        Block(
            .local,
            [
                [F("tcp", "Local TCP Server", flags), F("tcpPort", "TCP Port", range: 1...65535, bytes: 2)],
                [F("mdns", "Local Network Name (mDNS)", flags), F("hostname", "mDNS Hostname")],
            ], note: "Changing the server or its port can interrupt a direct connection to this node."),
        Block(
            .ble, [[F("ble", "Bluetooth Peers", flags)]],
            note: "Allow compatible nearby peers to connect over Bluetooth."),
        Block(
            .diag, [[F("probe", "rnprobe Responder", flags)]],
            note: "Allow this node to respond to Reticulum probe requests."),
        Block(
            .telemetry,
            [
                [
                    F("telemetry", "Telemetry", flags),
                    F("interval", "Announce interval (hours)", range: 0...24, bytes: 1),
                ]
            ] + [[F("telemetry_neighbours", "Radio neighbours", flags)]]
                + (1...4).map { [F("requester\($0)", "Requester \($0) (LXMF address)")] },
            note: "Only the listed requesters can ask for telemetry."),
        Block(
            .battery,
            [
                [F("guard", "Battery Guard", flags)],
                [
                    F("sleep", "Sleep below (V)", range: 2.5...4.5, bytes: 2),
                    F("wake", "Wake above (V)", range: 2.5...4.5, bytes: 2),
                ],
                [F("check", "Check every (minutes)", range: 1...999, bytes: 2)],
            ], note: "The node checks the battery periodically while asleep."),
        Block(
            .radio,
            [
                [
                    F("freq", "Frequency (MHz)", range: 137...1020, bytes: 4),
                    F(
                        "bw", "Bandwidth",
                        ["7.8", "10.4", "15.6", "20.8", "31.25", "41.7", "62.5", "125", "250", "500"].map {
                            $0 + " kHz"
                        }, bytes: 4),
                ],
                [
                    F("sf", "Spreading Factor", (5...12).map { "SF\($0)" }),
                    F("cr", "Coding Rate", ["4/5", "4/6", "4/7", "4/8"]),
                ],
                [
                    F("tx", "TX Power (dBm)", range: 2...30, bytes: 1),
                    F("announces", "LoRa announces", ["All", "Exclude backbones", "None"]),
                ],
            ]),
        Block(
            .radio,
            [
                [
                    F("air15", "15s limit (%)", range: 0...25, bytes: 1),
                    F("air60", "1hr limit (%)", range: 0...25, bytes: 1),
                    F("airTransit", "Transit 1hr limit (%)", range: 0...25, bytes: 1),
                ]
            ], title: "Airtime limits", icon: "timer", note: "Set a limit to 0 to disable it."),
        Block(
            .ifac,
            [
                [F("ifac", "IFAC", flags)], [F("network", "Network Name")], [F("passphrase", "Passphrase")],
            ], note: "The network name and passphrase must match the other peers on this interface."),
        Block(
            .advert,
            [
                [F("advert", "Advertise Device", flags)],
                [
                    F("lat", "Latitude (°)", range: -90...90, bytes: 4),
                    F("lon", "Longitude (°)", range: -180...180, bytes: 4),
                ],
                [F("jitter", "Randomize Offset", flags), F("publish", "Publish Network Access (IFAC)", flags)],
            ], note: "Advertising can publish the node’s location to the network."),
        Block(
            .options,
            [
                [
                    F("blank", "Display blanking (minutes)", range: 0...255, bytes: 1),
                    F("rotate", "Display Orientation", ["0°", "90°", "180°", "270°"]),
                ]
            ], note: "Set blanking to 0 to keep the display on."),
    ]
    return items
}()

let fields = blocks.flatMap(\.fields)
