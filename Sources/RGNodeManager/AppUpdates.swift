import Foundation
import SwiftUI

/// Separate network and installation boundaries so tests never contact GitHub or replace the running app.
struct AppUpdateServices: Sendable {
    typealias Payload = (archive: Data, checksum: String, signature: Data)
    let configured: Bool
    let latest: @Sendable (String) async throws -> AppRelease?
    let download: @Sendable (AppRelease, @escaping @Sendable (Double) -> Void) async throws -> Payload
    let stage: @Sendable (AppRelease, Payload) throws -> Void
    let discard: @Sendable () throws -> Void

    static var live: AppUpdateServices {
        let installer = UpdateInstaller.live
        return AppUpdateServices(
            configured: installer.configured,
            latest: { try await AppRelease.latestRelease(installed: $0) },
            download: { try await $0.fetch(progress: $1) },
            stage: { release, payload in
                try installer.stage(archive: payload.archive, tag: release.tag,
                                    checksum: payload.checksum, signature: payload.signature)
            },
            discard: { try installer.discard() })
    }
}

/// One shared update coordinator for the main window, application menu and Settings.
@MainActor final class AppUpdates: ObservableObject {
    enum Phase: Equatable {
        case idle, current, unavailable
        case available(AppRelease), downloading(AppRelease), verifying(AppRelease), ready(AppRelease)
        case failed(AppRelease, String), launch(String)
    }

    static let automaticKey = "automaticAppUpdates"
    static let checkedKey = "lastAppUpdateCheck"
    static let checkInterval: TimeInterval = 86_400

    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: Self.automaticKey)
            if !automatic && !transferActive && !ready { bannerVisible = false }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress = 0.0
    @Published private(set) var checking = false
    @Published private(set) var bannerVisible = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var discardFailed = false
    @Published private(set) var restartFailed = false
    private(set) var restartRequested = false
    let installed: String
    private let defaults: UserDefaults
    private let services: AppUpdateServices
    private(set) var transfer: Task<Void, Never>?
    private var operation = UUID()

    var configured: Bool { services.configured }
    var ready: Bool {
        if case .ready = phase { return true }
        return false
    }
    var transferActive: Bool {
        switch phase {
        case .downloading, .verifying: return true
        default: return false
        }
    }
    var canCheck: Bool { !checking && !transferActive && !ready }

    /// Retain the daily check preference and schedule when upgrading from earlier builds.
    init(defaults: UserDefaults = .standard, services: AppUpdateServices = .live,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         launchNotice: String? = nil) {
        self.defaults = defaults
        self.services = services
        self.installed = installed
        automatic = defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        defaults.removeObject(forKey: "privateAppReleaseAccess")
        let previous = defaults.double(forKey: Self.checkedKey)
        if previous.isFinite && previous > 0 { lastCheck = Date(timeIntervalSince1970: previous) }
        if let launchNotice {
            phase = .launch(launchNotice)
            bannerVisible = true
        }
    }

    /// Account for sleep and clock changes, using the same timestamp across launches.
    func delay(at date: Date) -> TimeInterval {
        guard let lastCheck else { return 0 }
        let elapsed = date.timeIntervalSince(lastCheck)
        // Unix timestamp round trips can put the saved date a fraction of a second ahead.
        return elapsed < -1 ? 0 : max(0, Self.checkInterval - max(0, elapsed))
    }

    /// A daily check can offer a release but never initiates a download.
    func monitor() async {
        while automatic && !Task.isCancelled {
            if delay(at: .now) == 0 && canCheck {
                await check(manual: false)
            }
            do { try await Task.sleep(for: .seconds(max(30, delay(at: .now)))) }
            catch { return }
        }
    }

    /// Manual checks bypass the schedule. Automatic failures are visible in Settings only.
    func check(manual: Bool) async {
        guard canCheck, manual || (automatic && delay(at: .now) == 0), !Task.isCancelled else { return }
        checking = true
        defer { checking = false }
        let result: Phase
        do {
            if let release = try await services.latest(installed) {
                result = .available(release)
            } else {
                result = .current
            }
        } catch { result = .unavailable }
        guard !Task.isCancelled, manual || automatic else { return }
        let completed = Date()
        lastCheck = completed
        defaults.set(completed.timeIntervalSince1970, forKey: Self.checkedKey)
        // Keep the launch notice visible unless we have a newer version to offer.
        if !manual, case .launch = phase, bannerVisible, result == .current || result == .unavailable { return }
        phase = result
        if case .available = result { bannerVisible = true } else { bannerVisible = manual }
    }

    /// Keep a dismissed offer or staged download available through Settings.
    func dismiss() {
        guard !transferActive else { return }
        bannerVisible = false
    }

    /// Only the confirmation button may start a transfer, for the exact release that was presented.
    func confirm(_ release: AppRelease) {
        guard canCheck, configured, release.signed else { return }
        switch phase {
        case .available(let offered), .failed(let offered, _):
            guard offered == release else { return }
        default: return
        }
        let token = UUID()
        operation = token
        progress = 0
        bannerVisible = true
        phase = .downloading(release)
        transfer = Task { [self] in
            defer { if operation == token { transfer = nil } }
            do {
                try Task.checkCancellation()
                let payload = try await services.download(release) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.operation == token, self.phase == .downloading(release),
                              value.isFinite, value > self.progress else { return }
                        self.progress = min(1, value)
                    }
                }
                try Task.checkCancellation()
                guard operation == token else { return }
                progress = 1
                phase = .verifying(release)
                let stage = services.stage
                try await Task.detached(priority: .userInitiated) { try stage(release, payload) }.value
                phase = .ready(release)
            } catch {
                guard operation == token else { return }
                let detail = phase == .verifying(release)
                    ? "Couldn’t verify or save the update. The installed app is unchanged."
                    : "Couldn’t download the complete update. Check your connection and try again."
                phase = .failed(release, (error as? UpdateInstaller.Failure)?.localizedDescription ?? detail)
            }
        }
    }

    /// Stop the download while it is still in transit. Verification commits the staged update atomically.
    func cancelDownload() {
        guard case .downloading(let release) = phase else { return }
        operation = UUID()
        transfer?.cancel()
        transfer = nil
        phase = .available(release)
        progress = 0
    }

    /// Scope the request to this quit attempt. Cancelling a prompt must leave a later normal quit alone.
    func restartNow(terminate: () -> Void = { NSApp.terminate(nil) }) {
        guard ready, !restartRequested else { return }
        restartFailed = false
        restartRequested = true
        defer { restartRequested = false }
        terminate()
    }

    /// Start the replacement only after every quit guard has approved this specific restart.
    func prepareForQuit(reopen: () throws -> Void = { try UpdateInstaller.live.reopen() }) -> Bool {
        guard restartRequested else { return true }
        guard ready else { return false }
        do {
            try reopen()
            return true
        } catch {
            restartFailed = true
            bannerVisible = true
            return false
        }
    }

    /// Allow a previously confirmed update to be withdrawn before the next launch.
    func removePending() {
        guard case .ready(let release) = phase, !restartRequested else { return }
        restartFailed = false
        do {
            try services.discard()
            phase = .available(release)
            bannerVisible = false
            discardFailed = false
        } catch {
            discardFailed = true
            bannerVisible = true
        }
    }
}
