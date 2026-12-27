import Foundation

/// Never merge an older saved pair into the pages of a refresh in progress.
struct NeighbourLog {
    var address = ""
    var updater = ""
    var snapshot: NeighbourSnapshot?
    var partial: NeighbourSnapshot?
    var issue = ""
    var loading = false
    var announcedNames = [String: String]()
}

/// One explicit user action can span multiple signed requests and cooldowns.
struct NeighbourRequest: Identifiable {
    let id = UUID()
    let node: String
    let updater: String
    let full: Bool
    var table = "direct"
    var offset = 0
    var message = "Connecting to Reticulum…"
    var stopping = false
    var waiting = false

    /// Describe the current read or the distinct neighbours already heard in this refresh.
    func headline(after partial: NeighbourSnapshot?) -> String {
        if stopping { return "Stopping the neighbour check…" }
        guard waiting else { return nextCheck(in: 0) }
        guard let direct = partial?.direct else { return "Waiting to check for nearby nodes" }
        let count = Set((direct.entries + (partial?.relayed?.entries ?? [])).map(\.identity)).count
        if partial?.relayed == nil {
            switch count {
            case 0: return "Your node hasn’t heard any neighbours directly."
            case 1: return "Your node heard 1 neighbour directly."
            default: return "Your node heard \(count) neighbours directly."
            }
        }
        return count == 1 ? "Found 1 neighbour so far." : "Found \(count) neighbours so far."
    }

    /// Show what will happen automatically when the node can answer again.
    func nextCheck(in seconds: Int) -> String {
        let target = table == "direct" ? "direct neighbours" : "neighbours heard through a relay"
        let action = offset == 0 ? "Checking for \(target)" : "Checking for more \(target)"
        guard seconds > 0 else { return action + "…" }
        let delay = seconds == 1 ? "1 second" : "\(seconds) seconds"
        return "\(action) in \(delay)."
    }
}

extension Manager {
    typealias NeighbourTransport =
        @MainActor (String, String, Int, @escaping EngineClient.Update) async throws -> EngineReply
    typealias NeighbourWait = @MainActor (Int) async throws -> Void

    /// A requester without updater permission can query even if no settings are readable.
    var neighbourBlock: String? {
        if unsupported.contains("telemetry_neighbours") {
            return "This firmware does not support radio neighbours. RGNode 2.0.11 or later is required."
        }
        if received.contains("telemetry"), node.settings["telemetry"] == "Disabled" {
            return "Telemetry is off on this node. Enable it in Setup to collect neighbours."
        }
        if received.contains("telemetry_neighbours"), node.settings["telemetry_neighbours"] == "Disabled" {
            return "Radio neighbours is off on this node. Enable it in Setup to start collecting observations."
        }
        if telemetrySetupKnown && !node.allowsTelemetry(from: profile.identity) {
            return "This identity is not an authorized requester. Check the requester addresses in Setup."
        }
        return nil
    }

    var canRefreshNeighbours: Bool {
        canPollTelemetry && !neighbourLog.loading && neighbourBlock == nil
    }

    /// Restore the selected cache only if its owner and destination are still active.
    func loadNeighbours() async {
        let address = node.id
        let updater = profile.identity
        guard hasNode, neighbourRequest == nil,
              neighbourLog.address != address || neighbourLog.updater != updater else { return }
        neighbourLog = NeighbourLog(address: address, updater: updater, loading: true)
        do {
            let snapshot = try await neighbourStore.load(updater: updater, node: address)
            guard node.id == address, profile.identity == updater, neighbourLog.loading else { return }
            neighbourLog = NeighbourLog(address: address, updater: updater, snapshot: snapshot)
        } catch {
            guard node.id == address, profile.identity == updater, neighbourLog.loading else { return }
            neighbourLog = NeighbourLog(address: address, updater: updater,
                                       issue: "Could not read the saved neighbours on this Mac.")
        }
    }

    /// Queue the two first pages. A full read will add further offsets as they become known.
    func refreshNeighbours(
        full: Bool = false,
        wait: @escaping NeighbourWait = { seconds in try await Task.sleep(for: .seconds(seconds)) },
        transport: NeighbourTransport? = nil
    ) {
        guard canRefreshNeighbours else { return }
        let request = NeighbourRequest(node: node.id, updater: profile.identity, full: full)
        if neighbourLog.address != request.node || neighbourLog.updater != request.updater {
            neighbourLog = NeighbourLog(address: request.node, updater: request.updater)
        }
        neighbourLog.partial = nil
        neighbourLog.issue = ""
        neighbourRequest = request
        neighbourTask = Task {
            await runNeighbours(request, wait: wait, transport: transport ?? fetchNeighbours)
        }
    }

    /// During a cooldown only a timer needs to be cancelled.
    func stopNeighbours() {
        guard let current = neighbourRequest, !current.stopping else { return }
        neighbourRequest?.stopping = true
        neighbourTask?.cancel()
        if !current.waiting { interruptNeighbours() }
    }

    /// Invalidate callbacks before releasing a busy engine for the newly selected node.
    func resetNeighbours() {
        let busy = neighbourRequest?.waiting == false
        neighbourRequest = nil
        neighbourTask?.cancel()
        neighbourTask = nil
        neighbourLog = NeighbourLog()
        if busy { disconnectForNodeSwitch() }
    }

    /// Ignore delayed pages, progress and cancellations after a selection or identity change.
    private func ownsNeighbours(_ request: NeighbourRequest) -> Bool {
        neighbourRequest?.id == request.id && node.id == request.node && profile.identity == request.updater
    }

    /// Show the shared wait timer before every page, including a refresh after ordinary telemetry.
    private func waitForNeighbours(_ request: NeighbourRequest, wait: NeighbourWait) async throws {
        while true {
            try Task.checkCancellation()
            guard ownsNeighbours(request) else { throw CancellationError() }
            let remaining = TelemetrySchedule.cooldown(for: node, now: .now)
            if remaining == 0 { break }
            neighbourRequest?.waiting = true
            try await wait(remaining)
        }
        neighbourRequest?.waiting = false
        neighbourRequest?.message = "Connecting to Reticulum…"
    }

    /// Preserve a valid previous pair through a timeout, stop or incompatible collection period.
    private func runNeighbours(
        _ request: NeighbourRequest, wait: NeighbourWait, transport: NeighbourTransport
    ) async {
        defer {
            if neighbourRequest?.id == request.id {
                neighbourRequest = nil
                neighbourTask = nil
            }
        }
        var collection = NeighbourCollection(full: request.full)
        do {
            while let next = collection.pending.first {
                guard ownsNeighbours(request) else { return }
                neighbourRequest?.table = next.table
                neighbourRequest?.offset = next.offset
                try await waitForNeighbours(request, wait: wait)
                let reply = try await transport(request.node, next.table, next.offset) { [weak self] event in
                    guard let self, self.ownsNeighbours(request),
                          self.neighbourRequest?.table == next.table,
                          self.neighbourRequest?.offset == next.offset else { return }
                    if event.step == 1 {
                        self.neighbourRequest?.message = "Waiting for the node to reply."
                    } else if let message = event.message {
                        self.neighbourRequest?.message = message
                    }
                    if event.step == 1 || event.step == 2 {
                        self.reserveTelemetryMinute(for: request.node, at: .now)
                    }
                }
                guard ownsNeighbours(request) else { return }
                reserveTelemetryMinute(for: request.node, at: .now)
                try Task.checkCancellation()
                guard let page = reply.neighbours else { throw NeighbourError.malformed }
                try collection.receive(page, duration: reply.duration)
                neighbourLog.partial = collection.snapshot
            }
        } catch {
            guard ownsNeighbours(request) else { return }
            if Task.isCancelled || error is CancellationError {
                neighbourLog.issue = "Neighbour refresh cancelled."
            } else if case EngineFailure.timedOut = error {
                neighbourLog.issue = "Timed out waiting for the node. Check the connection and try again."
            } else if case EngineFailure.invalid = error {
                neighbourLog.issue = NeighbourError.malformed.localizedDescription
            } else {
                neighbourLog.issue = error.localizedDescription
            }
            return
        }
        guard ownsNeighbours(request) else { return }
        neighbourLog.snapshot = collection.snapshot
        neighbourLog.partial = nil
        if request.full && !collection.snapshot.complete {
            neighbourLog.issue = "The table order changed during this read. Some entries may be missing."
        }
        do {
            try await neighbourStore.save(collection.snapshot, updater: request.updater, node: request.node)
        } catch {
            if ownsNeighbours(request) {
                neighbourLog.issue = "Could not save this neighbour snapshot on this Mac."
            }
        }
    }
}
