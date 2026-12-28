import Foundation

/// A read remains bound to its destination even when the user changes sections.
struct TelemetryRequest: Identifiable {
    let id = UUID()
    let node: String
    let interval: Int?
    var message = "Connecting to Reticulum…"
    var sent: Date?
    var stopping = false
}

enum TelemetrySchedule {
    static let intervals = [300, 900, 1_800, 3_600, 10_800, 21_600]
    static let requesters = (1...4).map { "requester\($0)" }

    /// Keep a full minute between transmissions, including across restart or cancellation.
    static func cooldown(for node: Device, now: Date) -> Int {
        guard let sent = node.telemetryLastRequest else { return 0 }
        return Int(min(60, max(0, 60 - now.timeIntervalSince(sent))).rounded(.up))
    }

    /// Select the oldest due node first. A failed connection also counts as a polling attempt.
    static func due(in profile: Profile, now: Date) -> Device? {
        profile.nodes.filter { node in
            guard let interval = node.telemetryInterval, intervals.contains(interval),
                  node.allowsTelemetry(from: profile.identity), cooldown(for: node, now: now) == 0 else {
                return false
            }
            return now.timeIntervalSince(node.telemetryLastAttempt ?? .distantPast) >= Double(interval)
        }.min { ($0.telemetryLastAttempt ?? .distantPast) < ($1.telemetryLastAttempt ?? .distantPast) }
    }
}

extension Device {
    /// A firmware updater does not automatically have telemetry permission.
    func allowsTelemetry(from address: String) -> Bool {
        validHash(address) && settings["telemetry"] == "Enabled"
            && TelemetrySchedule.requesters.contains { settings[$0]?.lowercased() == address.lowercased() }
    }
}

/// Bind consent to the local identity, board and exact requester list under review.
struct TelemetryRemoval: Equatable {
    let nodeID: String
    let address: String
    let requesters: [String]
}

extension Manager {
    typealias TelemetryTransport = @MainActor (String, @escaping EngineClient.Update) async throws -> EngineReply

    var canPollTelemetry: Bool {
        page == .settings && hasNode && profile.configured && canNavigate && !firmwareBusy && neighbourRequest == nil
    }

    var telemetrySetupFields: [String] { ["telemetry"] + TelemetrySchedule.requesters }

    var telemetrySetupKnown: Bool {
        telemetrySetupFields.allSatisfy { received.contains($0) && !unsupported.contains($0) && node.settings[$0] != nil }
    }

    /// Only a live, supported slot can prove this Mac will retain access after a partial read.
    var telemetryRemoval: TelemetryRemoval? {
        let address = profile.identity.lowercased()
        guard validHash(address) else { return nil }
        let slots = TelemetrySchedule.requesters.filter { received.contains($0) && !unsupported.contains($0) }
        guard slots.contains(where: { changes[$0] != nil && node.settings[$0]?.lowercased() == address }) else {
            return nil
        }
        let proposed = slots.map { value($0).lowercased() }
        guard !proposed.contains(address) else { return nil }
        return TelemetryRemoval(nodeID: node.id, address: address, requesters: proposed)
    }

    /// Prepare a permission only with verified fields and an empty slot. Never overwrite another requester.
    func stageTelemetrySetup() {
        guard telemetrySetupKnown, page == .settings, hasNode, panel == nil, !reading,
              !connecting, telemetryRequest == nil, neighbourRequest == nil, validHash(profile.identity) else { return }
        let slots = TelemetrySchedule.requesters
        if !slots.contains(where: { value($0).lowercased() == profile.identity.lowercased() }) {
            guard let available = slots.first(where: { value($0).isEmpty }) else { return }
            edit(available, profile.identity)
        }
        edit("telemetry", "Enabled")
    }

    /// Persist only local preferences. Board authorization is reviewed separately.
    func setTelemetryInterval(_ interval: Int?) {
        guard hasNode, panel == nil, telemetryRequest == nil, neighbourRequest == nil, !reading, !connecting,
              interval.map({ TelemetrySchedule.intervals.contains($0) && node.allowsTelemetry(from: profile.identity) })
                ?? true else { return }
        profile.nodes[profile.current].telemetryInterval = interval
        save()
    }

    /// Reload the selected history without accepting delayed results for a previous destination.
    func loadTelemetryHistory() async {
        let address = node.id
        guard hasNode, telemetryLog.address != address else { return }
        telemetryLog = TelemetryLog(address: address, loading: true)
        do {
            let records = try await telemetryStore.load(updater: profile.identity, node: address)
            guard node.id == address, telemetryLog.loading else { return }
            telemetryLog = TelemetryLog(address: address, samples: records)
        } catch {
            guard node.id == address, telemetryLog.loading else { return }
            telemetryLog = TelemetryLog(address: address, issue: "Could not read the local telemetry history.")
        }
    }

    /// A correction or removal must not transfer local readings to a different device.
    func forgetTelemetry(for address: String) {
        if telemetryLog.address == address { telemetryLog = TelemetryLog() }
        if neighbourLog.address == address { resetNeighbours() }
        let updater = profile.identity
        Task {
            do { try await neighbourStore.remove(updater: updater, node: address) }
            catch { issue = "Could not remove the old neighbour tables on this Mac." }
            do { try await telemetryStore.remove(updater: updater, node: address) }
            catch { issue = "Could not remove the old telemetry history on this Mac." }
        }
    }

    /// Start at most one poll at a time and pause during startup, editing, reviews and updates.
    func scheduleTelemetry() async {
        while !Task.isCancelled {
            if canPollTelemetry, let due = TelemetrySchedule.due(in: profile, now: .now) {
                readTelemetry(automatic: due.id)
            }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }

    /// Bind one operation to an address and capture its initial configuration before yielding the main actor.
    func readTelemetry(automatic: String? = nil, transport: TelemetryTransport? = nil) {
        guard canPollTelemetry else { return }
        let now = Date()
        let destination = automatic ?? node.id
        guard let index = profile.nodes.firstIndex(where: { $0.id == destination }),
              TelemetrySchedule.cooldown(for: profile.nodes[index], now: now) == 0 else { return }
        if automatic != nil {
            guard TelemetrySchedule.due(in: profile, now: now)?.id == destination else { return }
        } else if telemetrySetupKnown && !node.allowsTelemetry(from: profile.identity) {
            return
        }
        let request = TelemetryRequest(node: destination, interval: automatic == nil ? nil : profile.nodes[index].telemetryInterval)
        telemetryRequest = request
        profile.nodes[index].telemetryLastAttempt = now
        save()
        telemetryTask = Task {
            await runTelemetry(request, transport: transport ?? fetchTelemetry)
        }
    }

    /// Both types of telemetry share a single per-node budget. Reserve it on send
    /// and extend it on receipt to include the latency of a slow radio path.
    func reserveTelemetryMinute(for address: String, at time: Date) {
        guard let index = profile.nodes.firstIndex(where: { $0.id == address }) else { return }
        profile.nodes[index].telemetryLastRequest = time
        save()
    }

    /// Start the reply countdown when the engine reports transmission, after any announce and path discovery.
    private func telemetryProgress(_ reply: EngineReply, request: TelemetryRequest) {
        guard telemetryRequest?.id == request.id else { return }
        if let message = reply.message { telemetryRequest?.message = message }
        if reply.step == 1, telemetryRequest?.sent == nil,
           let index = profile.nodes.firstIndex(where: { $0.id == request.node }) {
            let now = Date()
            telemetryRequest?.sent = now
            profile.nodes[index].telemetryLastAttempt = now
            reserveTelemetryMinute(for: request.node, at: now)
        }
    }

    /// Never attribute a cancelled or late response to the next request.
    private func runTelemetry(_ request: TelemetryRequest, transport: TelemetryTransport) async {
        defer {
            if telemetryRequest?.id == request.id {
                telemetryTask = nil
                telemetryRequest = nil
            }
        }
        guard !Task.isCancelled, telemetryRequest?.id == request.id else { return }
        let sample: TelemetrySample
        var issueText = ""
        do {
            let result = try await transport(request.node) { [weak self] reply in
                self?.telemetryProgress(reply, request: request)
            }
            guard let values = result.telemetry else { throw EngineFailure.invalid }
            let reading = TelemetrySample(values: values, duration: result.duration, interval: request.interval,
                                          batteryPercent: result.batteryPercent, requestRoute: result.route)
            guard reading.valid else { throw EngineFailure.invalid }
            sample = reading
        } catch {
            guard !Task.isCancelled else { return }
            issueText = error.localizedDescription
            let timeout = issueText.localizedCaseInsensitiveContains("timed out")
            sample = TelemetrySample(values: [:], failure: timeout ? "Timed out" : "Failed", interval: request.interval)
        }
        guard !Task.isCancelled, telemetryRequest?.id == request.id,
              let index = profile.nodes.firstIndex(where: { $0.id == request.node }) else { return }
        if sample.failure != nil {
            profile.nodes[index].telemetryLastAttempt = sample.date
            save()
        } else {
            // Enforce the node’s cooldown after a successful reply even on a slow route.
            reserveTelemetryMinute(for: request.node, at: sample.date)
        }
        do {
            let records = try await telemetryStore.append(sample, updater: profile.identity, node: request.node)
            guard telemetryRequest?.id == request.id, node.id == request.node else { return }
            telemetryLog = TelemetryLog(address: request.node, samples: records, issue: issueText)
        } catch {
            let warning = "Could not save telemetry history on this Mac."
            if node.id == request.node {
                let prior = telemetryLog.address == node.id ? telemetryLog.samples : []
                telemetryLog = TelemetryLog(address: node.id, samples: Array(prior.suffix(TelemetryStore.capacity - 1)) + [sample],
                                            issue: warning)
            } else {
                issue = warning
            }
        }
    }
}
