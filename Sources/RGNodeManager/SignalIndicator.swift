import SwiftUI

/// A text-labelled five-step guide to a single received signal value.
struct SignalIndicator: View {
    let title: String
    let value: String
    let unit: String
    let rating: SignalRating?
    var inline = false

    private var color: Color {
        switch rating {
        case .excellent, .good: .ok
        case .fair, .weak: .amber
        case .poor: .coral
        case nil: .pale
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let stack = inline ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            stack {
                Text(title).foregroundStyle(Color.pale)
                if inline { Spacer(minLength: 4) }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: inline ? 15 : 24, weight: .semibold)).monospacedDigit()
                    Text(unit).foregroundStyle(Color.pale)
                }
            }
            if let rating {
                HStack(spacing: 3) {
                    ForEach(0..<5) { index in
                        Capsule().fill(index < rating.rawValue ? color : Color.fine)
                            .frame(width: inline ? 30 : 17, height: 6)
                    }
                    Text(rating.label).fontWeight(.semibold).foregroundStyle(color).padding(.leading, 5)
                }
            } else {
                Text(value == "—" ? "Not reported" : "Rating unavailable").foregroundStyle(Color.pale)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value) \(unit), \(rating?.label ?? "rating unavailable")")
    }
}
