import SwiftUI

struct LicenseDocument: Identifiable {
    let title: String
    let url: URL

    var id: String { url.lastPathComponent }

    /// Show the redistribution notice first, followed by the packaged component licenses.
    static func thirdParty(in resources: URL) -> [LicenseDocument] {
        let folder = resources.appendingPathComponent("Licenses", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let overview = LicenseDocument(title: "Overview", url: resources.appendingPathComponent("NOTICE"))
        return [overview] + files.filter { $0.pathExtension == "txt" }.map {
            LicenseDocument(title: $0.deletingPathExtension().lastPathComponent, url: $0)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

struct AboutManager: View {
    private static let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    private static let original = LicenseDocument(
        title: "MIT License", url: resources.appendingPathComponent("LICENSE"))
    private static let documents = LicenseDocument.thirdParty(in: resources)
    @State private var thirdParty = false
    @State private var selection = "NOTICE"

    private var document: LicenseDocument {
        guard thirdParty else { return Self.original }
        return Self.documents.first { $0.id == selection } ?? Self.documents[0]
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
            let build = info?["CFBundleVersion"] as? String else { return "Development build" }
        return "Version \(version) (\(build))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Heading("RGNode Manager")
                    Text(version).foregroundStyle(Color.pale)
                }
                Spacer()
                IconTap(symbol: "folder", hint: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([document.url])
                }
                .disabled(!FileManager.default.fileExists(atPath: document.url.path))
            }
            Picker("Licenses", selection: $thirdParty) {
                Text("Original code · MIT").tag(false)
                Text("Third-party licenses").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if thirdParty {
                Picker("Component", selection: $selection) {
                    ForEach(Self.documents) { item in
                        Text(item.title).tag(item.id)
                    }
                }
            }
            Line()
            ScrollView {
                if let text = try? String(contentsOf: document.url, encoding: .utf8) {
                    Text(verbatim: text).textSelection(.enabled)
                        .font(.system(size: 13)).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Note("This license is unavailable. Open the packaged app to read the included notices.",
                        "exclamationmark.triangle", .amber)
                }
            }.id(document.id)
        }
        .padding(24).frame(minWidth: 520, minHeight: 360)
        .foregroundStyle(.white).background(Color.base).tint(Color.coral)
    }
}
