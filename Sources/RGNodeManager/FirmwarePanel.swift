import SwiftUI

/// A node-scoped sheet with an explicit install action after the read-only version check.
struct FirmwarePanel: View {
    @EnvironmentObject var m: Manager
    @State private var confirm = false

    private var state: FirmwareState { m.firmware }

    var body: some View {
        Heading("Firmware update")
        HStack {
            Text(m.node.name).lineLimit(1).fontWeight(.semibold)
            Spacer()
            AddressRow(address: m.node.id, compact: true)
        }
        if let plan = state.plan {
            versions(plan)
        }
        switch state.phase {
        case .checking, .installing:
            progress
        case .reviewed:
            if let plan = state.plan { review(plan) }
        case .complete:
            Note("The node passed its self-test. The installed firmware matches the release.", "checkmark.circle.fill", .ok)
            Action("Reload settings", "arrow.clockwise", .primary, 40, wide: true) {
                m.panel = nil
                m.read()
            }.keyboardShortcut(.defaultAction)
        case .failed:
            Note(state.message, "exclamationmark.triangle", .amber)
            HStack {
                closeButton
                Spacer()
                Action("Check again", "arrow.clockwise") { m.checkFirmware() }
            }
        }
    }

    /// Keep the installed version and official notes visible throughout the update.
    private func versions(_ plan: FirmwarePlan) -> some View {
        let route = plan.info.route
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(plan.info.boardName, systemImage: "cpu")
                Spacer()
                Label(route.label, systemImage: route.connection == .lora ? "antenna.radiowaves.left.and.right" : "network")
                    .foregroundStyle(Color.pale).font(.system(size: 13))
            }
            Line()
            HStack(spacing: 18) {
                if plan.available && state.phase != .complete {
                    version("Installed", plan.current.tag, .white)
                    Image(systemName: "arrow.right").foregroundStyle(Color.pale)
                    version("Available", plan.latest.tag, .ice)
                } else {
                    version("Installed", plan.latest.tag, .ok)
                }
                Spacer()
                Link(destination: plan.latest.notes) {
                    Label("Release notes", systemImage: "arrow.up.right.square")
                }.foregroundStyle(Color.ice).font(.system(size: 14))
            }
            if let warning = route.warning {
                Note(warning, "exclamationmark.triangle", .amber)
            }
        }
        .padding(16).background(Color.sidebar, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fine))
    }

    /// Show a single tag with its role and a legible numeric baseline.
    private func version(_ caption: String, _ tag: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.system(size: 13)).foregroundStyle(Color.pale)
            Text(tag).font(.system(size: 21, weight: .semibold)).foregroundStyle(color)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    /// Explain blockers before requesting any signing credentials or transmitting an offer.
    @ViewBuilder private func review(_ plan: FirmwarePlan) -> some View {
        if !plan.available {
            Note("Your node is up to date.", "checkmark.circle.fill", .ok)
        } else if plan.info.sequence == UInt32.max {
            Note("The firmware sequence has reached its limit. Check the board before updating.", "exclamationmark.triangle", .amber)
        } else if plan.canInstall {
            if plan.info.route.canChoosePacing {
                Toggle(isOn: $m.firmware.radioPacing) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Slow down for LoRa").font(.headline)
                        Text(state.radioPacing
                             ? "\(plan.info.radioDelay) Turn off only if every hop uses IP."
                             : "Sending at network speed can overload a radio relay. Turn on if any hop uses LoRa or you’re unsure.")
                            .font(.system(size: 14)).foregroundStyle(Color.pale)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch).controlSize(.regular)
            }
            Note("Manager will verify the official images, sign the update on this Mac and send it via LXMF.", "checkmark.shield")
            Note("Keep the node powered and the app open. The board will restart and run a self-test.", "power", .amber)
        }
        HStack {
            closeButton
            Spacer()
            if plan.canInstall {
                let paused = plan.info.pausedID
                Action(paused == nil ? "Install \(plan.latest.tag)…" : "Resume update…",
                       "arrow.down.circle", .primary, 40) { confirm = true }
                    .confirmationDialog("Install \(plan.latest.tag) on \(m.node.name)?",
                                        isPresented: $confirm, titleVisibility: .visible) {
                        if let paused {
                            Button("Resume or Replace and Restart", role: .destructive) {
                                m.installFirmware(replacing: paused)
                            }
                        } else {
                            Button("Install and Restart") { m.installFirmware() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        let route = plan.info.route
                        let radio = route.connection == .lora || (route.canChoosePacing && state.radioPacing)
                        let duration = radio ? "Radio transfers can take hours." : "The transfer may take several minutes."
                        let recovery = paused == nil ? "" : "The board already has an unfinished update. If its signature differs, this replaces that transfer with \(plan.latest.tag). The board can reuse matching complete blocks. "
                        Text("\(recovery)\(duration) Manager will confirm the update after the self-test. An unconfirmed trial rolls back after 15 minutes.")
                    }
            } else if !plan.info.route.available {
                Action("Check again", "arrow.clockwise") { m.checkFirmware() }
            }
        }
    }

    private var closeButton: some View {
        Action("Close", "", .muted) { m.panel = nil }.keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private var progress: some View {
        if let fraction = state.fraction {
            ProgressView(value: fraction).tint(Color.ice)
        } else {
            ProgressView().progressViewStyle(.linear).tint(Color.ice)
        }
        HStack(alignment: .top) {
            Text(state.stopping ? "Stopping…" : state.message).foregroundStyle(Color.pale)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let fraction = state.fraction {
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
        }
        if state.phase == .checking {
            Action("Stop", "stop.circle", .outline, 36, wide: true) { m.stopFirmware() }
                .disabled(state.stopping)
        } else if (state.fraction ?? 0) < 0.90 {
            Action("Stop before restart", "stop.circle", .outline, 36, wide: true) { m.stopFirmware() }
                .disabled(state.stopping || m.managingKey)
        } else {
            Note("Keep Manager open until it verifies the running image.", "clock")
        }
    }
}
