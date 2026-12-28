import SwiftUI

struct TestIndicator: View {
    let result: TestResult

    var body: some View {
        HStack(spacing: 6) {
            switch result {
            case .waiting:
                Text("Not tested").foregroundStyle(Color.pale)
            case .testing:
                ProgressView().controlSize(.small)
                Text("Testing…")
            case .ready(let ms):
                Image(systemName: "checkmark.circle").foregroundStyle(Color.ok)
                Text("Reachable · \(ms) ms")
            case .timeout:
                Image(systemName: "clock").foregroundStyle(Color.amber)
                Text("Timed out")
            case .failed:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.amber)
                Text("Failed")
            }
        }.font(.system(size: 14)).lineLimit(1).minimumScaleFactor(0.85)
    }
}

struct ServerRow: View {
    @EnvironmentObject var m: Manager
    @Binding var server: Gateway

    var body: some View {
        let result = m.checks[server.id] ?? .waiting
        let portValid = (1...65535).contains(Int(server.port) ?? 0)
        HStack(spacing: 14) {
            Entry(
                title: "Host or IP address", text: $server.host, hint: "Hostname or IP",
                invalid: !server.host.isEmpty && portValid && !server.valid)
                .disabled(m.connecting)
            Entry(title: "Port", text: $server.port, hint: "4242", invalid: !portValid).frame(width: 82)
                .disabled(m.connecting)
            TestIndicator(result: result).frame(width: 150, alignment: .leading)
            Action("Test", "", .outline, 32) { m.test(server) }
                .disabled(!m.canTestTCP(server)).frame(width: 66)
            IconTap(symbol: "trash", hint: "Remove server", color: .pale) {
                let key = server.id
                m.checks[key] = nil
                m.connection.servers.removeAll { $0.id == key }
            }.disabled(m.connecting)
        }.onChange(of: [server.host, server.port]) { _, _ in m.checks[server.id] = nil }
        if case .failed(let reason) = result, reason != "Failed" {
            Note(reason, "exclamationmark.triangle", .amber)
        }
    }
}

struct Connections: View {
    var closeSettings: (() -> Void)? = nil
    @Environment(\.managerSize) var size
    @EnvironmentObject var m: Manager
    @State private var ports: [String] = []

    private var busy: Bool { m.connecting || m.otherCheck == .testing }
    private var inSettings: Bool { closeSettings != nil }
    private var canApply: Bool { !inSettings || (m.settingsConnectionActive && m.canNavigate && m.neighbourRequest == nil) }
    private var blockedActions: String { m.connection.mode == .tcp ? "saving" : "testing or saving" }
    private var valid: Bool {
        m.connection.valid && (m.connection.mode != .usb || ports.contains(m.connection.usb))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Reticulum Connection").padding(.bottom, 5)
            Text(detail).foregroundStyle(Color.pale).fixedSize(horizontal: false, vertical: true)
            if inSettings {
                connectionFeedback.padding(.top, 8)
            }
            tabs.disabled(busy).padding(.top, size.roomy ? 22 : 13).padding(.bottom, size.roomy ? 24 : 16)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: size.roomy ? 15 : (size.short ? 8 : 12)) {
                        if m.connection.mode == .tcp {
                            tcp
                        } else {
                            Band(m.connection.mode.rawValue, m.connection.mode.icon)
                            if m.connection.mode == .usb { radio } else { shared }
                            HStack {
                                Action("Test connection", "waveform.path.ecg") { m.testOther() }.disabled(!valid || !canApply)
                                TestIndicator(result: m.otherCheck)
                            }
                            if m.otherCheck == .testing && !m.statusText.isEmpty {
                                Note(m.statusText)
                            }
                            if case .failed(let reason) = m.otherCheck, m.issue.isEmpty && reason != "Failed" {
                                Note(reason, "exclamationmark.triangle", .amber)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                    .onChange(of: m.connection.servers.count) { old, new in
                        if new > old { reader.scrollTo("add", anchor: .bottom) }
                    }
                }
            }
            Line()
            HStack {
                if let closeSettings {
                    Action(m.settingsConnectionDirty ? "Cancel" : "Done", "", .muted) { closeSettings() }
                } else {
                    Action(m.editingLink ? "Back to node" : "Back", "arrow.left", m.editingLink ? .link : .muted) {
                        m.backFromSetup()
                    }.keyboardShortcut(.cancelAction)
                }
                Spacer()
                if m.connecting && m.otherCheck != .testing {
                    ProgressView().controlSize(.small)
                    Text(m.statusText.isEmpty ? "Connecting…" : m.statusText)
                        .foregroundStyle(Color.pale).lineLimit(2)
                }
                if inSettings && m.settingsConnectionDirty && !m.connecting {
                    Text("Unsaved changes").font(.system(size: 14)).foregroundStyle(Color.pale)
                }
                Action(inSettings || m.editingLink ? "Save connection" : "Save & continue",
                       inSettings ? "" : "arrow.right", .primary, 40) {
                    m.saveLink()
                }.disabled(!valid || !canApply || (inSettings && !m.settingsConnectionDirty))
            }.disabled(busy).padding(.top, 16)
        }
        .disabled(busy && m.connection.mode != .tcp).padding(.horizontal, 30).padding(.vertical, 23)
    }

    @ViewBuilder private var connectionFeedback: some View {
        if m.reading {
            HStack {
                if m.settingsConnectionSaved && !m.settingsConnectionDirty {
                    Note("Connection saved. Reading the current node…", "checkmark.circle", .ok)
                } else {
                    Note("Finish or stop the current read before \(blockedActions).")
                }
                Spacer()
                Action("Stop read", "stop", .outline, 30) { m.stopRead() }
            }
        } else if m.neighbourRequest != nil {
            Note("Finish or stop the neighbour refresh before \(blockedActions).")
        } else if m.telemetryRequest != nil {
            Note("Wait for the telemetry request to finish before \(blockedActions).")
        } else if !m.changes.isEmpty {
            Note("Review or discard your node changes before \(blockedActions).", "exclamationmark.triangle", .amber)
        } else if m.panel != nil || m.managingKey {
            Note("Finish the current task before \(blockedActions).")
        } else if !m.settingsConnectionIssue.isEmpty {
            Note(m.settingsConnectionIssue, "exclamationmark.triangle", .amber)
        } else if m.settingsConnectionSaved && !m.settingsConnectionDirty {
            Note("Connection saved for all nodes.", "checkmark.circle", .ok)
        }
    }

    private var tabs: some View {
        HStack(spacing: 24) {
            ForEach(Mode.allCases, id: \.self) { mode in
                let current = m.connection.mode == mode
                Button {
                    if !current {
                        m.connection.mode = mode
                        m.otherCheck = .waiting
                        if inSettings { m.settingsConnectionIssue = "" }
                        else { m.issue = "" }
                    }
                } label: {
                    Label(mode.rawValue, systemImage: mode.icon)
                        .font(.system(size: size.roomy ? 18 : 15, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? Color.coral : .pale).padding(.horizontal, 4).frame(height: 44)
                        .overlay(alignment: .bottom) { if current { Color.coral.frame(height: 3) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var tcp: some View {
        Band("TCP servers", "server.rack") {
            Action("Test all", "waveform.path.ecg", .dark, 31) { m.testAllTCP() }
                .disabled(!m.canTestAllTCP)
        }
        HStack(spacing: 14) {
            Caption("Host or IP address").frame(maxWidth: .infinity, alignment: .leading)
            Caption("Port").frame(width: 82, alignment: .leading)
            Caption("TCP test").frame(width: 150, alignment: .leading)
            Spacer().frame(width: 66)
            Spacer().frame(width: 32)
        }.padding(.top, 6)
        Line()
        ForEach($m.connection.servers) { server in
            ServerRow(server: server)
            Line()
        }
        Action("Add server", "plus", .link, 30) { m.connection.servers.append(Gateway()) }
            .disabled(busy || m.connection.servers.count >= 64).id("add")
        if m.connection.servers.isEmpty {
            Note("Add a server to join Reticulum over TCP.")
        } else if !valid && m.connection.servers.contains(where: { !$0.host.isEmpty }) {
            Note(
                "Use a unique host and port for each server. Enter a hostname or IP address and a port from 1 to 65535.",
                "exclamationmark.triangle", .amber)
        } else {
            Note("Tests measure TCP reachability. Reading settings via LXMF verifies the route to your node.")
        }
    }

    private var radio: some View {
        VStack(alignment: .leading, spacing: size.short ? 6 : 12) {
            Caption("RNode serial device")
            HStack {
                Entry(
                    title: "RNode serial device", text: $m.connection.usb, hint: "Select a serial port",
                    options: ports, mono: true
                )
                .disabled(ports.isEmpty)
                IconTap(symbol: "arrow.clockwise", hint: "Refresh serial ports") {
                    ports = m.serialPorts
                    m.otherCheck = .waiting
                }
            }
            if ports.isEmpty || (!m.connection.usb.isEmpty && !ports.contains(m.connection.usb)) {
                Note("Connect your RNode over USB and refresh the serial ports.", "cable.connector", .amber)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    Caption("Frequency (MHz)")
                    Entry(
                        title: "Frequency in MHz", text: $m.connection.usbFreq,
                        invalid: !(137...3000).contains(Double(m.connection.usbFreq) ?? 0))
                }
                VStack(alignment: .leading) {
                    Caption("Bandwidth")
                    Entry(
                        title: "Bandwidth", text: $m.connection.usbBW,
                        options: [
                            "7.8", "10.4", "15.6", "20.8", "31.25", "41.7", "62.5", "125", "203.125",
                            "250", "406.25", "500", "812.5", "1625",
                        ].map { $0 + " kHz" })
                }
                VStack(alignment: .leading) {
                    Caption("TX power (dBm)")
                    Entry(
                        title: "TX power in dBm", text: $m.connection.usbPower,
                        invalid: !(0...37).contains(Int(m.connection.usbPower) ?? -1))
                }
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    Caption("Spreading Factor")
                    Entry(title: "Spreading Factor", text: $m.connection.usbSF, options: (5...12).map { "SF\($0)" })
                }
                VStack(alignment: .leading) {
                    Caption("Coding Rate")
                    Entry(title: "Coding Rate", text: $m.connection.usbCR, options: ["4/5", "4/6", "4/7", "4/8"])
                }
            }
            if !valid && ports.contains(m.connection.usb) {
                Note(
                    "Enter 137–3000 MHz with up to six decimals and 0–37 dBm in whole numbers.",
                    "exclamationmark.triangle", .amber)
            } else {
                Note("Match your peers using radio settings supported by your device and allowed locally.")
            }
        }
        .onAppear { ports = m.serialPorts }
        .onChange(of: [
            m.connection.usb, m.connection.usbFreq, m.connection.usbBW,
            m.connection.usbPower, m.connection.usbSF, m.connection.usbCR,
        ]) { _, _ in
            m.otherCheck = .waiting
        }
    }

    private var shared: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shared Reticulum instance").font(.headline)
            Note(
                "Start a shared Reticulum instance on this Mac, then test the connection. RGNode Manager uses the interfaces that instance already has open."
            )
        }.padding(.vertical, 8)
    }

    private var detail: String {
        switch m.connection.mode {
        case .tcp: "Use one or more TCP servers to join Reticulum."
        case .instance: "Use a shared Reticulum instance on this Mac."
        case .usb: "Connect to Reticulum through a local LoRa radio."
        }
    }
}
