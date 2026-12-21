import SwiftUI

/// Share the same destinations between the toolbar and the settings switcher.
struct SavedNodeMenuItems: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        ForEach(m.profile.nodes) { node in
            Button {
                m.openNode(.saved(node.id))
            } label: {
                let title = "\(node.name) · \(node.id.abbreviated)"
                if node.id == m.node.id {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
        if m.page != .add {
            Divider()
            if m.page == .settings {
                Button("Edit saved node…") { m.editSavedNode() }
            }
            Button("Add node…") { m.openNode(.add) }
        }
    }
}

/// Keep each saved node one click away while editing the connection or adding a node.
struct SavedNodeList: View {
    @EnvironmentObject var m: Manager

    var body: some View {
        Line().padding(.horizontal, 10).padding(.vertical, 12)
        Text("SAVED NODES").font(.system(size: 12, weight: .bold)).tracking(1).foregroundStyle(Color.pale)
            .padding(.leading, 12).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(m.profile.nodes) { node in
                        SavedNodeRow(node: node, current: node.id == m.node.id) {
                            m.openNode(.saved(node.id))
                        }
                    }
                }
            }
            .onAppear { reader.scrollTo(m.node.id, anchor: .center) }
        }
    }
}

/// Distinguish nodes with the same name by address, even in a narrow sidebar.
private struct SavedNodeRow: View {
    let node: Device
    let current: Bool
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 16)).frame(width: 23)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(node.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        if current { Image(systemName: "checkmark").font(.caption.bold()) }
                    }
                    Text(node.id.abbreviated).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color.pale).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(current || hovered ? Color.ice : .white)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(hovered ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(current ? "Back to \(node.name), current node" : "Open \(node.name)")
        .accessibilityValue(node.id)
        .help("\(node.name) · \(node.id)")
    }
}
