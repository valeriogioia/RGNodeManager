import CryptoKit
import Foundation

/// Fail closed when the node or an official release cannot be identified uniquely.
enum FirmwareCatalogError: LocalizedError {
    case unsupported, unknown, ambiguous, invalid, unavailable, incomplete, integrity

    var errorDescription: String? {
        switch self {
        case .unsupported: return "Firmware updates support Heltec V4 and V4 R8 nodes."
        case .unknown: return "The installed image does not match a recent stable RGNode release. Check the node before updating."
        case .ambiguous: return "Multiple releases match the installed image. No update was selected."
        case .invalid: return "The RGNode release information could not be verified."
        case .unavailable: return "Could not retrieve RGNode releases from GitHub. Check your connection and try again later."
        case .incomplete: return "The newest stable release has no verified app image for this board."
        case .integrity: return "The firmware download failed its size or SHA-256 check. Try downloading it again."
        }
    }
}

/// A board-specific ESP application image from a validated official release.
struct FirmwareAsset: Sendable, Equatable {
    let tag: String
    let digest: String
    let size: Int
    let board: String
    fileprivate let source: URL

    var notes: URL {
        FirmwareCatalog.releases.appending(path: "tag").appending(component: tag)
    }

    /// Check the full digest of both base and target images before using either.
    func verify(_ data: Data) throws {
        guard data.count == size,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw FirmwareCatalogError.integrity }
    }

    /// Fetch only the asset whose URL and checksum were selected together.
    func download() async throws -> Data {
        let data = try await GitHubReleases.fetch(source, limit: size, asset: true)
        try verify(data)
        return data
    }
}

/// Match the signed node info to recent stable releases without sending it to GitHub.
struct FirmwareCatalog {
    private static let endpoint = URL(string: "https://api.github.com/repos/lucamartinetti/RGNode/releases?per_page=25")!
    fileprivate static let releases = URL(string: "https://github.com/lucamartinetti/RGNode/releases")!
    private static let catalogLimit = 1_048_576
    private static let imageSizes = 80...4_194_304

    private struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
        let digest: String?
        let size: Int
        let browserDownloadUrl: String
    }

    /// Read a fixed public endpoint independently of the node address and identity.
    static func check(board: String, imageSize: Int, imageHash: String) async throws
        -> (current: FirmwareAsset, latest: FirmwareAsset) {
        let data = try await GitHubReleases.fetch(endpoint, limit: catalogLimit)
        return try resolve(data, board: board, imageSize: imageSize, imageHash: imageHash)
    }

    /// Require exactly the expected number of lowercase ASCII hexadecimal digits.
    private static func isHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Resolve the newest stable tag before filtering assets, so a missing upload cannot select an older version.
    static func resolve(_ data: Data, board: String, imageSize: Int, imageHash: String) throws
        -> (current: FirmwareAsset, latest: FirmwareAsset) {
        guard ["heltec_v4", "heltec_v4_r8"].contains(board) else { throw FirmwareCatalogError.unsupported }
        let prefix = imageHash.lowercased()
        guard imageSizes.contains(imageSize), isHex(prefix, count: 16) else { throw FirmwareCatalogError.unknown }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard data.count <= catalogLimit, let list = try? decoder.decode([Release].self, from: data),
              list.count <= 25 else { throw FirmwareCatalogError.invalid }
        var stable: [String: [UInt32]] = [:]
        var images: [String: FirmwareAsset] = [:]
        let filename = "rgnode_\(board).bin"
        for release in list where !release.draft && !release.prerelease {
            let tag = release.tagName
            guard let number = GitHubReleases.version(tag) else { continue }
            guard stable[tag] == nil else { throw FirmwareCatalogError.invalid }
            stable[tag] = number
            let files = release.assets.filter { $0.name == filename }
            guard let file = files.first else { continue }
            let url = releases.appending(path: "download").appending(component: tag).appending(component: filename)
            guard files.count == 1, file.state == "uploaded", imageSizes.contains(file.size),
                  file.browserDownloadUrl == url.absoluteString, let hash = file.digest,
                  hash.hasPrefix("sha256:"), isHex(String(hash.dropFirst(7)), count: 64)
            else { throw FirmwareCatalogError.invalid }
            images[tag] = FirmwareAsset(tag: tag, digest: String(hash.dropFirst(7)), size: file.size, board: board, source: url)
        }
        guard let newest = stable.max(by: { $0.value.lexicographicallyPrecedes($1.value) }),
              let latest = images[newest.key] else { throw FirmwareCatalogError.incomplete }
        let matches = images.values.filter { $0.size == imageSize && $0.digest.hasPrefix(prefix) }
        guard let current = matches.first else { throw FirmwareCatalogError.unknown }
        guard matches.count == 1 else { throw FirmwareCatalogError.ambiguous }
        return (current, latest)
    }
}
