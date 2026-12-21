import CryptoKit
import Foundation
import Testing

@testable import RGNodeManager

private let zip = Data("Synthetic update".utf8)
private let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
private let sums = digest + "  " + AppRelease.archive + "\n"
private let signature = Data(repeating: 3, count: 64)
private let encoded = signature.base64EncodedString() + "\n"

/// Construct real-shaped metadata with no traffic to GitHub.
private func updateFiles() -> [[String: Any]] {
    let names = [AppRelease.archive, "SHA256SUMS.txt", AppRelease.archive + ".sig"]
    return names.indices.map { index in
        let name = names[index]
        return [
            "name": name, "id": index + 1, "state": "uploaded", "size": [zip.count, sums.utf8.count, 89][index],
            "url": "https://api.github.com/repos/valeriogioia/RGNodeManager/releases/assets/\(index + 1)",
            "browser_download_url": "https://github.com/valeriogioia/RGNodeManager/releases/download/v1.0.10/\(name)",
        ]
    }
}

/// Select one synthetic stable update exactly as a network check would.
private func selectUpdate(_ files: [[String: Any]]) throws -> AppRelease {
    let data = try JSONSerialization.data(withJSONObject: [
        "tag_name": "v1.0.10", "draft": false, "prerelease": false, "assets": files,
    ] as [String: Any])
    return try #require(try AppRelease.select(data, installed: "1.0.9"))
}

/// Pin known names to one upload each. A corrupted signature must not silently become an unsigned release.
@Test func selectSignedAppRelease() async throws {
    let files = updateFiles()
    let selected = try selectUpdate(files)
    #expect(selected == AppRelease(tag: "v1.0.10", size: zip.count, archiveID: 1, checksumID: 2, signatureID: 3))
    #expect(selected.signed)
    let legacy = try selectUpdate(Array(files.prefix(2)))
    #expect(!legacy.signed)
    await #expect(throws: URLError.self) {
        try await legacy.fetch { _ in
            Issue.record("An unsigned release tried to download an asset.")
            return Data()
        }
    }
    for file in files {
        #expect(throws: URLError.self) { try selectUpdate(files + [file]) }
    }
    let changes: [(Int, String, Any?)] = [
        (0, "id", 0), (1, "id", nil), (2, "id", 1), (2, "state", "new"),
        (0, "size", 0), (0, "size", 134_217_729), (1, "size", 1), (2, "size", 88),
        (0, "url", "https://api.github.com/repos/example/fork/releases/assets/1"),
        (1, "browser_download_url", "https://example.invalid/SHA256SUMS.txt"),
    ]
    for (index, key, value) in changes {
        var changed = files
        changed[index][key] = value
        #expect(throws: URLError.self) { try selectUpdate(changed) }
    }
}

/// Verify exact bytes, file order, canonical sidecars and SHA-256 without a network or signing key.
@Test func validateAppUpdateDownloads() async throws {
    let selected = try selectUpdate(updateFiles())
    var requests: [AppUpdateRequest] = []

    /// Fulfill requests by ID, just like the two transport implementations.
    func fetch(_ archive: Data = zip, checksum: String = sums, proof: String = encoded) async throws
        -> (archive: Data, checksum: String, signature: Data) {
        try await selected.fetch { request in
            requests.append(request)
            switch request.assetID {
            case 1: return archive
            case 2: return Data(checksum.utf8)
            case 3: return Data(proof.utf8)
            default: throw URLError(.badURL)
            }
        }
    }

    let result = try await fetch()
    #expect(result.archive == zip && result.checksum == digest && result.signature == signature)
    #expect(requests == [.asset(id: 2, size: sums.utf8.count), .asset(id: 3, size: 89), .asset(id: 1, size: zip.count)])
    for invalid in [sums.uppercased(), String(sums.dropLast()), sums + "\n",
                    sums.replacingOccurrences(of: "  ", with: " *"), String(repeating: "0", count: 64) + sums.dropFirst(64)] {
        await #expect(throws: URLError.self) { try await fetch(checksum: String(invalid)) }
    }
    for invalid in [String(encoded.dropLast()), encoded + "\n", String(repeating: "!", count: 88) + "\n",
                    Data(count: 65).base64EncodedString() + "\n", String(encoded.dropLast(4)) + "x==\n"] {
        await #expect(throws: URLError.self) { try await fetch(proof: invalid) }
    }
    await #expect(throws: URLError.self) { try await fetch(zip.dropLast()) }
    await #expect(throws: URLError.self) { try await fetch(Data(count: zip.count)) }
}

/// Accept GitHub's signed storage path only for a direct redirect from the expected API asset.
@Test func appReleaseRedirects() throws {
    let asset = AppUpdateRequest.asset(id: 123, size: 300)
    let host = "release-assets.githubusercontent.com"
    let path = "/github-production-release-asset/1501810025/uuid-123"
    let accepted = try #require(URL(string: "https://\(host)\(path)?download=1"))
    #expect(asset.allowsRedirect(from: asset.url, to: accepted))
    #expect(!asset.allowsRedirect(from: accepted, to: accepted))
    #expect(!AppUpdateRequest.catalog.allowsRedirect(from: AppUpdateRequest.catalog.url, to: accepted))
    for url in ["http://\(host)\(path)", "https://\(host).example.invalid\(path)", "https://user@\(host)\(path)",
                "https://\(host):443\(path)", "https://\(host)/github-production-release-asset/123/uuid-123",
                "https://\(host)\(path)/../other", "https://\(host)\(path)%2fother", "https://\(host)\(path)#fragment"] {
        let rejected = try #require(URL(string: url))
        #expect(!asset.allowsRedirect(from: asset.url, to: rejected))
    }
}

/// Deliver mock HTTP responses through the real session delegate, including a chunked body and a stalled request.
private final class AppUpdateStub: URLProtocol, @unchecked Sendable {
    /// Intercept all requests before the network.
    override class func canInit(with request: URLRequest) -> Bool { true }

    /// Keep synthetic requests unchanged.
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// Drive distinct error paths by asset ID, without global mutable test state.
    override func startLoading() {
        guard let url = request.url else { return }
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/octet-stream")
        let id = url.lastPathComponent
        if id == "4" { return }
        let headers = id == "2" ? ["Content-Length": "50"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: id == "3" ? 404 : 200,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ad".utf8))
        client?.urlProtocol(self, didLoad: Data("ef".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// No outstanding system resource backs a synthetic request.
    override func stopLoading() {}
}

/// Require both declared and actual body lengths to stay bounded. Cancel stalled transfers promptly.
@Test func appUpdateHTTPTransport() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AppUpdateStub.self]
    let progress = AsyncStream<Double>.makeStream()
    let asset = AppUpdateRequest.asset(id: 1, size: 4)
    let body = try await asset.readAnonymously(progress: { progress.continuation.yield($0) }, configuration: configuration)
    progress.continuation.finish()
    var values: [Double] = []
    for await value in progress.stream { values.append(value) }
    #expect(body == Data("adef".utf8))
    #expect(values.last == 1 && values == values.sorted())
    for (id, size) in [(1, 3), (1, 5), (2, 4), (3, 4)] {
        let invalid = AppUpdateRequest.asset(id: id, size: size)
        await #expect(throws: URLError.self) { try await invalid.readAnonymously(progress: nil, configuration: configuration) }
    }
    let stalled = AppUpdateRequest.asset(id: 4, size: 4)
    let task = Task { try await stalled.readAnonymously(progress: nil, configuration: configuration) }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

/// Exercise process output, deadlines and cancellation with system test commands, never a real gh login.
@Test func appUpdateChildLifetime() async throws {
    /// Run only a fixed system utility with no inherited environment.
    func utility(_ path: String, _ arguments: [String] = []) -> Process {
        let child = Process()
        child.executableURL = URL(filePath: path)
        child.arguments = arguments
        child.environment = [:]
        return child
    }

    let payload = AppUpdateRequest.asset(id: 1, size: 131_072)
    let progress = AsyncStream<Double>.makeStream()
    let bytes = try await payload.collect(utility("/usr/bin/head", ["-c", "131072", "/dev/zero"]),
                                          timeout: .seconds(2), progress: { progress.continuation.yield($0) })
    progress.continuation.finish()
    var values: [Double] = []
    for await value in progress.stream { values.append(value) }
    #expect(bytes.count == 131_072)
    #expect(values.count >= 2 && values.last == 1 && values == values.sorted())

    let request = AppUpdateRequest.asset(id: 1, size: 3)
    let output = try await request.collect(utility("/bin/echo", ["ok"]), timeout: .seconds(2), progress: nil)
    #expect(output == Data("ok\n".utf8))
    for child in [utility("/usr/bin/false"), utility("/usr/bin/yes"), utility("/bin/sleep", ["10"])] {
        await #expect(throws: URLError.self) { try await request.collect(child, timeout: .milliseconds(100), progress: nil) }
        #expect(!child.isRunning)
    }
    let child = utility("/bin/sleep", ["10"])
    let task = Task { try await request.collect(child, timeout: .seconds(2), progress: nil) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !child.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(child.isRunning)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!child.isRunning)
}
