import Foundation
import Testing

@testable import RGNodeManager

/// Check the exact documents offered in About against the extracted app and combined file.
@Test func packagedLicenses() throws {
    guard let engine = ProcessInfo.processInfo.environment["RGNODE_TEST_ENGINE"] else { return }
    let resources = URL(fileURLWithPath: engine).deletingLastPathComponent().deletingLastPathComponent()
    let documents = LicenseDocument.thirdParty(in: resources)
    #expect(documents.first?.id == "NOTICE")
    let titles = Set(documents.map(\.title))
    #expect(titles.isSuperset(of: [
        "Reticulum", "Reticulum components", "LXMF", "pySerial", "Python", "Python native libraries",
        "Python acknowledgements", "cryptography", "Rust components", "OpenSSL", "cffi", "pycparser", "PyInstaller",
    ]))
    let combined = try String(contentsOf: resources.appendingPathComponent("THIRD_PARTY_NOTICES.txt"), encoding: .utf8)
    for document in documents.dropFirst() {
        let text = try String(contentsOf: document.url, encoding: .utf8)
        #expect(combined.contains(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
    for attribution in ["Michael Foord", "Sergeev", "Brian Warner", "Thomas Dixon", "Or Gur Arie", "BoppreH",
                        "Viktor Villainov", "Expat maintainers", "Unicode, Inc."] {
        #expect(combined.contains(attribution))
    }
}
