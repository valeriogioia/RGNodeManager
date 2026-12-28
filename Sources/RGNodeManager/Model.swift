import SwiftUI

enum NodeDestination: Equatable {
    case saved(String)
    case add
}

enum Page { case welcome, restore, connection, add, settings }
enum Panel: String, Identifiable {
    case identity, editNode, firmware, review, sending, success, failed, remove
    var id: String { rawValue }
}
enum TestResult: Equatable {
    case waiting, testing
    case ready(Int)
    case timeout
    case failed(String)
}
enum ReadPhase { case idle, fetching, waiting, paused, partial, ready }

@MainActor final class Manager: ObservableObject {
    @Published var profile = Profile()
    @Published var page = Page.welcome
    @Published var panel: Panel?
    @Published var pendingDestination: NodeDestination?
    @Published var section = Area.ip
    @Published var connection = LinkConfig() {
        didSet {
            guard settingsConnectionActive, connection != oldValue else { return }
            settingsConnectionSaved = false
            settingsConnectionIssue = ""
        }
    }
    @Published private(set) var settingsConnectionActive = false
    @Published private(set) var settingsConnectionSaved = false
    @Published var settingsConnectionIssue = ""
    var settingsConnectionDirty: Bool { settingsConnectionActive && connection != profile.link }
    @Published var checks: [UUID: TestResult] = [:]
    @Published var otherCheck = TestResult.waiting
    @Published var nodeDraft = NodeDraft()
    @Published var restored = ""
    @Published var filename = ""
    @Published private(set) var identityStorage: IdentityStorage = .keychain
    @Published var issue = ""
    @Published var changes = [String: String]()
    @Published var phase = ReadPhase.idle
    @Published var received = Set<String>()
    @Published var unsupported = Set<String>()
    @Published var progressStep = 0
    @Published var connecting = false
    @Published var managingKey = false
    @Published var cancelling = false
    @Published var firmware = FirmwareState()
    @Published var telemetryRequest: TelemetryRequest?
    @Published var telemetryLog = TelemetryLog()
    var telemetryTask: Task<Void, Never>?
    let telemetryStore: TelemetryStore
    @Published var neighbourLog = NeighbourLog()
    @Published var neighbourRequest: NeighbourRequest?
    var neighbourTask: Task<Void, Never>?
    let neighbourStore: NeighbourStore
    private var firmwareTask: Task<Void, Never>?
    var firmwareBusy: Bool { panel == .firmware && firmware.busy }
    @Published var statusText = ""
    @Published var notice = ""

    private var noticeTask: Task<Void, Never>?
    private var checkEpoch = UUID()
    private var generation = UUID()
    private var identity: UpdaterIdentity?
    private(set) var expectedAddress = ""
    private(set) var profileUnavailable = false
    private let file: URL?
    private let loadIdentity: () throws -> UpdaterIdentity?
    private let storeIdentity: (UpdaterIdentity) throws -> Void
    private let engine: EngineClient
    var imported: UpdaterIdentity?

    static var location: URL {
        URL.applicationSupportDirectory.appendingPathComponent("RGNode Manager", isDirectory: true)
            .appendingPathComponent("profile.json")
    }

    /// Restore the same identity on every launch. Never generate a replacement silently.
    init(
        file: URL?, loadIdentity: @escaping () throws -> UpdaterIdentity? = Vault.load,
        storeIdentity: @escaping (UpdaterIdentity) throws -> Void = Vault.insert, client: EngineClient? = nil
    ) {
        self.file = file
        telemetryStore = TelemetryStore(profile: file)
        neighbourStore = NeighbourStore(profile: file)
        self.loadIdentity = loadIdentity
        self.storeIdentity = storeIdentity
        engine =
            client
            ?? EngineClient(
                storage: (file ?? Self.location).deletingLastPathComponent()
                    .appendingPathComponent("Network", isDirectory: true))
        if let file {
            do {
                profile = try Profile.load(file)
                expectedAddress = profile.identity
                profile.identity = ""
                if profile.identityFile != nil {
                    identityStorage = .file
                    return
                }
            } catch {
                profileUnavailable = true
                issue = "Could not read the saved configuration. Check your profile and reopen the app."
                return
            }
        }
        do {
            guard let key = try loadIdentity() else {
                if !expectedAddress.isEmpty { throw VaultError.missing }
                return
            }
            try activate(key, identityFile: nil, persist: expectedAddress.isEmpty)
        } catch { issue = error.localizedDescription }
    }

    var hasNode: Bool { profile.nodes.indices.contains(profile.current) }
    var node: Device { hasNode ? profile.nodes[profile.current] : Device(id: "") }
    var reading: Bool { phase == .fetching || phase == .waiting }
    var editingLink: Bool { profile.configured && hasNode }
    var canNavigate: Bool { identity != nil && panel == nil && !managingKey && !connecting && changes.isEmpty && !reading && telemetryRequest == nil }
    var modified: [Field] { fields.filter { changes[$0.id] != nil } }
    var totalBytes: Int { modified.reduce(0) { $0 + $1.size(changes[$1.id] ?? "") } }
    var readyToSend: Bool {
        !changes.isEmpty && problem == nil && modified.count == changes.count
            && modified.allSatisfy { received.contains($0.id) && !unsupported.contains($0.id) } && !reading
            && !connecting && hasNode && panel != .sending && telemetryRequest == nil && neighbourRequest == nil
    }
    var problem: String? {
        if totalBytes > 268 { return "Over 268 bytes. Send fewer changes at once." }
        if changes["telemetry_neighbours"] == "Enabled" {
            guard received.contains("telemetry"), !unsupported.contains("telemetry"), value("telemetry") == "Enabled"
            else { return "Enable telemetry before turning on radio neighbours." }
            guard telemetrySetupKnown, TelemetrySchedule.requesters.contains(where: { validHash(value($0)) })
            else { return "Read the requester slots and allow at least one requester." }
        }
        for f in modified where f.error(value(f.id)) != nil { return "Check \(f.label)." }
        if changes["sleep"] != nil || changes["wake"] != nil {
            guard received.isSuperset(of: ["sleep", "wake"]), let wake = Double(value("wake")),
                let sleep = Double(value("sleep")), wake > sleep
            else { return "Read both voltages. Wake voltage must exceed sleep voltage." }
        }
        for i in 0..<4 where changes["peer\(i)"] != nil || changes["host\(i)"] != nil {
            if value("peer\(i)") == "Enabled" && value("host\(i)").isEmpty { return "Enter a host for backbone \(i)." }
        }
        return nil
    }
    var serialPorts: [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return entries.filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/" + $0 }
    }

    /// Keep connection details separate from the private updater and its passphrase.
    func save() {
        guard let file, !profile.identity.isEmpty else { return }
        do { try profile.persist(to: file) } catch {
            issue = "Could not save your profile. Check Application Support permissions."
        }
    }

    /// Show short-lived feedback, replacing any previous notification.
    func message(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { self?.notice = "" }
        }
    }

    /// Commit the location before enabling navigation. Switching storage keeps the current session and drafts.
    private func activate(_ key: UpdaterIdentity, identityFile: String?, persist: Bool) throws {
        guard !profileUnavailable, expectedAddress.isEmpty || expectedAddress == key.address else {
            throw VaultError.mismatch
        }
        var updated = profile
        updated.identity = key.address
        updated.identityFile = identityFile
        if persist, let file {
            do { try updated.persist(to: file) } catch { throw VaultError.profile }
        }
        if profile.identity != updated.identity { resetNeighbours() }
        profile = updated
        identityStorage = identityFile == nil ? .keychain : .file
        guard identity == nil else { return }
        identity = key
        expectedAddress = key.address
        issue = ""
        discardImport()
        connection = profile.link
        page = !profile.configured ? .welcome : (hasNode ? .settings : .add)
        if page == .settings { read() }
    }

    /// Save a new or restored identity, or copy the existing one without replacing any previous key.
    private func saveUpdater(
        in storage: IdentityStorage, chooseFile: IdentityFileChoice, key: () throws -> UpdaterIdentity
    ) throws {
        switch storage {
        case .file:
            guard let (url, password) = try chooseFile() else { return }
            guard password.count >= 12 else { throw VaultError.passphrase }
            let updater = try key()
            try Backup.save(Backup.seal(updater, password: password), to: url)
            try activate(updater, identityFile: url.path, persist: true)
        case .keychain:
            let updater = try key()
            if let existing = try loadIdentity() {
                guard existing.material == updater.material else { throw VaultError.keychainConflict }
            } else {
                try storeIdentity(updater)
            }
            try activate(updater, identityFile: nil, persist: true)
        }
    }

    /// Stage a choice during onboarding. After activation, migrate only the shared updater.
    func selectIdentityStorage(_ storage: IdentityStorage, chooseFile: IdentityFileChoice = { nil }) throws {
        guard !profileUnavailable, storage != identityStorage else { return }
        guard let identity else {
            guard profile.identityFile == nil else { throw VaultError.missing }
            identityStorage = storage
            return
        }
        try saveUpdater(in: storage, chooseFile: chooseFile) { identity }
    }

    /// Only a verified encrypted copy of the saved updater can unlock or relocate a file profile.
    func unlockIdentity(from url: URL, password: String) throws {
        guard identity == nil, let path = profile.identityFile else { throw VaultError.missing }
        let key = try Backup.open(Backup.read(from: url), password: password)
        try activate(key, identityFile: url.path, persist: path != url.path)
    }

    /// Install a new identity only if there is no previous updater to recover.
    func createIdentity(chooseFile: IdentityFileChoice = { nil }) {
        guard identity == nil, !profileUnavailable else { return }
        do {
            guard expectedAddress.isEmpty else { throw VaultError.missing }
            try saveUpdater(in: identityStorage, chooseFile: chooseFile) { try UpdaterIdentity() }
        } catch { issue = error.localizedDescription }
    }

    /// Commit the chosen backup after the user checks its public destination.
    func restoreIdentity(chooseFile: IdentityFileChoice = { nil }) {
        guard let imported, identity == nil, !profileUnavailable, profile.identityFile == nil else { return }
        guard expectedAddress.isEmpty || expectedAddress == imported.address else {
            issue = "This backup does not match your saved updater address."
            return
        }
        do {
            try saveUpdater(in: identityStorage, chooseFile: chooseFile) { imported }
        } catch { issue = error.localizedDescription }
    }

    /// Return the active key for explicit, encrypted export only.
    func exportIdentity(password: String) throws -> Data {
        guard let identity else { throw VaultError.missing }
        return try Backup.seal(identity, password: password)
    }

    /// Keep a public release key with this identity. An optional signer lives separately in Keychain.
    func rememberReleaseKey(_ key: ReleasePublicKey) {
        guard identity != nil else { return }
        profile.releasePublicKey = key.hex
        save()
    }

    /// Copy the exact 64-character board value, never arbitrary text or file contents.
    func copyReleaseKey() {
        guard let key = profile.releasePublicKey.flatMap(ReleasePublicKey.init) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key.hex, forType: .string)
        message("Release public key copied")
    }

    /// Drop imported material on cancellation or after saving the selected identity.
    func discardImport() {
        imported = nil
        restored = ""
        filename = ""
    }

    /// Copy only a public address to the general pasteboard.
    func copy(_ text: String) {
        guard validHash(text) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message("Address copied")
    }

    /// Return to the current node or to identity setup before any nodes exist.
    func backFromSetup() {
        guard canNavigate else { return }
        if hasNode {
            openNode(.saved(node.id))
        } else {
            resetConnectionDraft()
            page = .welcome
        }
    }

    /// Leave the active connection untouched and ignore outstanding TCP probe results.
    private func resetConnectionDraft() {
        checkEpoch = UUID()
        if !settingsConnectionActive { issue = "" }
        settingsConnectionIssue = ""
        settingsConnectionSaved = false
        checks = [:]
        otherCheck = .waiting
        connection = profile.link
    }

    /// Keep a single connection draft across Settings tabs and changes of the selected node.
    func beginSettingsConnection() {
        guard !settingsConnectionActive, identity != nil, profile.configured, hasNode, page != .connection else { return }
        settingsConnectionActive = true
        resetConnectionDraft()
    }

    /// Close only the Settings editor after the user has resolved any unsaved changes.
    func endSettingsConnection() {
        guard settingsConnectionActive, !connecting else { return }
        resetConnectionDraft()
        settingsConnectionActive = false
    }

    /// Begin a fresh edit of the persisted network configuration.
    func openConnection() {
        guard canNavigate, neighbourRequest == nil, !settingsConnectionActive else { return }
        resetConnectionDraft()
        page = .connection
    }

    /// Navigate using the saved link. Only a different node needs a new LXMF read.
    func openNode(_ destination: NodeDestination, discardDraft: Bool = false) {
        guard canNavigate, profile.configured else { return }
        if case .saved(let id) = destination, !profile.nodes.contains(where: { $0.id == id }) { return }
        if page == .connection && connection != profile.link && !discardDraft {
            pendingDestination = destination
            return
        }
        pendingDestination = nil
        if page == .connection { resetConnectionDraft() }
        switch destination {
        case .saved(let id):
            guard let index = profile.nodes.firstIndex(where: { $0.id == id }) else { return }
            if index == profile.current {
                if page != .settings { issue = "" }
                page = .settings
            } else {
                select(index)
            }
        case .add:
            beginAdd()
        }
    }

    /// Accept the configuration only after the actual Reticulum engine starts.
    func saveLink() { connect(testOnly: false) }

    /// Attach to a local daemon or initialize the selected physical RNode.
    func testOther() { connect(testOnly: true) }

    /// Validate the draft through the engine, with an injectable startup boundary for offline tests.
    @discardableResult
    func connect(testOnly: Bool, startup: (@MainActor (LinkConfig) async throws -> Void)? = nil) -> Task<Void, Never>? {
        guard canNavigate, neighbourRequest == nil, let identity, connection.valid, settingsConnectionActive || page == .connection else { return nil }
        let inSettings = settingsConnectionActive
        let link = connection
        connecting = true
        statusText = "Starting Reticulum…"
        if inSettings {
            settingsConnectionSaved = false
            settingsConnectionIssue = ""
        } else {
            issue = ""
        }
        if testOnly { otherCheck = .testing }
        return Task {
            let start = DispatchTime.now()
            defer {
                connecting = false
                if !reading { statusText = "" }
            }
            do {
                if testOnly { engine.shutdown() }
                if let startup {
                    try await startup(link)
                } else {
                    try await engine.connect(identity: identity, link: link) { reply in
                        self.statusText = reply.message ?? ""
                    }
                }
                try Task.checkCancellation()
                guard link == connection else {
                    engine.shutdown()
                    otherCheck = .waiting
                    return
                }
                if testOnly {
                    engine.shutdown()
                    otherCheck = .ready(
                        max(1, Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)))
                    return
                }
                var updated = profile
                updated.link = link
                updated.configured = true
                if let file {
                    do { try updated.persist(to: file) } catch {
                        throw EngineFailure.rejected("Could not save the connection. Check Application Support permissions.")
                    }
                }
                profile = updated
                connecting = false
                if inSettings {
                    settingsConnectionSaved = true
                } else {
                    page = hasNode ? .settings : .add
                    nodeDraft = NodeDraft()
                }
                if page == .settings && hasNode { read() }
            } catch {
                engine.shutdown()
                if inSettings { settingsConnectionIssue = error.localizedDescription }
                else { issue = error.localizedDescription }
                if testOnly { otherCheck = .failed("Failed") }
            }
        }
    }

    /// Reachability probes use independent TCP sockets and never reconfigure the Reticulum session.
    private var editingTCP: Bool {
        connection.mode == .tcp && (settingsConnectionActive || page == .connection) && identity != nil
    }

    /// Keep a valid row testable even if a different server is incomplete or already being tested.
    func canTestTCP(_ server: Gateway) -> Bool {
        editingTCP && server.valid && connection.servers.contains(server) && checks[server.id] != .testing
    }

    var canTestAllTCP: Bool { editingTCP && connection.valid && !checks.values.contains(.testing) }

    /// Start one probe per server only for a valid, idle set of rows.
    func testAllTCP() {
        guard canTestAllTCP else { return }
        for server in connection.servers { test(server) }
    }

    /// Ignore stale TCP results after a host, port or screen changes.
    func test(_ server: Gateway) {
        guard canTestTCP(server), let probe = TCPProbe(server: server) else { return }
        checks[server.id] = .testing
        let epoch = checkEpoch
        Task {
            let result = await probe.run()
            guard checkEpoch == epoch, checks[server.id] == .testing, connection.servers.contains(server) else {
                return
            }
            checks[server.id] = result
        }
    }

    /// Open an empty destination form without changing the saved selection.
    func beginAdd() {
        guard canNavigate, profile.configured else { return }
        issue = ""
        resetNeighbours()
        nodeDraft = NodeDraft()
        page = .add
    }

    /// Store one copy of each LXMF destination and start reading it.
    func add() {
        guard canNavigate, profile.configured, nodeDraft.isValid(updater: profile.identity) else { return }
        let hash = nodeDraft.destination
        if let index = profile.nodes.firstIndex(where: { $0.id == hash }) {
            if let alias = nodeDraft.alias { profile.nodes[index].friendlyName = alias }
            select(index)
            return
        }
        profile.nodes.append(Device(id: hash, friendlyName: nodeDraft.alias))
        select(profile.nodes.count - 1)
    }

    /// Edit only local metadata. A verified destination stays tied to its cached settings.
    func editSavedNode() {
        guard page == .settings, hasNode, canNavigate else { return }
        nodeDraft = NodeDraft(address: node.id, friendlyName: node.friendlyName ?? "")
        panel = .editNode
    }

    var canSaveNode: Bool {
        guard panel == .editNode, hasNode, nodeDraft.isValid(updater: profile.identity) else { return false }
        if nodeDraft.destination == node.id { return true }
        return node.canCorrectAddress && !profile.nodes.contains { $0.id == nodeDraft.destination }
    }

    /// Reopen a corrected address, or save just the friendly name without any radio traffic.
    func saveNode() {
        guard canSaveNode, !reading, !connecting, changes.isEmpty else { return }
        let corrected = nodeDraft.destination != node.id
        profile.nodes[profile.current].friendlyName = nodeDraft.alias
        panel = nil
        if corrected {
            forgetTelemetry(for: node.id)
            profile.nodes[profile.current].nodeIdentity = nil
            profile.nodes[profile.current].firmwareSignature = nil
            profile.nodes[profile.current].telemetryInterval = nil
            profile.nodes[profile.current].telemetryLastRequest = nil
            profile.nodes[profile.current].telemetryLastAttempt = nil
            profile.nodes[profile.current].id = nodeDraft.destination
            select(profile.current)
        } else {
            save()
        }
    }

    /// Keep the address and cached fields tied to a single selection.
    func select(_ index: Int) {
        guard canNavigate, profile.nodes.indices.contains(index) else { return }
        resetNeighbours()
        profile.current = index
        section = .ip
        page = .settings
        read()
        save()
    }

    /// Forget local metadata only. This never changes the node.
    func removeNode() {
        guard panel == .remove, hasNode, !reading, !connecting, changes.isEmpty else { return }
        panel = nil
        if profile.nodes.count == 1 {
            guard !settingsConnectionDirty else {
                issue = "Save or discard the connection changes in Settings before removing the last node."
                return
            }
            endSettingsConnection()
        }
        resetNeighbours()
        forgetTelemetry(for: node.id)
        profile.nodes.remove(at: profile.current)
        profile.current = 0
        received = []
        unsupported = []
        phase = .idle
        if hasNode {
            select(0)
        } else {
            beginAdd()
            save()
        }
    }

    /// Protected values are write-only. A saved marker is never a password.
    func value(_ id: String) -> String {
        if let draft = changes[id] { return draft }
        if fields.contains(where: { $0.id == id && $0.secret }) { return "" }
        return node.settings[id] ?? ""
    }

    /// Only a live, supported field can join a transaction.
    func edit(_ id: String, _ value: String) {
        guard received.contains(id), !unsupported.contains(id), panel != .sending,
            let field = fields.first(where: { $0.id == id })
        else { return }
        let unchanged = field.secret ? value.isEmpty : value == node.settings[id]
        changes[id] = unchanged ? nil : value
    }

    /// Cache bounded public values, replacing secret data with presence markers.
    func merge(_ reply: EngineReply) {
        guard hasNode else { return }
        if let hash = reply.nodeIdentity, validHash(hash), hash.contains(where: { $0 != "0" }) {
            profile.nodes[profile.current].nodeIdentity = hash.lowercased()
        }
        for field in fields {
            let key = field.id
            if reply.unsupported?.contains(key) == true {
                unsupported.insert(key)
                profile.nodes[profile.current].settings[key] = nil
            } else if let value = reply.values?[key], value.utf8.count <= 256 {
                profile.nodes[profile.current].settings[key] = field.secret && !value.isEmpty ? "set" : value
                unsupported.remove(key)
            } else {
                continue
            }
            received.insert(key)
        }
    }

    /// Prioritize the selected section and request only unanswered keys on resume.
    func read(resume: Bool = false) {
        guard let identity, hasNode, !reading, panel == nil, !connecting, telemetryRequest == nil,
              neighbourRequest == nil, resume || changes.isEmpty else { return }
        if !resume {
            received = []
            unsupported = []
        }
        let first = blocks.filter { $0.area == section || (section == .ip && $0.area == .name) }.flatMap(\.fields).map(
            \.id)
        let order = first + fields.map(\.id).filter { !first.contains($0) }
        let missing = order.filter { !received.contains($0) }
        guard !missing.isEmpty else {
            phase = .ready
            return
        }
        phase = .fetching
        issue = ""
        statusText = "Connecting to Reticulum…"
        generation = UUID()
        let token = generation
        let command = EngineCommand(op: "read", node: node.id, keys: missing)
        let update: EngineClient.Update = { [weak self] reply in
            guard let self, self.generation == token else { return }
            if let message = reply.message { self.statusText = message }
            self.merge(reply)
            self.phase = .waiting
        }
        Task {
            guard token == generation else { return }
            do {
                try await engine.connect(identity: identity, link: profile.link, update: update)
                guard token == generation else { return }
                let reply = try await engine.request(command, seconds: 900, update: update)
                guard token == generation else { return }
                merge(reply)
                phase = received.count == fields.count ? .ready : .partial
                if phase == .ready { profile.nodes[profile.current].lastRead = Date() }
            } catch {
                guard token == generation else { return }
                issue = error.localizedDescription
                phase = .partial
            }
            statusText = ""
            save()
        }
    }

    /// Invalidate in-flight replies before making the UI available again.
    func stopRead() {
        guard reading else { return }
        generation = UUID()
        engine.shutdown()
        phase = .paused
        statusText = ""
        save()
    }

    /// Recheck the reviewed requester list at the point of transmission, including for keyboard actions.
    func canSubmitReview(confirmedRemoval: TelemetryRemoval?) -> Bool {
        panel == .review && readyToSend && confirmedRemoval == telemetryRemoval
    }

    /// Start exactly one bounded transaction. Completion requires an authenticated confirmation.
    func send(confirmedRemoval: TelemetryRemoval? = nil) {
        guard let identity, canSubmitReview(confirmedRemoval: confirmedRemoval) else { return }
        progressStep = 0
        issue = ""
        statusText = "Checking node status…"
        panel = .sending
        cancelling = false
        let command = EngineCommand(op: "set", node: node.id, values: changes)
        let update: EngineClient.Update = { [weak self] reply in
            if let message = reply.message { self?.statusText = message }
            if let step = reply.step { self?.progressStep = step }
        }
        Task {
            defer {
                cancelling = false
                statusText = ""
            }
            do {
                try await engine.connect(identity: identity, link: profile.link, update: update)
                guard !cancelling else { throw EngineFailure.rejected("Cancelled before transmission.") }
                let reply = try await engine.request(command, seconds: 1200, update: update)
                merge(reply)
                changes.removeAll()
                panel = .success
                save()
            } catch {
                issue = error.localizedDescription
                panel = .failed
            }
        }
    }

    /// Give the protocol a chance to cancel a trial while the helper remains alive.
    func cancelTrial() {
        guard panel == .sending, !cancelling, progressStep < 3 else { return }
        cancelling = true
        engine.cancel()
    }

    /// Use the same authenticated session as settings and firmware, one operation at a time.
    func fetchTelemetry(_ address: String, update: @escaping EngineClient.Update) async throws -> EngineReply {
        guard let identity else { throw VaultError.missing }
        try await engine.connect(identity: identity, link: profile.link, update: update)
        try Task.checkCancellation()
        return try await engine.request(EngineCommand(op: "telemetry", node: address), seconds: 600, update: update)
    }

    /// Request one authenticated table page through the same LXMF engine as ordinary telemetry.
    func fetchNeighbours(_ address: String, table: String, offset: Int,
                         update: @escaping EngineClient.Update) async throws -> EngineReply {
        guard let identity else { throw VaultError.missing }
        try await engine.connect(identity: identity, link: profile.link, update: update)
        try Task.checkCancellation()
        let command = EngineCommand(op: "neighbours", node: address, table: table, offset: offset)
        return try await engine.request(command, seconds: 600, update: update)
    }

    /// Poll the active helper while the neighbour view is visible. Never block a board operation.
    func resolveNeighbourNames(_ snapshot: NeighbourSnapshot) {
        let address = node.id
        let updater = profile.identity
        guard page == .settings, section == .telemetry, profile.configured, hasNode, panel == nil, neighbourBlock == nil,
              !settingsConnectionActive, !connecting, !reading, !firmwareBusy, telemetryRequest == nil,
              neighbourRequest == nil || neighbourRequest?.waiting == true,
              neighbourLog.address == address, neighbourLog.updater == updater,
              (neighbourLog.partial ?? neighbourLog.snapshot) == snapshot else { return }
        let saved = NeighbourNames.local(profile.nodes)
        let targets = snapshot.identities.filter { saved[$0] == nil }
        guard !targets.isEmpty else { return }
        engine.requestNames(targets, updater: updater, link: profile.link) { [weak self] reply in
            guard let self, self.node.id == address, self.profile.identity == updater,
                  self.neighbourLog.address == address, self.neighbourLog.updater == updater,
                  (self.neighbourLog.partial ?? self.neighbourLog.snapshot) == snapshot,
                  let values = reply.values else { return }
            let checked = NeighbourNames.checked(values, requested: targets)
            if checked != self.neighbourLog.announcedNames { self.neighbourLog.announcedNames = checked }
        }
    }

    /// Stop the active table request without touching another transaction.
    func interruptNeighbours() {
        if neighbourRequest != nil { engine.cancel() }
    }

    /// Drop any pending page before starting a session for a new selection.
    func disconnectForNodeSwitch() {
        engine.shutdown()
    }

    /// Interrupt only a telemetry request, never a firmware transaction or a settings trial.
    func stopTelemetry() {
        guard telemetryRequest != nil, telemetryRequest?.stopping == false else { return }
        telemetryRequest?.stopping = true
        telemetryTask?.cancel()
        engine.cancel()
    }

    /// Release resources after the quit decision is final.
    func close() {
        resetNeighbours()
        generation = UUID()
        firmwareTask?.cancel()
        telemetryTask?.cancel()
        telemetryRequest = nil
        engine.shutdown()
    }
}

extension Manager {
    /// Apply only progress from the active firmware request. Keep the last known transfer percentage.
    private func firmwareProgress(_ reply: EngineReply) {
        guard firmwareBusy else { return }
        firmware.applyProgress(reply)
    }

    /// Check a selected node on demand without unlocking its release key or changing its settings.
    func checkFirmware() {
        guard let identity, page == .settings, hasNode, firmwareTask == nil, neighbourRequest == nil,
              canNavigate || (panel == .firmware && firmware.canRetryCheck) else { return }
        firmware = FirmwareState()
        panel = .firmware
        let destination = node.id
        firmwareTask = Task {
            defer { firmwareTask = nil }
            do {
                try await engine.connect(identity: identity, link: profile.link, update: firmwareProgress)
                let reply = try await engine.request(
                    EngineCommand(op: "firmwareInfo", node: destination), seconds: 600, update: firmwareProgress)
                try Task.checkCancellation()
                guard let info = reply.firmware else { throw EngineFailure.invalid }
                try info.checkState()
                firmware.message = "Checking official RGNode releases on GitHub…"
                let releases = try await FirmwareCatalog.check(
                    board: info.board, imageSize: info.imageSize, imageHash: info.imageHash)
                try Task.checkCancellation()
                guard destination == node.id, panel == .firmware else { return }
                firmware.plan = FirmwarePlan(
                    node: destination, info: info, current: releases.current, latest: releases.latest)
                firmware.phase = .reviewed
            } catch {
                if Task.isCancelled {
                    panel = nil
                } else {
                    firmware.phase = .failed
                    firmware.message = error.localizedDescription
                }
            }
        }
    }

    /// Bind the pacing choice to the reviewed route. Keep the signing key on this side of the pipe.
    private func authorize(_ plan: FirmwarePlan, patch: FirmwarePatch,
                           replaceUpdateID: String?) async throws -> EngineCommand? {
        let bytes = try plan.signingBytes(patch)
        guard let key = try await firmwareSigningKey() else { return nil }
        try Task.checkCancellation()
        guard node.id == plan.node, replaceUpdateID == nil || plan.info.pausedID == replaceUpdateID else {
            throw EngineFailure.invalid
        }
        let signature = try FirmwarePlan.resumeSignature(for: bytes, key: key, cached: node.firmwareSignature)
        var updated = profile
        updated.nodes[updated.current].firmwareSignature = signature
        if let file { try updated.persist(to: file) }
        profile = updated
        return EngineCommand(
            op: "firmwareInstall", node: plan.node, publicKey: key.publicKey.rawRepresentation,
            signature: signature, reviewedRoute: plan.info.route,
            radioPacing: !plan.info.route.canChoosePacing || firmware.radioPacing,
            replaceUpdateID: replaceUpdateID)
    }

    /// Bind the install to the reviewed release and keep the Mac awake through the trial.
    func installFirmware(replacing pausedID: String? = nil) {
        guard panel == .firmware, firmware.phase == .reviewed, firmwareTask == nil,
              let plan = firmware.plan, plan.canInstall, node.id == plan.node, changes.isEmpty else { return }
        firmware.phase = .installing
        firmware.message = "Downloading and verifying the official firmware images…"
        firmwareTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Updating RGNode firmware")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                firmwareTask = nil
            }
            do {
                let patch = try await engine.prepareFirmware(plan, update: firmwareProgress)
                try Task.checkCancellation()
                firmware.message = "Signing the update on this Mac…"
                guard let command = try await authorize(plan, patch: patch, replaceUpdateID: pausedID) else {
                    firmware.phase = .reviewed
                    return
                }
                try Task.checkCancellation()
                guard node.id == plan.node, panel == .firmware else { throw EngineFailure.invalid }
                firmware.message = "Checking the board before transfer…"
                // The node can restart even if the final response is lost. Invalidate old editing permissions.
                received = []
                unsupported = []
                phase = .idle
                // Allow long radio transfers while bounding silence from the helper to 90 minutes.
                _ = try await engine.request(command, seconds: 90 * 60, update: firmwareProgress)
                profile.nodes[profile.current].firmwareSignature = nil
                save()
                firmware.phase = .complete
            } catch {
                firmware.phase = .failed
                if Task.isCancelled && firmware.fraction == nil {
                    firmware.message = "Stopped before transfer. The node has not been changed."
                } else {
                    firmware.message = error.localizedDescription
                }
            }
        }
    }

    /// Stop a read, download or staged transfer. Once activation starts, wait for the trial outcome.
    func stopFirmware() {
        guard firmwareBusy, !managingKey, !firmware.stopping, (firmware.fraction ?? 0) < 0.90 else { return }
        firmware.stopping = true
        firmwareTask?.cancel()
        engine.cancel()
    }
}
