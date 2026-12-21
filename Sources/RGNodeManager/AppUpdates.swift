import SwiftUI

/// A download always opens GitHub in the browser. The app never runs an incoming binary.
enum AppRelease {
    static let latest = URL(string: "https://github.com/valeriogioia/RGNodeManager/releases/latest")!
    static let archive = "RGNode-Manager-macOS-arm64.zip"
    static let download = latest.appending(path: "download").appending(component: archive)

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
    }

    /// Show an upgrade only for a newer published release with both required downloads.
    static func newerVersion(_ data: Data, installed: String) throws -> String? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        guard !release.draft, !release.prerelease,
              let version = GitHubReleases.version(release.tagName),
              let local = GitHubReleases.version("v" + installed),
              [archive, "SHA256SUMS.txt"].allSatisfy({ filename in
                  release.assets.contains { $0.name == filename && $0.state == "uploaded" && $0.size > 0 }
              }) else { throw URLError(.cannotParseResponse) }
        return local.lexicographicallyPrecedes(version) ? release.tagName : nil
    }
}

/// Keep application updates independent of the selected node, connection and firmware key.
@MainActor final class AppUpdates: ObservableObject {
    enum Result {
        case available(String), current, unavailable
    }

    @Published var result: Result?
    @Published var checking = false

    /// Limit automatic lookups across launches. A failed background request stays silent.
    func monitor() async {
        let defaults = UserDefaults.standard
        let key = "lastAppUpdateCheck"
        while !Task.isCancelled {
            let elapsed = Date().timeIntervalSince1970 - defaults.double(forKey: key)
            if elapsed < 0 || elapsed >= 86_400 {
                await check(manual: false)
            }
            do { try await Task.sleep(for: .seconds(3600)) } catch { return }
        }
    }

    /// Make a single anonymous GitHub request without profile data or access tokens.
    func check(manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let endpoint = URL(string: "https://api.github.com/repos/valeriogioia/RGNodeManager/releases/latest")!
        do {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let data = try await GitHubReleases.fetch(endpoint, limit: 262_144)
            try Task.checkCancellation()
            if let tag = try AppRelease.newerVersion(data, installed: version) {
                result = .available(tag)
            } else {
                result = manual ? .current : nil
            }
        } catch {
            if Task.isCancelled { return }
            if manual { result = .unavailable }
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastAppUpdateCheck")
    }
}

/// Offer a manual download without interrupting an active radio transfer or opening another sheet.
struct AppUpdateBanner: View {
    let result: AppUpdates.Result
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            switch result {
            case .available(let tag):
                Label("RGNode Manager \(tag) is available.", systemImage: "arrow.down.circle")
                Spacer()
                Link("Release notes", destination: AppRelease.latest)
                Link("Download for Apple Silicon", destination: AppRelease.download)
            case .current:
                Label("RGNode Manager is up to date.", systemImage: "checkmark.circle")
                Spacer()
                Link("Release notes", destination: AppRelease.latest)
            case .unavailable:
                Label("Couldn’t check for app updates. Open GitHub and sign in if needed.", systemImage: "info.circle")
                Spacer()
                Link("View releases", destination: AppRelease.latest)
            }
            IconTap(symbol: "xmark", hint: "Dismiss app update", color: .pale, perform: dismiss)
        }
        .font(.system(size: 14, weight: .medium)).foregroundStyle(.white).tint(Color.ice)
        .padding(.horizontal, 22).padding(.vertical, 4).background(Color.navy)
    }
}
