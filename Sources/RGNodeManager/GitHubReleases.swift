import Foundation

/// Shared, anonymous requests for the app catalog and official RGNode firmware.
enum GitHubReleases {
    /// Accept only canonical decimal release tags and compare each part numerically.
    static func version(_ tag: String) -> [UInt32]? {
        guard tag.first == "v", tag.utf8.count <= 27 else { return nil }
        let parts = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.count <= 8 }) else { return nil }
        let numbers = parts.compactMap { UInt32($0) }
        guard numbers.count == 3, tag == "v" + numbers.map({ String($0) }).joined(separator: ".")
        else { return nil }
        return numbers
    }

    /// Allow GitHub's signed download redirects only for the public RGNode repository.
    static func allowsRedirect(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "release-assets.githubusercontent.com"
            && url.user == nil && url.password == nil && url.port == nil
            && url.path.hasPrefix("/github-production-release-asset/1474376568/")
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        /// Reject redirects from the metadata API or to unrelated storage before sending another request.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard response.url?.host == "github.com", let target = request.url, allowsRedirect(target) else { return nil }
            return request
        }
    }

    /// Bound both response time and decompressed bytes, even without a Content-Length header.
    static func fetch(_ url: URL, limit: Int, asset: Bool = false) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("RGNode-Manager", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let final = http.url, final == url || (asset && allowsRedirect(final)),
                  http.expectedContentLength <= Int64(limit) else { throw FirmwareCatalogError.unavailable }
            var data = Data()
            data.reserveCapacity(limit)
            for try await byte in bytes {
                guard data.count < limit else { throw FirmwareCatalogError.integrity }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } catch {
            try Task.checkCancellation()
            throw error as? FirmwareCatalogError ?? .unavailable
        }
    }
}
