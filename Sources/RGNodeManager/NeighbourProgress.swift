import SwiftUI

/// Stay visible while switching sections or waiting for the shared telemetry cooldown.
struct NeighbourProgress: View {
    @EnvironmentObject private var m: Manager

    var body: some View {
        if let request = m.neighbourRequest {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    let table = request.table == "direct" ? "Heard directly" : "Heard through a relay"
                    let count = m.neighbourLog.partial?.count ?? 0
                    let action = request.waiting ? "Next" : "Reading"
                    Text("\(action) · \(table) · \(count) total received").fontWeight(.semibold)
                    if request.waiting && !request.stopping {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let seconds = TelemetrySchedule.cooldown(for: m.node, now: tick.date)
                            Text("Next request in \(seconds) s · One reply per minute, shared with telemetry.")
                                .monospacedDigit()
                        }
                    } else {
                        Text(request.message)
                    }
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Action(request.stopping ? "Stopping…" : "Stop", "stop.circle", .outline, 32) {
                    m.stopNeighbours()
                }.disabled(request.stopping).accessibilityLabel("Stop neighbour refresh")
            }
            .font(.system(size: 14)).foregroundStyle(Color.pale)
            .fixedSize(horizontal: false, vertical: true).telemetryInset(12)
        }
    }
}
