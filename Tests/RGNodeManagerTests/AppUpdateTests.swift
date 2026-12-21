import Foundation
import Testing
@testable import RGNodeManager

/// Keep the permanent download and GitHub release assets consistent across versions.
@Test func appReleaseSelection() throws {
    let files = ["RGNode-Manager-macOS-arm64.zip", "SHA256SUMS.txt"]
    #expect(AppRelease.download.absoluteString == "https://github.com/valeriogioia/RGNodeManager/releases/latest/download/" + files[0])

    /// Produce synthetic GitHub metadata without exposing a network dependency.
    func release(_ tag: String, preview: Bool = false, draft: Bool = false, count: Int = 2) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "prerelease": preview, "draft": draft,
            "assets": files.prefix(count).map { ["name": $0, "state": "uploaded", "size": 20] as [String: Any] },
        ] as [String: Any])
    }

    #expect(try AppRelease.newerVersion(release("v0.3.10"), installed: "0.3.9") == "v0.3.10")
    #expect(try AppRelease.newerVersion(release("v0.3.0"), installed: "0.3.0") == nil)
    #expect(try AppRelease.newerVersion(release("v0.3.1"), installed: "0.4.0") == nil)
    for data in try [release("v0.4.0", count: 1), release("v0.4.0", preview: true),
                     release("v0.4.0", draft: true), release("v0.4.0-rc"), release("v0.4.0/extra")] {
        #expect(throws: URLError.self) { try AppRelease.newerVersion(data, installed: "0.3.0") }
    }
}
