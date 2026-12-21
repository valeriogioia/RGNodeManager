import SwiftUI

/// The only destination a user needs to enter is the board's Telemetry Address.
struct NodeDetailsFields: View {
    @EnvironmentObject var m: Manager

    private var editing: Bool { m.panel == .editNode }
    private var invalid: Bool {
        !m.nodeDraft.destination.isEmpty && !m.nodeDraft.isValid(updater: m.profile.identity)
    }
    private var duplicate: Bool {
        m.profile.nodes.contains { $0.id == m.nodeDraft.destination && (!editing || $0.id != m.node.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption("Telemetry Address (LXMF)")
            if editing && !m.node.canCorrectAddress {
                AddressRow(address: m.node.id)
            } else {
                HStack {
                    Entry(
                        title: "Telemetry Address (LXMF)", text: $m.nodeDraft.address,
                        hint: "32 hexadecimal characters", mono: true, invalid: invalid || (editing && duplicate))
                    IconTap(symbol: "doc.on.clipboard", hint: "Paste Telemetry Address (LXMF)") {
                        if let text = NSPasteboard.general.string(forType: .string) {
                            m.nodeDraft.address = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
                if invalid {
                    Note("Enter the board’s 32-digit Telemetry Address (LXMF).", "exclamationmark.triangle", .amber)
                } else if duplicate {
                    if editing {
                        Note("This address is already saved. Open it from Nodes.", "exclamationmark.triangle", .amber)
                    } else {
                        Note("This node is already saved. A new friendly name will replace its local name.")
                    }
                } else {
                    Note("Copy this from RGNode Setup → Telemetry (LXMF). Telemetry can stay off.")
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Caption("Friendly name (optional)")
            Entry(title: "Friendly name", text: $m.nodeDraft.friendlyName, hint: "Use the name from the board")
            Note("Only on this Mac. Leave blank to use the board’s name once received.")
        }
    }
}

/// Keep local edits separate from the remote settings review and confirmation flow.
struct EditSavedNode: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        Heading("Edit saved node")
        NodeDetailsFields()
        HStack {
            Action("Cancel", "", .muted) { m.panel = nil }.keyboardShortcut(.cancelAction)
            Spacer()
            Action(m.nodeDraft.destination == m.node.id ? "Save name" : "Save & read", "", .primary) {
                m.saveNode()
            }
            .disabled(!m.canSaveNode)
            .keyboardShortcut(.defaultAction)
        }
    }
}
