import Darwin
import Foundation
import Network

/// One private pipe connects the app to a single Reticulum process. Keys never enter command-line arguments.
struct EngineCommand: Encodable, Sendable {
    var id = UUID().uuidString
    let op: String
    var identity: Data?
    var storage: String?
    var link: LinkConfig?
    var node: String?
    var board: String?
    var tag: String?
    var sourceDigest: String?
    var targetDigest: String?
    var sequence: UInt32?
    var publicKey: Data?
    var signature: Data?
    var reviewedRoute: FirmwareRoute?
    var radioPacing: Bool?
    var replaceUpdateID: String?
    var table: String?
    var offset: Int?
    var keys: [String]?
    var values: [String: String]?
}

struct EngineReply: Decodable, Sendable {
    let id: String
    let event: String
    var message: String?
    var address: String?
    var values: [String: String]?
    var unsupported: [String]?
    var step: Int?
    var fraction: Double?
    var firmware: FirmwareInfo?
    var route: ReticulumRoute?
    var patch: FirmwarePatch?
    var telemetry: [String: Int64]?
    var duration: Double?
    var batteryPercent: Double?
    var nodeIdentity: String?
    var neighbours: NeighbourPage?
}

enum EngineFailure: LocalizedError {
    case unavailable, interrupted, invalid, timedOut, busy
    case rejected(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The bundled Reticulum engine is missing. Open the complete RGNode Manager app."
        case .interrupted: return "The Reticulum engine stopped. Check your connection and retry."
        case .invalid: return "The engine returned an invalid response."
        case .timedOut:
            return "The engine did not respond in time. Until confirmed, changes are subject to automatic rollback."
        case .busy: return "Wait for the current request to finish."
        case .rejected(let text): return String(text.prefix(420))
        }
    }
}

@MainActor final class EngineClient {
    typealias Update = @MainActor (EngineReply) -> Void
    private struct Pending {
        let id: String
        let inactivityLimit: Int?
        let update: Update
        let continuation: CheckedContinuation<EngineReply, Error>
    }

    private var process: Process?
    private var input: FileHandle?
    private var pending: Pending?
    private var nameQuery: (id: String, reply: Update)?
    private var listener: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var session = UUID()
    private var configuration: LinkConfig?
    private var activeAddress: String?
    private let executable: URL
    private let storage: URL

    /// Locate the self-contained helper in the signed application bundle.
    init(storage: URL, executable: URL? = nil) {
        self.storage = storage
        self.executable = executable ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Radio/Radio")
    }

    /// Shutdown the current session and fail any outstanding request exactly once.
    func shutdown(_ error: EngineFailure = .interrupted) {
        session = UUID()
        let old = process
        process = nil
        configuration = nil
        activeAddress = nil
        nameQuery = nil
        try? input?.close()
        input = nil
        listener?.cancel()
        listener = nil
        if let old, old.isRunning {
            Task {
                try? await Task.sleep(for: .seconds(2))
                if old.isRunning { old.terminate() }
            }
        }
        finish(.failure(error))
    }

    /// Start a dedicated reader to keep partial messages and blocking pipe reads off the main actor.
    private func launch() throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw EngineFailure.unavailable }
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        child.executableURL = executable
        child.currentDirectoryURL = storage
        let system = ProcessInfo.processInfo.environment
        child.environment = system.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "PATH"].contains($0.key)
        }
        // Turn writes to a closed pipe into errors, even during an early helper exit.
        guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw EngineFailure.interrupted
        }
        try child.run()
        process = child
        input = stdin.fileHandleForWriting
        let reader = stdout.fileHandleForReading
        let epoch = session
        listener = Task.detached(priority: .userInitiated) { [weak self] in
            var tail = Data()
            defer { try? reader.close() }
            do {
                while !Task.isCancelled {
                    let bytes = reader.availableData
                    if bytes.isEmpty { break }
                    tail.append(bytes)
                    while let delimiter = tail.firstIndex(of: 10) {
                        let length = tail.distance(from: tail.startIndex, to: delimiter)
                        guard length <= 65_536 else { throw EngineFailure.invalid }
                        let line = Data(tail.prefix(length))
                        tail.removeFirst(length + 1)
                        if line.isEmpty { continue }
                        let result = try JSONDecoder().decode(EngineReply.self, from: line)
                        await self?.receive(result, epoch: epoch)
                    }
                    guard tail.count <= 65_536 else { throw EngineFailure.invalid }
                }
                await self?.end(epoch: epoch, error: .interrupted)
            } catch {
                await self?.end(epoch: epoch, error: .invalid)
            }
        }
    }

    /// Ignore EOF from superseded sessions.
    private func end(epoch: UUID, error: EngineFailure) {
        if epoch == session { shutdown(error) }
    }

    /// Deliver only replies for this operation. Late replies cannot affect another node.
    private func receive(_ reply: EngineReply, epoch: UUID) {
        guard epoch == session else { return }
        if let query = nameQuery, query.id == reply.id {
            nameQuery = nil
            if reply.event == "done" { query.reply(reply) }
            return
        }
        guard let pending, reply.id == pending.id else { return }
        switch reply.event {
        case "progress":
            if let seconds = pending.inactivityLimit { armTimeout(for: pending.id, seconds: seconds) }
            pending.update(reply)
        case "done": finish(.success(reply))
        case "error": finish(.failure(EngineFailure.rejected(reply.message ?? "Request failed.")))
        default: shutdown(.invalid)
        }
    }

    /// Complete a request without retaining its continuation.
    private func finish(_ result: Result<EngineReply, Error>) {
        timeout?.cancel()
        timeout = nil
        let current = pending
        pending = nil
        current?.continuation.resume(with: result)
    }

    /// Send a bounded message to the helper's private stdin.
    private func write(_ command: EngineCommand) throws {
        guard let input, process?.isRunning == true else { throw EngineFailure.interrupted }
        let data = try JSONEncoder().encode(command)
        guard data.count < 65536 else { throw EngineFailure.invalid }
        try input.write(contentsOf: data + Data([10]))
    }

    /// A best-effort lookup never starts a connection or reserves the foreground request slot.
    func requestNames(_ hashes: [String], updater: String, link: LinkConfig, reply: @escaping Update) {
        guard activeAddress == updater, configuration == link, pending == nil, nameQuery == nil,
              (1...96).contains(hashes.count) else { return }
        let query = EngineCommand(op: "neighbourNames", keys: hashes)
        do {
            try write(query)
            nameQuery = (query.id, reply)
        } catch {
            // Foreground operations handle a lost session. Names are optional.
        }
    }

    /// Cancel through the protocol so a trial can be rolled back by the node.
    func cancel() {
        guard let pending else { return }
        do { try write(EngineCommand(id: pending.id, op: "cancel")) } catch { shutdown() }
    }

    /// Keep a hung helper bounded even on radio transfers that take hours to finish.
    private func armTimeout(for id: String, seconds: Int) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, self?.pending?.id == id { self?.shutdown(.timedOut) }
        }
    }

    /// Only a firmware transfer may renew its timeout by reporting progress.
    func request(_ command: EngineCommand, seconds: Int = 300, update: @escaping Update = { _ in }) async throws
        -> EngineReply
    {
        guard pending == nil else { throw EngineFailure.busy }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let inactivityLimit = command.op == "firmwareInstall" ? seconds : nil
            pending = Pending(id: command.id, inactivityLimit: inactivityLimit, update: update, continuation: continuation)
            armTimeout(for: command.id, seconds: seconds)
            do { try write(command) } catch { shutdown() }
        }
    }

    /// Hand off only the verified public images. The helper resolves the directory by request ID.
    func prepareFirmware(_ plan: FirmwarePlan, update: @escaping Update) async throws -> FirmwarePatch {
        guard plan.canInstall else { throw EngineFailure.invalid }
        let command = EngineCommand(
            op: "firmwarePrepare", node: plan.node, board: plan.info.board, tag: plan.latest.tag,
            sourceDigest: plan.current.digest, targetDigest: plan.latest.digest, sequence: plan.info.sequence + 1)
        let base = try await plan.current.download()
        let target = try await plan.latest.download()
        try Task.checkCancellation()
        let folder = storage.appendingPathComponent("firmware-" + command.id.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        try base.write(to: folder.appendingPathComponent("base.bin"), options: .withoutOverwriting)
        try target.write(to: folder.appendingPathComponent("new.bin"), options: .withoutOverwriting)
        let result = try await request(command, seconds: 600, update: update)
        guard let patch = result.patch else { throw EngineFailure.invalid }
        return patch
    }

    /// Reuse an existing connection only for the same identity and interfaces.
    func connect(identity: UpdaterIdentity, link: LinkConfig, update: @escaping Update) async throws {
        if configuration == link && activeAddress == identity.address && process?.isRunning == true { return }
        shutdown()
        try FileManager.default.createDirectory(
            at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try launch()
        let epoch = session
        do {
            let start = EngineCommand(op: "start", identity: identity.material, storage: storage.path, link: link)
            let response = try await request(start, seconds: 60, update: update)
            guard response.address == identity.address else { throw EngineFailure.invalid }
            configuration = link
            activeAddress = identity.address
        } catch {
            if epoch == session { shutdown() }
            throw error
        }
    }
}

/// A reachability test opens one TCP connection and sends no application data.
@MainActor final class TCPProbe {
    private let connection: NWConnection
    private var completion: CheckedContinuation<TestResult, Never>?
    private var deadline: Task<Void, Never>?

    /// Construct a probe for a validated port.
    init?(server: Gateway) {
        guard server.valid, let raw = UInt16(server.port), let port = NWEndpoint.Port(rawValue: raw) else { return nil }
        connection = NWConnection(host: NWEndpoint.Host(server.host), port: port, using: .tcp)
    }

    /// Report handshake time or a short user-facing error.
    func run() async -> TestResult {
        let start = DispatchTime.now()
        return await withCheckedContinuation { next in
            completion = next
            connection.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.end(
                            .ready(
                                max(
                                    1, Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
                                )))
                    case .failed(_): self?.end(.failed("Failed"))
                    default: break
                    }
                }
            }
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { self?.end(.timeout) }
            }
            connection.start(queue: .global(qos: .utility))
        }
    }

    /// Resolve once even if cancellation and a state update race.
    private func end(_ result: TestResult) {
        deadline?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        let done = completion
        completion = nil
        done?.resume(returning: result)
    }
}
