import Foundation

/// A radio observation. Relayed signal measurements describe the last leg only.
struct NeighbourEntry: Codable, Hashable, Identifiable, Sendable {
    let identity: String
    let medium: String
    let relay: String?
    let device: String?
    let hops: Int
    let rssi: [Double?]
    let snr: [Double?]
    let samples: Int
    let first: Double
    let last: Double

    // A program, a device and its relays are different identities. The firmware
    // tracks the same program separately on every medium and via every relay.
    var id: String { "\(identity):\(medium):\(relay ?? "")" }

    /// Check bounds before exposing a decoded page or cached observation to the views.
    func valid(relayed: Bool, time: Double, merged: Bool) -> Bool {
        guard [identity, relay, device].compactMap({ $0 }).allSatisfy({
            validHash($0) && $0 == $0.lowercased() && $0.contains(where: { $0 != "0" })
        }), relayed == (relay != nil), !relayed || device == nil,
        relayed ? (2...255).contains(hops) : hops == 1,
        medium == "LoRa" || medium == "Bluetooth", (1...65_535).contains(samples),
        first >= 0, first <= last, last <= time,
        // A saturated age on an earlier page can now exceed the wire maximum.
        time - first <= Double(0xFF_FFFF) + (merged ? 86_400 : 0),
        rssi.count == 4, snr.count == 4 else { return false }
        let levels = rssi.compactMap { $0 }
        let ratios = snr.compactMap { $0 }
        return levels.allSatisfy { (-254...0).contains($0) && $0.rounded() == $0 }
            && ratios.allSatisfy { (-31.75...31.75).contains($0) && ($0 * 4).rounded() == $0 * 4 }
            && (medium != "Bluetooth" || ratios.isEmpty)
    }
}

/// A signed reply translated by the engine, or the merged pages of one table.
struct NeighbourPage: Codable, Equatable, Sendable {
    let table: String
    let total: Int
    let capacity: Int
    let offset: Int
    let evicted: Int
    let time: Double
    let since: Double
    let entries: [NeighbourEntry]

    var complete: Bool { offset == 0 && entries.count == total }

    /// Enforce the firmware's table limits and the smaller per-reply packet limit.
    func valid(for name: String, offset expected: Int, merged: Bool) -> Bool {
        let direct = name == "direct"
        guard (direct || name == "relayed"), table == name, offset == expected, offset < capacity,
              capacity == (direct ? 16 : 32), (0...capacity).contains(total),
              (0...total).contains(offset), (0...0xFF_FFFF).contains(evicted),
              since >= 0, (0..<253_402_300_800).contains(time), (0...Double(UInt32.max)).contains(time - since),
              entries.count <= total - offset, entries.isEmpty == (total == offset),
              merged || entries.count <= (direct ? 8 : 7),
              Set(entries.map(\.id)).count == entries.count else { return false }
        return entries.allSatisfy { $0.valid(relayed: !direct, time: time, merged: merged) }
    }
}

/// One refresh only. A missing table and a table with zero entries have different meanings.
struct NeighbourSnapshot: Codable, Equatable, Sendable {
    var direct: NeighbourPage?
    var relayed: NeighbourPage?

    var complete: Bool { direct?.complete == true && relayed?.complete == true }
    var updated: Date { Date(timeIntervalSince1970: max(direct?.time ?? 0, relayed?.time ?? 0)) }
    var collectedSince: Date { Date(timeIntervalSince1970: direct?.since ?? relayed?.since ?? 0) }
    var count: Int { (direct?.entries.count ?? 0) + (relayed?.entries.count ?? 0) }

    /// Resolve applications, relays and physical devices independently, in observation order.
    var identities: [String] {
        var seen = Set<String>()
        return ((direct?.entries ?? []) + (relayed?.entries ?? []))
            .flatMap { [$0.identity, $0.relay, $0.device].compactMap { $0 } }
            .filter { seen.insert($0).inserted }
    }

    /// Only a refresh that has received both replies can replace the cached pair.
    var valid: Bool {
        guard let direct, let relayed else { return false }
        return direct.valid(for: "direct", offset: 0, merged: true)
            && relayed.valid(for: "relayed", offset: 0, merged: true)
            && abs(direct.since - relayed.since) <= NeighbourCollection.maximumSkew
    }
}

enum NeighbourError: LocalizedError {
    case malformed, reset, turnover

    var errorDescription: String? {
        switch self {
        case .malformed: "The node returned a malformed neighbours page. Refresh to try again."
        case .reset: "The collection period changed while reading. Refresh to get both tables from the same period."
        case .turnover: "The table replaced an entry during this read. Refresh for a consistent view."
        }
    }
}

/// Paginate by the number of wire entries, independently of deduplication.
struct NeighbourCollection {
    // Reply timestamps use the requester's clock. Account for transit and integer ages.
    static let maximumSkew: Double = 5
    private var epoch: ClosedRange<Double>?
    private(set) var snapshot = NeighbourSnapshot()
    private(set) var pending = [(table: "direct", offset: 0), (table: "relayed", offset: 0)]
    private let full: Bool

    /// A quick refresh stops after the first page of each table.
    init(full: Bool) { self.full = full }

    /// Check the offset and collection epoch before admitting any page to this snapshot.
    mutating func receive(_ page: NeighbourPage, duration: Double?) throws {
        guard let next = pending.first, page.valid(for: next.table, offset: next.offset, merged: false),
              (0...120).contains(duration ?? 0) else { throw NeighbourError.malformed }
        let start = max(epoch?.lowerBound ?? -.infinity, page.since - 1)
        let allowance = min(duration ?? 0, Self.maximumSkew - 2)
        let end = min(epoch?.upperBound ?? .infinity, page.since + allowance + 1)
        guard start <= end else { throw NeighbourError.reset }

        let direct = next.table == "direct"
        let old = direct ? snapshot.direct : snapshot.relayed
        if let old {
            guard old.total <= page.total, old.evicted <= page.evicted, old.time <= page.time else {
                throw NeighbourError.reset
            }
            guard old.evicted == page.evicted else { throw NeighbourError.turnover }
        }
        // Tables are sorted again on each request. The newer reply supersedes a
        // repeated observation even if that leaves fewer rows than advertised.
        var byID = [String: NeighbourEntry]()
        for entry in (old?.entries ?? []) + page.entries { byID[entry.id] = entry }
        let rows = byID.values.sorted { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
        let merged = NeighbourPage(
            table: page.table, total: page.total, capacity: page.capacity, offset: 0,
            evicted: page.evicted, time: page.time, since: page.since, entries: rows)
        guard merged.valid(for: next.table, offset: 0, merged: true) else { throw NeighbourError.malformed }

        epoch = start...end
        if direct { snapshot.direct = merged } else { snapshot.relayed = merged }
        pending.removeFirst()
        let offset = page.offset + page.entries.count
        if full && offset < page.total { pending.append((page.table, offset)) }
    }
}

/// Names are presentation hints. The public hash remains the identifier for every operation.
enum NeighbourNames {
    /// A saved alias or a board name is preferred to self-reported announce metadata.
    static func local(_ devices: [Device]) -> [String: String] {
        var labels = [String: String]()
        for device in devices {
            guard let identity = device.nodeIdentity, validHash(identity) else { continue }
            if let alias = device.friendlyName, !alias.isEmpty {
                labels[identity] = alias
            } else if let name = device.settings["name"], !name.isEmpty, labels[identity] == nil {
                labels[identity] = name
            }
        }
        return labels
    }

    /// Only accept a short, single-line label for a requested identity.
    static func checked(_ results: [String: String], requested: [String]) -> [String: String] {
        let allowed = Set(requested)
        return results.filter { hash, name in
            allowed.contains(hash) && (1...96).contains(name.utf8.count)
                && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }
    }
}
