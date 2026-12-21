import AppKit
import SwiftUI

/// Capture production SwiftUI views with isolated, synthetic data and no application delegate.
@main @MainActor private enum Render {
    private static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    private static let regular = CGSize(width: 1120, height: 710)

    /// Build the same catalog from a clean checkout, without opening the real profile or Keychain.
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let data = try Data(contentsOf: root.appending(path: "tools/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard let icon = NSImage(contentsOf: root.appending(path: "Art/Icon.png")),
              let version = plist?["CFBundleShortVersionString"] as? String,
              let radio = blocks.first(where: { $0.area == .radio }) else { throw CocoaError(.fileReadCorruptFile) }
        app.applicationIconImage = icon
        let suite = UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let offline = AppUpdateServices(
            configured: false, latest: { _, _ in nil },
            download: { _, _, _ in throw URLError(.notConnectedToInternet) }, stage: { _, _ in }, discard: {})
        let updates = AppUpdates(defaults: defaults, services: offline, installed: version)
        let model = Manager(file: nil, loadIdentity: { nil }, storeIdentity: { _ in })
        model.profile.nodes = [Device(id: String(repeating: "1234abcd", count: 4), settings: [
            "freq": "868.125", "bw": "125 kHz", "sf": "SF8", "cr": "4/5", "tx": "14",
        ])]
        model.phase = .partial
        model.received = Set(fields.map(\.id)).subtracting(["cr", "air15", "air60", "airTransit"])
        model.unsupported = ["announces"]
        model.changes = ["sf": "SF9", "tx": "32"]

        try capture("Actions", actions)
        try capture("Fields", BlockView(block: radio).environmentObject(model))
        try capture("Navigation", navigation(model.node.id).environmentObject(model))
        try capture("Status", status.environmentObject(model))
        try capture("SizesShort", sizing, size: CGSize(width: 940, height: 620))
        try capture("SizesDefault", sizing)
        try capture("SizesRoomy", sizing, size: CGSize(width: 1280, height: 860))
        // Render all three Settings tabs with an ephemeral, in-memory profile.
        model.createIdentity()
        model.profile.identity = String(repeating: "abcd1234", count: 4)
        model.profile.configured = true
        model.changes = [:]
        let first = Gateway(host: "relay.example.org")
        let second = Gateway(host: "backup.example.org")
        model.page = .settings
        model.profile.link = LinkConfig(servers: [first])
        model.beginSettingsConnection()
        model.connection.servers.append(second)
        model.checks = [first.id: .ready(26), second.id: .timeout]
        let settings = SettingsWindow()
        let names: [SettingsPane: String] = [
            .general: "AppSettings", .identity: "IdentityPane", .connection: "ConnectionPane",
        ]
        for pane in SettingsPane.allCases {
            settings.pane = pane
            let view = AppSettings(updates: updates, settings: settings).environmentObject(model)
            try capture(names[pane]!, view, width: 740, inset: 0)
        }
    }

    private static var actions: some View {
        VStack(spacing: 16) {
            HStack(spacing: 18) {
                Action("Review changes", "", .primary, 39) {}
                Action("Read via LXMF", "arrow.triangle.2.circlepath", .outline, 36) {}
                Action("Add node", "plus", .link) {}
                Spacer()
                IconTap(symbol: "doc.on.doc", hint: "Copy address") {}
            }
            Line()
            HStack(spacing: 18) {
                Action("Review changes", "", .primary, 39) {}.disabled(true)
                Action("Discard", "arrow.uturn.backward", .muted, 34) {}
                Spacer()
                Action("Keep editing", "", .link, 30) {}
            }
        }
    }

    /// Show setup and node navigation roles in parallel, including compact address display.
    private static func navigation(_ address: String) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Caption("Setup")
                Line()
                SideRow(title: "Identity", icon: "key", active: false, done: true) {}
                SideRow(title: "Connection", icon: "network", active: true) {}
                SideRow(title: "Add node", icon: "plus.circle", active: false) {}
            }
            RailLine()
            VStack(alignment: .leading, spacing: 6) {
                Caption("Node settings")
                Line()
                SideRow(title: Area.radio.rawValue, icon: Area.radio.symbol, active: true, edited: true) {}
                SideRow(title: Area.battery.rawValue, icon: Area.battery.symbol, active: false, pending: true) {}
                AddressRow(address: address, compact: true).padding(.leading, 10)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private static var status: some View {
        VStack(alignment: .leading, spacing: 16) {
            Band("TCP servers", "server.rack") { Action("Test all", "waveform.path.ecg", .dark, 31) {} }
            HStack {
                TestIndicator(result: .waiting)
                Spacer()
                TestIndicator(result: .ready(26))
                Spacer()
                TestIndicator(result: .timeout)
                Spacer()
                TestIndicator(result: .failed("Failed"))
            }
            Line()
            ReadHeader()
            Note("Tests measure TCP reachability. Reading settings via LXMF verifies the route to your node.")
        }
    }

    private static var sizing: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading("Node settings")
            Band(Area.radio.rawValue, Area.radio.symbol)
            VStack(alignment: .leading, spacing: 6) {
                Caption("Frequency (MHz)")
                Entry(title: "Frequency (MHz)", text: .constant("868.125"))
            }
            HStack {
                Spacer()
                Action("Review changes", "", .primary, 39) {}
            }
        }
    }

    /// Keep a two-pixel backing scale when rendering outside any visible display.
    private final class RetinaWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
    }

    /// Use AppKit's view cache so text fields, menus and other native controls are present in the PNG.
    private static func capture(
        _ name: String, _ view: some View, size: CGSize = regular, width: CGFloat = 680, inset: CGFloat = 16
    ) throws {
        let host = NSHostingView(rootView: view
            .environment(\.managerSize, size)
            .environment(\.displayScale, 2)
            .font(.system(size: 15)).foregroundStyle(.white).tint(Color.coral)
            .padding(inset).frame(width: width).background(Color.base)
            .preferredColorScheme(.dark))
        let frame = CGRect(origin: .zero, size: host.fittingSize).integral
        let window = RetinaWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        host.sizingOptions = []
        window.contentView = host
        host.frame = frame
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2 * Int(frame.width), pixelsHigh: 2 * Int(frame.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = frame.size
        host.cacheDisplay(in: frame, to: bitmap)
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try bytes.write(to: root.appending(path: "design/kit/\(name).png"), options: .atomic)
        print("Rendered \(name) at \(Int(frame.width)) × \(Int(frame.height)) pt")
    }
}
