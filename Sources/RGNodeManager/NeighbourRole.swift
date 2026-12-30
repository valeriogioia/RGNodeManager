import SwiftUI

/// Describe only the announcements in the current radio snapshot.
enum NeighbourRole: String {
    case direct = "Direct"
    case relay = "Relay"
    case both = "Direct · Relay"

    var explanation: String {
        switch self {
        case .direct: "Your node heard this neighbour’s own announcement directly."
        case .relay: "Your node heard this neighbour forward announcements for others, but hasn’t heard its own announcement."
        case .both: "Your node heard this neighbour’s own announcements and those it forwarded for others."
        }
    }
}

/// Keep the pointer anchored to the scaled label while drawing the hint outside the zoomed canvas.
struct RoleHover: PreferenceKey {
    let role: NeighbourRole
    let pointer: Anchor<CGPoint>

    static var defaultValue: RoleHover? { nil }

    /// Ignore inactive labels in the other cards.
    static func reduce(value: inout RoleHover?, nextValue: () -> RoleHover?) {
        value = nextValue() ?? value
    }
}

/// One hover target for the role and its icon. Clicks still activate the whole card.
struct NeighbourRoleLabel: View {
    let role: NeighbourRole
    @State private var pointer: CGPoint?

    var body: some View {
        HStack(spacing: 4) {
            Text(role.rawValue)
            Image(systemName: "info.circle").accessibilityHidden(true)
        }
        .foregroundStyle(pointer == nil ? Color.pale : Color.ice)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): pointer = point
            case .ended: pointer = nil
            }
        }
        .anchorPreference(key: RoleHover.self, value: .point(pointer ?? .zero)) { anchor in
            pointer == nil ? nil : RoleHover(role: role, pointer: anchor)
        }
    }
}

/// Keep the text readable at every zoom level, just above the pointer and inside the graph edges.
struct NeighbourRoleTip: View {
    let role: NeighbourRole
    let pointer: CGPoint
    let width: CGFloat

    /// Limit horizontal movement near either edge and leave a gap above the cursor.
    static func frame(above point: CGPoint, width: CGFloat) -> CGRect {
        let span = min(330, max(0, width - 16))
        let left = min(max(8, point.x - span / 2), max(8, width - span - 8))
        return CGRect(x: left, y: 0, width: span, height: max(0, point.y - 34))
    }

    var body: some View {
        let area = Self.frame(above: pointer, width: width)
        let shape = RoundedRectangle(cornerRadius: 7)
        Text(role.explanation)
            .font(.system(size: 13)).foregroundStyle(.white)
            .multilineTextAlignment(.leading).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.sidebar, in: shape)
            .overlay(shape.strokeBorder(Color.pale.opacity(0.55)))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
            .frame(width: area.width, height: area.height, alignment: .bottom)
            .offset(x: area.minX)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
