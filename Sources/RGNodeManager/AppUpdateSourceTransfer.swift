import Darwin
import Foundation

/// Apply the same decoded byte limit and progress reporting to both transports.
private struct AppUpdateBuffer {
    let request: AppUpdateRequest
    let progress: (@Sendable (Double) -> Void)?
    var data = Data()
    var reported = 0

    /// Reject overflow before appending, and update the UI at most once per half percent.
    mutating func append(_ chunk: Data) throws {
        guard chunk.count <= request.limit - data.count else { throw URLError(.dataLengthExceedsMaximum) }
        data.append(chunk)
        if data.count == request.limit || data.count - reported >= max(1, request.limit / 200) {
            reported = data.count
            progress?(Double(reported) / Double(request.limit))
        }
    }

    /// The catalog has an upper bound. Every release asset must match its declared size exactly.
    func complete() throws -> Data {
        guard !data.isEmpty, request.assetID == nil || data.count == request.limit
        else { throw URLError(.cannotDecodeContentData) }
        return data
    }
}

/// Both transports use the same fixed API paths. No URL from the release payload is requested.
enum AppUpdateRequest: Sendable, Equatable {
    case catalog
    case asset(id: Int, size: Int)

    var assetID: Int? {
        if case .asset(let id, _) = self { return id }
        return nil
    }

    var limit: Int {
        if case .asset(_, let size) = self { return size }
        return 262_144
    }

    var url: URL {
        let base = "https://api.github.com/repos/valeriogioia/RGNodeManager/releases/"
        return URL(string: base + (assetID.map { "assets/\($0)" } ?? "latest"))!
    }

    var accept: String { assetID == nil ? "application/vnd.github+json" : "application/octet-stream" }
    var timeout: Int { limit > 262_144 ? 300 : 30 }

    /// Use the installed GitHub CLI exclusively when the user opted into private repository access.
    func read(privateAccess: Bool, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
        try Task.checkCancellation()
        if privateAccess { return try await readWithCLI(progress: progress) }
        return try await readAnonymously(progress: progress)
    }

    /// Permit one redirect from an asset API request to this repository's GitHub release storage.
    func allowsRedirect(from source: URL?, to target: URL) -> Bool {
        guard assetID != nil, source == url,
              let parts = URLComponents(url: target, resolvingAgainstBaseURL: true),
              parts.scheme == "https", parts.percentEncodedHost == "release-assets.githubusercontent.com",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil
        else { return false }
        let prefix = "/github-production-release-asset/1501810025/"
        let key = parts.percentEncodedPath.dropFirst(prefix.count)
        return parts.percentEncodedPath.hasPrefix(prefix) && !key.isEmpty &&
            key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Use a fresh ephemeral session without cookies, credential storage, caches or authorization headers.
    func readAnonymously(progress: (@Sendable (Double) -> Void)?,
                         configuration: URLSessionConfiguration = .ephemeral) async throws -> Data {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = TimeInterval(timeout)
        let (stream, completion) = AsyncThrowingStream<Data, any Error>.makeStream()
        let delegate = AppUpdateTransfer(request: self, progress: progress, completion: completion)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("RGNode-Manager", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        session.dataTask(with: request).resume()
        for try await data in stream {
            try Task.checkCancellation()
            return data
        }
        throw CancellationError()
    }

    /// Let gh use its own saved login. Never ask it for a token or inherit shell credentials.
    private func readWithCLI(progress: (@Sendable (Double) -> Void)?) async throws -> Data {
        let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw URLError(.userAuthenticationRequired) }
        let child = Process()
        child.executableURL = URL(filePath: path)
        child.arguments = ["api", "--hostname", "github.com", "--method", "GET", "-H", "Accept: " + accept, url.path]
        child.currentDirectoryURL = URL(filePath: "/")
        child.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
        ]
        return try await collect(child, timeout: .seconds(timeout), progress: progress)
    }

    /// Drain nonblocking stdout on the cooperative executor. Bound the wait for termination on errors and cancellation.
    func collect(_ child: Process, timeout: Duration, progress: (@Sendable (Double) -> Void)?) async throws -> Data {
        try Task.checkCancellation()
        let pipe = Pipe()
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw URLError(.cannotOpenFile) }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do { try child.run() } catch { throw URLError(.cannotOpenFile) }
        var buffer = AppUpdateBuffer(request: self, progress: progress)
        do {
            var chunk = [UInt8](repeating: 0, count: 65_536)
            var ended = false
            while !ended || child.isRunning {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                if !ended {
                    let count = Darwin.read(fd, &chunk, chunk.count)
                    if count > 0 {
                        try buffer.append(Data(chunk.prefix(count)))
                        continue
                    }
                    if count == 0 { ended = true }
                    else if errno != EAGAIN && errno != EINTR { throw URLError(.cannotDecodeContentData) }
                }
                if !ended || child.isRunning { try await Task.sleep(for: .milliseconds(5)) }
            }
            try Task.checkCancellation()
        } catch {
            // A cancelled task cannot sleep. Allow Foundation to reap the child on a fresh task,
            // without entering waitUntilExit's unbounded run loop on a cooperative thread.
            let pid = child.processIdentifier
            if pid > 0 && child.isRunning {
                kill(pid, SIGKILL)
                await Task.detached {
                    let limit = ContinuousClock.now.advanced(by: .seconds(2))
                    while child.isRunning && ContinuousClock.now < limit {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                }.value
            }
            throw error
        }
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw URLError(.userAuthenticationRequired)
        }
        return try buffer.complete()
    }
}

/// All mutable state belongs to URLSession's serial delegate queue. Consumers only see a complete payload.
private final class AppUpdateTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var buffer: AppUpdateBuffer
    private let completion: AsyncThrowingStream<Data, any Error>.Continuation

    /// Isolate the byte buffer and completion stream to a single request.
    init(request: AppUpdateRequest, progress: (@Sendable (Double) -> Void)?,
         completion: AsyncThrowingStream<Data, any Error>.Continuation) {
        self.buffer = AppUpdateBuffer(request: request, progress: progress)
        self.completion = completion
    }

    /// Rebuild allowed redirects without inheriting headers or cookies.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard response.statusCode == 302, let target = request.url,
              buffer.request.allowsRedirect(from: response.url, to: target)
        else { return completionHandler(nil) }
        completionHandler(URLRequest(url: target))
    }

    /// Reject HTTP errors, unexpected destinations, and oversized declared bodies before buffering.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let request = buffer.request
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let target = http.url, target == request.url || request.allowsRedirect(from: request.url, to: target),
              http.expectedContentLength <= Int64(request.limit)
        else {
            completion.finish(throwing: URLError(.badServerResponse))
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    /// Enforce the limit on delivered bytes even for compressed or chunked transfers.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try buffer.append(data) } catch {
            completion.finish(throwing: error)
            dataTask.cancel()
        }
    }

    /// Return only full responses and keep signed URLs out of error messages.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard error == nil else {
            completion.finish(throwing: URLError(.cannotLoadFromNetwork))
            return
        }
        do {
            completion.yield(try buffer.complete())
            completion.finish()
        } catch {
            completion.finish(throwing: error)
        }
    }
}
