import SwiftUI

private struct WindowSize: EnvironmentKey {
    static let defaultValue = CGSize(width: 1120, height: 710)
}

extension EnvironmentValues {
    var managerSize: CGSize {
        get { self[WindowSize.self] }
        set { self[WindowSize.self] = newValue }
    }
}

extension CGSize {
    var roomy: Bool { width >= 1220 && height >= 790 }
    var short: Bool { height < 680 }
    var railWidth: CGFloat { max(262, min(346, width * 0.248)) }
}

extension Color {
    /// Constructs an opaque sRGB color from the design palette.
    init(rgb: Int) {
        self.init(
            .sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255, opacity: 1)
    }
    static let base = Color(rgb: 0x19192f)
    static let sidebar = Color(rgb: 0x15152a)
    static let coral = Color(rgb: 0xf14161)
    static let ice = Color(rgb: 0x70d7ff)
    static let pale = Color(rgb: 0xc2c5e1)
    static let fine = Color(rgb: 0x444966)
    static let navy = Color(rgb: 0x11223d)
    static let border = Color(rgb: 0x275783)
    static let ok = Color(rgb: 0x81ed9c)
    static let amber = Color(rgb: 0xffc362)
    static let strip = Color(rgb: 0xe2e3ea)
}

struct Line: View {
    var body: some View { Color.fine.frame(height: 1) }
}

struct RailLine: View {
    var body: some View { Color.fine.frame(width: 1) }
}

struct TapStyle: ButtonStyle {
    enum Kind { case primary, outline, link, dark, muted }
    @Environment(\.managerSize) var size
    var kind: Kind = .outline
    var height: CGFloat = 38
    var wide = false
    @Environment(\.isEnabled) var enabled
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var hovered = false
    /// Apply the appropriate button contrast and interaction states.
    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = kind == .dark ? .base : kind == .link ? .ice : kind == .muted ? .pale : .white
        let fill: Color =
            kind == .primary ? (enabled ? .coral : Color(rgb: 0x56637b)) : kind == .outline ? .navy : .clear
        let rule: Color = kind == .outline ? .ice.opacity(0.7) : kind == .dark ? .base : .clear
        return configuration.label
            .font(.system(size: height > 45 ? (size.roomy ? 21 : 18) : (size.roomy ? 16 : 14), weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, kind == .link || kind == .muted ? 5 : 16)
            .frame(maxWidth: wide ? .infinity : nil).frame(height: height)
            .background(fill).background(hovered && enabled ? fg.opacity(0.09) : .clear)
            .brightness(configuration.isPressed ? -0.085 : (hovered && enabled ? 0.045 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(rule))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduce ? 0.985 : 1)
            .opacity(enabled ? 1 : (kind == .primary ? 0.8 : 0.5))
            .onHover { hovered = $0 }
    }
}

struct Action: View {
    let title: String
    let icon: String
    let style: TapStyle
    let run: () -> Void
    /// Create a text action with an optional leading or trailing symbol.
    init(
        _ title: String, _ icon: String = "", _ kind: TapStyle.Kind = .outline, _ height: CGFloat = 38,
        wide: Bool = false, run: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.style = TapStyle(kind: kind, height: height, wide: wide)
        self.run = run
    }
    var body: some View {
        Button(action: run) {
            HStack(spacing: 8) {
                if !icon.isEmpty && icon != "arrow.right" { Image(systemName: icon) }
                Text(title).lineLimit(1)
                if icon == "arrow.right" { Image(systemName: icon) }
            }
        }.buttonStyle(style)
    }
}

struct IconTap: View {
    let symbol: String
    let hint: String
    var color: Color = .ice
    var perform: () -> Void
    var body: some View {
        Button(action: perform) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(color).frame(width: 22)
        }
        .buttonStyle(TapStyle(kind: .muted, height: 32)).help(hint).accessibilityLabel(hint)
    }
}

struct Band<Accessory: View>: View {
    let title: String, icon: String
    @Environment(\.managerSize) var size
    let right: Accessory
    /// Build a section heading with an optional trailing control.
    init(_ title: String, _ icon: String, @ViewBuilder right: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.icon = icon
        self.right = right()
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 22)
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer()
            right
        }.foregroundStyle(Color.sidebar).font(.system(size: size.roomy ? 22 : 19, weight: .bold))
            .padding(.leading, 13).padding(.trailing, 7).frame(height: size.short ? 37 : (size.roomy ? 50 : 43))
            .background(Color.strip, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct Caption: View {
    @Environment(\.managerSize) var size
    let text: String
    /// Label a control using the current window size.
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: size.roomy ? 17 : 14, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

struct Note: View {
    let text: String
    var icon: String
    var tint: Color
    /// Present inline help or an error alongside a symbol.
    init(_ text: String, _ icon: String = "info.circle", _ tint: Color = .pale) {
        self.text = text
        self.icon = icon
        self.tint = tint
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
        }.font(.system(size: 14)).foregroundStyle(tint)
    }
}

struct Entry: View {
    let title: String
    @Binding var text: String
    var hint = ""
    var options: [String] = []
    var secret = false
    var changed = false
    var mono = false
    var invalid = false
    @FocusState private var focused: Bool
    @Environment(\.managerSize) var size
    var body: some View {
        Group {
            if !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { item in
                        Button {
                            text = item
                        } label: {
                            if item == text { Label(item, systemImage: "checkmark") } else { Text(item) }
                        }
                    }
                } label: {
                    HStack {
                        Text(text.isEmpty ? hint : text).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .medium)).foregroundStyle(
                            Color.pale)
                    }
                    .frame(maxWidth: .infinity).frame(height: 36).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            } else if secret {
                SecureField("", text: $text, prompt: Text(hint).foregroundStyle(Color.pale.opacity(0.74))).focused(
                    $focused
                ).privacySensitive()
            } else {
                TextField("", text: $text, prompt: Text(hint).foregroundStyle(Color.pale.opacity(0.74))).focused(
                    $focused)
            }
        }.accessibilityLabel(title).textFieldStyle(.plain)
            .font(.system(size: size.roomy ? 17 : 15, design: mono ? .monospaced : .default)).foregroundStyle(
                mono ? Color.ice : .white
            )
            .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: size.short ? 34 : (size.roomy ? 45 : 38))
            .background(Color.navy, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    invalid ? Color.amber : changed ? .coral : focused ? .ice : .border,
                    lineWidth: changed || focused ? 2 : 1))
    }
}

struct SideRow: View {
    let title: String, icon: String
    let active: Bool
    var done = false
    var pending = false
    var edited = false
    let select: () -> Void
    @State private var hover = false
    @Environment(\.managerSize) var size
    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: done ? "checkmark.circle" : icon).font(.system(size: 16, weight: .medium)).frame(
                    width: 23
                )
                .foregroundStyle(done ? Color.ok : (active ? Color.coral : .pale))
                Text(title).lineLimit(1).minimumScaleFactor(0.82).font(
                    .system(size: size.roomy ? 16 : 14, weight: active ? .semibold : .regular)
                ).foregroundStyle(active ? Color.coral : .white)
                Spacer(minLength: 0)
                if edited { Circle().fill(Color.coral).frame(width: 6, height: 6) }
                if pending { Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(Color.ice) }
            }.padding(.horizontal, 10).frame(height: size.short ? 31 : (size.roomy ? 44 : 36))
                .background(
                    active ? Color.coral.opacity(0.15) : hover ? Color.white.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .overlay(alignment: .leading) { if active { Capsule().fill(Color.coral).frame(width: 3, height: 25) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

extension String {
    var abbreviated: String { String(prefix(8)) + "…" + String(suffix(8)) }
}

struct AddressRow: View {
    @EnvironmentObject var model: Manager
    let address: String
    var compact = false
    var body: some View {
        HStack(spacing: 6) {
            Text(compact ? address.abbreviated : address).lineLimit(1).minimumScaleFactor(0.75).accessibilityLabel(
                address
            ).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(Color.ice).textSelection(
                .enabled)
            IconTap(symbol: "doc.on.doc", hint: "Copy address") { model.copy(address) }
        }
    }
}

struct Heading: View {
    @Environment(\.managerSize) var size
    let title: String
    /// Display a page title in the current window size.
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: size.roomy ? 37 : 31, weight: .bold)).tracking(-0.75).accessibilityAddTraits(
            .isHeader)
    }
}
