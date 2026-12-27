import SwiftUI

extension Block {
    /// Keep a single schema field for review and encoding while exposing its switch above the disclosure.
    var withoutNeighbourSwitch: Block {
        var result = self
        result.rows = rows.map { $0.filter { $0.id != "telemetry_neighbours" } }.filter { !$0.isEmpty }
        return result
    }
}

/// Edit only a verified setting. Enabling collection never assigns a requester.
struct NeighbourSetting: View {
    @EnvironmentObject private var m: Manager
    private let field = "telemetry_neighbours"
    private var allowed: Bool {
        m.telemetrySetupKnown && m.value("telemetry") == "Enabled"
            && TelemetrySchedule.requesters.contains { validHash(m.value($0)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if m.unsupported.contains(field) {
                Note("Radio neighbours requires RGNode 2.0.11 or later.", "info.circle", .amber)
            } else if !m.received.contains(field) || m.node.settings[field] == nil {
                let cached = m.node.settings[field].map { "Cached value: \($0). " } ?? ""
                Note("Radio neighbours · \(cached)Read node settings to check availability.", "info.circle")
                if m.telemetrySetupKnown && !m.reading {
                    Action("Read node settings", "arrow.clockwise", .outline, 36) { m.read(resume: true) }
                        .disabled(!m.canNavigate)
                }
            } else {
                Toggle(isOn: Binding(get: { m.value(field) == "Enabled" },
                                     set: { m.edit(field, $0 ? "Enabled" : "Disabled") })) {
                    HStack {
                        Text("Radio neighbours").font(.headline)
                        Text(m.value(field)).foregroundStyle(Color.pale)
                        if m.changes[field] != nil {
                            Label("Changed", systemImage: "pencil").foregroundStyle(Color.coral)
                        }
                    }
                }
                .toggleStyle(.switch).controlSize(.regular)
                .disabled(m.telemetryRequest != nil || (!allowed && m.value(field) != "Enabled"))
                if !allowed {
                    Note("Enable telemetry and list a requester to collect radio observations. Updater access alone does not grant permission to read them.", "lock", .amber)
                }
                Note("The node records LoRa and Bluetooth announces in memory. Review changes to apply this setting. Restarting clears both tables.", "antenna.radiowaves.left.and.right")
            }
        }.telemetryInset()
    }
}
