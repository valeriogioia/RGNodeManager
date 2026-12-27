import CryptoKit
import Foundation
import Testing

@testable import RGNodeManager

private let baseImage = Data(repeating: 1, count: 128)
private let targetImage = Data(repeating: 2, count: 128)

/// Supply complete synthetic SHA-256 values without a network or hardware dependency.
private func firmwareDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Simulate the GitHub metadata for one app image.
private func firmwareRow(_ tag: String, data: Data, name: String = "rgnode_heltec_v4.bin",
                         draft: Bool = false, preview: Bool = false,
                         digest: String? = nil, download: String? = nil, size: Int? = nil) -> [String: Any] {
    let source = "https://github.com/lucamartinetti/RGNode/releases/download/\(tag)/\(name)"
    let file: [String: Any] = [
        "name": name, "state": "uploaded", "size": size ?? data.count,
        "digest": digest ?? "sha256:" + firmwareDigest(data), "browser_download_url": download ?? source,
    ]
    return ["tag_name": tag, "prerelease": preview, "draft": draft, "assets": [file]]
}

/// Identify an installed image from the same size and eight-byte digest prefix the node reports.
private func resolveFirmware(_ rows: [[String: Any]], board: String = "heltec_v4",
                             current: Data = baseImage, prefix: String? = nil) throws
    -> (current: FirmwareAsset, latest: FirmwareAsset) {
    let json = try JSONSerialization.data(withJSONObject: rows)
    return try FirmwareCatalog.resolve(json, board: board, imageSize: current.count,
                                       imageHash: prefix ?? String(firmwareDigest(current).prefix(16)))
}

/// Ignore drafts, previews and malformed tags. Sort numerically regardless of API ordering.
@Test func stableFirmwareCatalog() throws {
    let rows = [
        firmwareRow("v2.0.10", data: targetImage),
        firmwareRow("v2.0.7", data: baseImage),
        firmwareRow("v2.0.9", data: Data(repeating: 3, count: 128)),
        firmwareRow("v2.0.11", data: baseImage, draft: true),
        firmwareRow("v3.0.0", data: targetImage, preview: true),
        firmwareRow("v2.0.11-beta", data: targetImage),
        firmwareRow("v2.0.012", data: baseImage),
        firmwareRow("v2.0.13/other", data: baseImage),
    ]
    let result = try resolveFirmware(rows)
    #expect(result.current.tag == "v2.0.7")
    #expect(result.latest.tag == "v2.0.10")
    #expect(result.latest.board == "heltec_v4")
    #expect(result.latest.notes.absoluteString == "https://github.com/lucamartinetti/RGNode/releases/tag/v2.0.10")
    #expect(result.latest.digest == firmwareDigest(targetImage))
    try result.latest.verify(targetImage)
    #expect(throws: FirmwareCatalogError.self) { try result.latest.verify(baseImage) }
    #expect(throws: FirmwareCatalogError.self) { try result.latest.verify(Data()) }
    let installed = try resolveFirmware(rows, current: targetImage)
    #expect(installed.current == installed.latest)
}

/// Never substitute merged images or an older release when the intended board's newest image is absent.
@Test func firmwareBoardSelection() throws {
    let r8 = firmwareRow("v2.0.7", data: baseImage, name: "rgnode_heltec_v4_r8.bin")
    let result = try resolveFirmware([r8], board: "heltec_v4_r8")
    #expect(result.current.board == "heltec_v4_r8")
    let old = firmwareRow("v2.0.7", data: baseImage)
    let newer = firmwareRow("v2.0.9", data: targetImage)
    for file in ["rgnode_heltec_v4_r8.bin", "rgnode_heltec_v4_merged.bin", "rgnode_firmware.zip"] {
        let missing = firmwareRow("v2.0.10", data: targetImage, name: file)
        #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old, newer, missing]) }
    }
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old], board: "heltec_v3") }
}

/// Require a unique matching size and full eight-byte prefix before offering any target.
@Test func rejectUnknownFirmware() throws {
    let old = firmwareRow("v2.0.7", data: baseImage)
    let prefix = String(firmwareDigest(baseImage).prefix(16))
    let collision = firmwareRow("v2.0.8", data: targetImage, digest: "sha256:" + prefix + String(repeating: "a", count: 48))
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old, collision]) }
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old], current: targetImage) }
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old], current: Data(count: 129), prefix: prefix) }
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old], prefix: String(prefix.prefix(8))) }
    #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old, old]) }
}

/// Reject bad metadata, external URLs and oversized images before downloading.
@Test func rejectInvalidFirmwareAssets() throws {
    let old = firmwareRow("v2.0.7", data: baseImage)
    let invalid = [
        firmwareRow("v2.0.8", data: targetImage, digest: "sha256:abc"),
        firmwareRow("v2.0.8", data: targetImage, digest: "sha256:" + String(repeating: "g", count: 64)),
        firmwareRow("v2.0.8", data: targetImage, download: "https://example.invalid/rgnode_heltec_v4.bin"),
        firmwareRow("v2.0.8", data: targetImage, size: 0),
        firmwareRow("v2.0.8", data: targetImage, size: 100_000_000),
    ]
    for row in invalid {
        #expect(throws: FirmwareCatalogError.self) { try resolveFirmware([old, row]) }
    }
    #expect(throws: FirmwareCatalogError.self) {
        try FirmwareCatalog.resolve(Data("{}".utf8), board: "heltec_v4", imageSize: 128, imageHash: "0011223344556677")
    }
}

/// Follow only secure redirects to release storage for the official repository.
@Test func trustedFirmwareRedirects() throws {
    let path = "/github-production-release-asset/1474376568/asset"
    let host = "release-assets.githubusercontent.com"
    let accepted = try #require(URL(string: "https://\(host)\(path)?download=1"))
    #expect(GitHubReleases.allowsRedirect(accepted))
    for url in ["http://\(host)\(path)", "https://\(host).example.invalid\(path)", "https://\(host):444\(path)",
                "https://\(host)/github-production-release-asset/123/asset", "https://user@\(host)\(path)"] {
        let rejected = try #require(URL(string: url))
        #expect(!GitHubReleases.allowsRedirect(rejected))
    }
}

/// Check canonical field order, binary lengths and the signing domain against Python MessagePack fixtures.
@Test func firmwareManifestBytes() throws {
    let rows = [firmwareRow("v2.0.7", data: baseImage), firmwareRow("v2.0.10", data: targetImage)]
    let (base, latest) = try resolveFirmware(rows)
    let info = FirmwareInfo(board: base.board, imageSize: base.size, imageHash: String(base.digest.prefix(16)),
                            sequence: 255, state: 0, route: FirmwareRoute(hops: 1, connection: .tcp))
    let plan = FirmwarePlan(node: "example", info: info, current: base, latest: latest)
    for (size, count, hash) in [
        (250, 16, "ea2e161f1596274abf8f83b48c5971218412cb29bcb1eafc0cc9cfb0ea53da77"),
        (80000, 320, "8808f03499f5f150886d5e5fed013f49c45dcb5599af345e428356443759e5d4"),
    ] {
        let patch = FirmwarePatch(payloadSize: size, patchSize: size + 10, blocks: Data(repeating: 90, count: count))
        let bytes = try plan.signingBytes(patch)
        #expect(bytes.dropLast(32) == Data("RGNode firmware manifest 1\0".utf8))
        #expect(bytes.suffix(32).map { String(format: "%02x", $0) }.joined() == hash)
    }
    let short = FirmwarePatch(payloadSize: 4097, patchSize: 8192, blocks: Data(count: 16))
    #expect(throws: EngineFailure.self) { try plan.signingBytes(short) }
    let current = FirmwarePlan(node: "example", info: info, current: base, latest: base)
    #expect(!current.canInstall)
}

/// A firmware trial, settings transaction, missing route or exhausted sequence prevents another install.
@Test func firmwarePrerequisites() throws {
    let rows = [firmwareRow("v2.0.7", data: baseImage), firmwareRow("v2.0.10", data: targetImage)]
    let (base, latest) = try resolveFirmware(rows)
    for state in [6, 7, 9, 10, 11] {
        let info = FirmwareInfo(board: base.board, imageSize: base.size, imageHash: String(base.digest.prefix(16)),
                                sequence: 1, state: state, route: FirmwareRoute(hops: 2, connection: .tcp))
        #expect(throws: EngineFailure.self) { try info.checkState() }
        #expect(!FirmwarePlan(node: "example", info: info, current: base, latest: latest).canInstall)
    }
    let direct = FirmwareRoute(hops: 1, connection: .tcp)
    let missing = FirmwareRoute(hops: 0, connection: .unknown)
    for (route, sequence) in [(direct, UInt32.max), (missing, UInt32(1))] {
        let info = FirmwareInfo(board: base.board, imageSize: base.size, imageHash: String(base.digest.prefix(16)),
                                sequence: sequence, state: 0, route: route)
        let plan = FirmwarePlan(node: "example", info: info, current: base, latest: latest)
        #expect(!plan.canInstall)
        #expect(FirmwareState(phase: .reviewed, plan: plan).canRetryCheck == (route == missing))
    }
}

/// A known path allows installation. The route and pacing do not change signed firmware bytes.
@Test func firmwareRoutes() throws {
    let (base, latest) = try resolveFirmware([firmwareRow("v2.0.7", data: baseImage), firmwareRow("v2.0.10", data: targetImage)])
    let patch = FirmwarePatch(payloadSize: 200, patchSize: 256, blocks: Data(count: 16))
    var signed = Set<Data>()
    for (route, label, choice, warning) in [
        (FirmwareRoute(hops: 0, connection: .tcp), "TCP · 0 hops", true, true),
        (FirmwareRoute(hops: 1, connection: .tcp), "Direct TCP · 1 hop", false, false),
        (FirmwareRoute(hops: 2, connection: .tcp), "First hop TCP · 2 hops", true, true),
        (FirmwareRoute(hops: 0, connection: .local), "Local instance · 0 hops", true, true),
        (FirmwareRoute(hops: 1, connection: .lora), "LoRa USB · 1 hop", false, true),
        (FirmwareRoute(hops: 4, connection: .lora), "LoRa USB · 4 hops", false, true),
        (FirmwareRoute(hops: 3, connection: .reticulum), "Reticulum · 3 hops", true, true),
    ] {
        let info = FirmwareInfo(board: base.board, imageSize: base.size, imageHash: String(base.digest.prefix(16)),
                                sequence: 1, state: 0, route: route)
        let plan = FirmwarePlan(node: "example", info: info, current: base, latest: latest)
        #expect(plan.canInstall)
        #expect(route.label == label)
        #expect(route.canChoosePacing == choice)
        #expect((route.warning != nil) == warning)
        if route.hops > 1 { #expect(route.warning?.contains("Indirect") == true) }
        signed.insert(try plan.signingBytes(patch))
    }
    #expect(signed.count == 1)
}

/// Route-only progress may arrive between block reports or while waiting for the node to restart.
@Test func firmwareRouteChanges() throws {
    let (base, latest) = try resolveFirmware([firmwareRow("v2.0.7", data: baseImage), firmwareRow("v2.0.10", data: targetImage)])
    let reviewed = FirmwareRoute(hops: 2, connection: .tcp)
    let info = FirmwareInfo(board: base.board, imageSize: base.size, imageHash: String(base.digest.prefix(16)),
                            sequence: 1, state: 0, route: reviewed)
    let plan = FirmwarePlan(node: "example", info: info, current: base, latest: latest)
    var state = FirmwareState(phase: .installing, plan: plan)
    #expect(state.radioPacing)
    state.radioPacing = false
    state.applyProgress(EngineReply(id: "test", event: "progress", message: "Sending", fraction: 0.3, route: reviewed))
    #expect(!state.radioPacing)
    let event = #"{"id":"test","event":"progress","route":{"hops":3,"connection":"tcp"}}"#
    state.applyProgress(try JSONDecoder().decode(EngineReply.self, from: Data(event.utf8)))
    #expect(state.plan?.info.route == FirmwareRoute(hops: 3, connection: .tcp))
    #expect(state.radioPacing)
    #expect(state.message == "Sending" && state.fraction == 0.3)
    #expect(plan.info.route == reviewed)
    state.applyProgress(EngineReply(id: "test", event: "progress", fraction: 1.5))
    #expect(state.plan?.info.route.hops == 3 && state.fraction == 0.3)
}

/// Reject negative, oversized or unrecognized route metadata from the engine.
@Test func firmwareRouteIPC() throws {
    let route = FirmwareRoute(hops: 2, connection: .tcp)
    let install = EngineCommand(op: "firmwareInstall", reviewedRoute: route, radioPacing: false)
    let data = try JSONEncoder().encode(install)
    let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let metadata = try #require(request["reviewedRoute"] as? [String: Any])
    #expect(metadata["connection"] as? String == "tcp")
    #expect(metadata["hops"] as? Int == 2)
    #expect(request["radioPacing"] as? Bool == false)
    for json in [
        #"{"connection":"tcp","hops":-1}"#, #"{"connection":"local","hops":256}"#,
        #"{"connection":"other","hops":1}"#, #"{"connection":"tcp"}"#,
    ] {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(FirmwareRoute.self, from: Data(json.utf8)) }
    }
}

/// Show a human interval for radio relays with a safe fallback when an estimate is unavailable.
@Test func firmwareRadioDelay() {
    var info = FirmwareInfo(board: "heltec_v4", imageSize: 1024, imageHash: "abcd", sequence: 1, state: 0,
                            route: FirmwareRoute(hops: 2, connection: .tcp))
    #expect(info.radioDelay.contains("Pauses"))
    info.radioInterval = 14
    #expect(info.radioDelay.contains("14 s"))
    info.radioInterval = 120
    #expect(info.radioDelay.contains("2 min"))
}
