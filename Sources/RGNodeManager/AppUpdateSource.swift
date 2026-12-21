import CryptoKit
import Foundation

/// A stable app release. Unsigned releases may only be opened in the browser.
struct AppRelease: Sendable, Equatable {
    static let latest = URL(string: "https://github.com/valeriogioia/RGNodeManager/releases/latest")!
    static let archive = "RGNode-Manager-macOS-arm64.zip"
    static let download = latest.appending(path: "download").appending(component: archive)
    private static let archiveSizes = 1...(128 * 1024 * 1024)
    private static let checksumName = "SHA256SUMS.txt"
    private static let checksumSuffix = "  " + archive + "\n"
    private static let checksumSize = 64 + checksumSuffix.utf8.count
    private static let signatureSize = 89

    let tag: String
    let size: Int
    let archiveID: Int?
    let checksumID: Int?
    let signatureID: Int?
    var signed: Bool { signatureID != nil }

    private struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
        let id: Int?
        let url: String?
        let browserDownloadUrl: String?
    }

    /// Check only the app's latest stable release, independently of any connected node.
    static func latestRelease(installed: String, privateAccess: Bool) async throws -> AppRelease? {
        let data = try await AppUpdateRequest.catalog.read(privateAccess: privateAccess)
        try Task.checkCancellation()
        return try select(data, installed: installed)
    }

    /// Preserve the version-only check for releases published before update signing.
    static func newerVersion(_ data: Data, installed: String) throws -> String? {
        try select(data, installed: installed)?.tag
    }

    /// Match uploaded assets by exact name and pin each download to its unique GitHub asset ID.
    static func select(_ data: Data, installed: String) throws -> AppRelease? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard data.count <= AppUpdateRequest.catalog.limit,
              let release = try? decoder.decode(Release.self, from: data),
              !release.draft, !release.prerelease,
              let version = GitHubReleases.version(release.tagName),
              let local = GitHubReleases.version("v" + installed)
        else { throw URLError(.cannotParseResponse) }

        let assets = release.assets
        let ids = assets.compactMap(\.id)
        guard Set(assets.map(\.name)).count == assets.count, Set(ids).count == ids.count,
              let zip = assets.first(where: { $0.name == archive }),
              let sums = assets.first(where: { $0.name == checksumName }),
              archiveSizes.contains(zip.size), (1...4096).contains(sums.size)
        else { throw URLError(.cannotParseResponse) }
        let signature = assets.first { $0.name == archive + ".sig" }
        if let signature {
            guard signature.size == signatureSize, sums.size == checksumSize,
                  signature.id != nil, zip.id != nil, sums.id != nil
            else { throw URLError(.cannotParseResponse) }
        }
        for file in [zip, sums, signature].compactMap({ $0 }) {
            guard file.state == "uploaded" else { throw URLError(.cannotParseResponse) }
            if let id = file.id {
                let expected = AppUpdateRequest.asset(id: id, size: file.size).url.absoluteString
                guard id > 0, file.url == nil || file.url == expected else { throw URLError(.cannotParseResponse) }
            } else if file.url != nil {
                throw URLError(.cannotParseResponse)
            }
            if let link = file.browserDownloadUrl {
                let base = latest.deletingLastPathComponent().appending(path: "download")
                let expected = base.appending(component: release.tagName).appending(component: file.name)
                guard link == expected.absoluteString else { throw URLError(.cannotParseResponse) }
            }
        }
        guard local.lexicographicallyPrecedes(version) else { return nil }
        return AppRelease(tag: release.tagName, size: zip.size, archiveID: zip.id,
                          checksumID: sums.id, signatureID: signature?.id)
    }

    /// Validate both small files first, then transfer exactly the selected ZIP for signature verification.
    func fetch(privateAccess: Bool, progress: @escaping @Sendable (Double) -> Void) async throws
        -> (archive: Data, checksum: String, signature: Data) {
        try await fetch { request in
            try await request.read(privateAccess: privateAccess, progress: request.assetID == archiveID ? progress : nil)
        }
    }

    /// Bind the SHA-256 line and canonical Base64 signature to a complete download from the same release.
    func fetch(using read: (AppUpdateRequest) async throws -> Data) async throws
        -> (archive: Data, checksum: String, signature: Data) {
        guard let archiveID, let checksumID, let signatureID, Self.archiveSizes.contains(size),
              archiveID > 0, checksumID > 0, signatureID > 0, Set([archiveID, checksumID, signatureID]).count == 3
        else { throw URLError(.unsupportedURL) }
        try Task.checkCancellation()
        let sums = try await read(.asset(id: checksumID, size: Self.checksumSize))
        let digest = sums.prefix(64)
        guard sums.count == Self.checksumSize, sums.dropFirst(64).elementsEqual(Self.checksumSuffix.utf8),
              digest.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        let encoded = try await read(.asset(id: signatureID, size: Self.signatureSize))
        guard encoded.count == Self.signatureSize, encoded.last == 10,
              let signature = Data(base64Encoded: encoded.dropLast()), signature.count == 64,
              signature.base64EncodedData() == encoded.dropLast()
        else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        let archive = try await read(.asset(id: archiveID, size: size))
        try Task.checkCancellation()
        let checksum = String(decoding: digest, as: UTF8.self)
        guard archive.count == size,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == checksum
        else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        return (archive, checksum, signature)
    }
}
