import Foundation

/// One signed reply or failed poll. Metric numbers and integer units match RGNode's wire format.
struct TelemetrySample: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let values: [String: Int64]
    let duration: Double?
    let failure: String?
    let interval: Int?
    let batteryPercent: Double?
    // Local observation at send time. Older samples have only the board's signed reply metrics.
    let requestRoute: ReticulumRoute?

    /// Keep a failed attempt separate from a valid reply with some optional sensors missing.
    init(
        id: UUID = UUID(), date: Date = Date(), values: [String: Int64], duration: Double? = nil,
        failure: String? = nil, interval: Int? = nil, batteryPercent: Double? = nil, requestRoute: ReticulumRoute? = nil
    ) {
        self.id = id
        self.date = date
        self.values = values
        self.duration = duration
        self.failure = failure
        self.interval = interval
        self.batteryPercent = batteryPercent
        self.requestRoute = requestRoute
    }

    /// Reject malformed bridge or archive data before interpreting any metric.
    var valid: Bool {
        guard date.timeIntervalSince1970.isFinite, abs(date.timeIntervalSince1970) < 253_402_300_800,
              interval.map(TelemetrySchedule.intervals.contains) ?? true else { return false }
        if let failure {
            return values.isEmpty && duration == nil && batteryPercent == nil && requestRoute == nil
                && ["Timed out", "No reply", "Failed"].contains(failure)
        }
        guard !values.isEmpty, values.count <= 71,
              let duration, (0...600).contains(duration),
              batteryPercent.map({ (0...100).contains($0) }) ?? true else { return false }
        return values.allSatisfy { name, value in
            guard let index = Int(name), (1...71).contains(index), String(index) == name else { return false }
            switch index {
            case 1...49: return (Int64(Int32.min)...Int64(UInt32.max)).contains(value)
            case 50: return UInt8(exactly: value) != nil
            case 52: return (1...4).contains(value)
            case 53: return UInt16(exactly: value) != nil
            case 56: return (0...512).contains(value)
            case 57: return (1...512).contains(value)
            case 58: return (0...16).contains(value)
            default: return UInt32(exactly: value) != nil
            }
        }
    }
}

/// Keep only the selected destination's readings in the UI.
struct TelemetryLog {
    var address = ""
    var samples = [TelemetrySample]()
    var issue = ""
    var loading = false
}

/// Serialize history updates off the UI thread, keeping all samples out of the settings profile.
actor TelemetryStore {
    static let capacity = 2_880
    private let folder: URL?
    private let maxBytes = 6 * 1024 * 1024

    /// Use a separate directory alongside the supplied profile. No profile means no disk access.
    init(profile: URL?) {
        folder = profile?.deletingLastPathComponent().appendingPathComponent("Telemetry", isDirectory: true)
    }

    /// Resolve file names only from complete hexadecimal identities and destinations.
    private func url(updater: String, node: String) throws -> URL? {
        guard validHash(updater), validHash(node), updater != node else { throw EngineFailure.invalid }
        if let folder, FileManager.default.fileExists(atPath: folder.path),
           try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw EngineFailure.invalid
        }
        return folder?.appendingPathComponent("\(updater)-\(node).json")
    }

    /// Bound both file size and sample count. Leave a damaged history untouched.
    func load(updater: String, node: String) throws -> [TelemetrySample] {
        guard let file = try url(updater: updater, node: node),
              FileManager.default.fileExists(atPath: file.path) else { return [] }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (2...maxBytes).contains(size) else { throw EngineFailure.invalid }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard let bytes = try input.read(upToCount: maxBytes + 1), bytes.count == size else {
            throw EngineFailure.invalid
        }
        let records = try JSONDecoder().decode([TelemetrySample].self, from: bytes)
        guard records.count <= Self.capacity, records.allSatisfy(\.valid),
              Set(records.map(\.id)).count == records.count else { throw EngineFailure.invalid }
        return records
    }

    /// Replace the previous bounded snapshot atomically after validating the new sample.
    func append(_ sample: TelemetrySample, updater: String, node: String) throws -> [TelemetrySample] {
        guard sample.valid else { throw EngineFailure.invalid }
        var records = try load(updater: updater, node: node)
        if records.count == Self.capacity { records.removeFirst() }
        records.append(sample)
        if let folder, let file = try url(updater: updater, node: node) {
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw EngineFailure.invalid
            }
            let bytes = try JSONEncoder().encode(records)
            guard bytes.count <= maxBytes else { throw EngineFailure.invalid }
            try bytes.write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return records
    }

    /// Remove only the local history belonging to the forgotten node and updater.
    func remove(updater: String, node: String) throws {
        guard let file = try url(updater: updater, node: node),
              FileManager.default.fileExists(atPath: file.path) else { return }
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw EngineFailure.invalid }
        try FileManager.default.removeItem(at: file)
    }
}
