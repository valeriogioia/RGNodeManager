import Foundation

/// One bounded pair of neighbour tables per updater and destination, outside the settings profile.
actor NeighbourStore {
    private struct Archive: Codable {
        let updater: String
        let node: String
        let snapshot: NeighbourSnapshot
    }

    private let folder: URL?
    private let limit = 64 * 1024

    /// A preview without a profile never reads or writes real user data.
    init(profile: URL?) {
        folder = profile?.deletingLastPathComponent().appendingPathComponent("Neighbours", isDirectory: true)
    }

    /// Avoid following links or letting an invalid address select a file outside the cache.
    private func url(updater: String, node: String) throws -> URL? {
        guard validHash(updater), validHash(node), updater != node else { throw EngineFailure.invalid }
        guard let folder else { return nil }
        if FileManager.default.fileExists(atPath: folder.path) {
            let attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw EngineFailure.invalid }
        }
        let file = folder.appendingPathComponent("\(updater)-\(node).json")
        if FileManager.default.fileExists(atPath: file.path) {
            let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw EngineFailure.invalid }
        }
        return file
    }

    /// Reject mismatched or damaged archives before publishing any rows.
    func load(updater: String, node: String) throws -> NeighbourSnapshot? {
        guard let file = try url(updater: updater, node: node),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        guard let data = try reader.read(upToCount: limit + 1), data.count <= limit else {
            throw EngineFailure.invalid
        }
        let archive = try JSONDecoder().decode(Archive.self, from: data)
        guard archive.updater == updater, archive.node == node, archive.snapshot.valid else {
            throw EngineFailure.invalid
        }
        return archive.snapshot
    }

    /// A cancelled or failed refresh leaves the previous pair intact.
    func save(_ snapshot: NeighbourSnapshot, updater: String, node: String) throws {
        guard snapshot.valid else { throw EngineFailure.invalid }
        guard let folder else { return }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        guard let file = try url(updater: updater, node: node) else { return }
        let data = try JSONEncoder().encode(Archive(updater: updater, node: node, snapshot: snapshot))
        guard data.count <= limit else { throw EngineFailure.invalid }
        try Task.checkCancellation()
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Forget the cached pair when its saved destination is removed or corrected.
    func remove(updater: String, node: String) throws {
        guard let file = try url(updater: updater, node: node),
              FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}
