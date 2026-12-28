import AppKit
import Foundation
import Testing
@testable import RGNodeManager

private let offer = AppRelease(tag: "v0.4.0", size: 100, archiveID: 1, checksumID: 2, signatureID: 3)

/// Exercise the UI coordinator with no persistent profile, real network or installation.
@MainActor private func withPreferences(_ body: (UserDefaults) async throws -> Void) async rethrows {
    let name = UUID().uuidString
    let preferences = UserDefaults(suiteName: name)!
    defer { preferences.removePersistentDomain(forName: name) }
    try await body(preferences)
}

/// Provide deterministic release and installation boundaries. Unexpected downloads fail the test.
private func services(
    configured: Bool = true,
    latest: @escaping @Sendable (String) async throws -> AppRelease? = { _ in offer },
    download: @escaping @Sendable (AppRelease, @escaping @Sendable (Double) -> Void) async throws
        -> AppUpdateServices.Payload = { _, _ in
            Issue.record("Unexpected download")
            throw CancellationError()
        },
    stage: @escaping @Sendable (AppRelease, AppUpdateServices.Payload) throws -> Void = { _, _ in
        Issue.record("Unexpected installation request")
    },
    discard: @escaping @Sendable () throws -> Void = {}
) -> AppUpdateServices {
    AppUpdateServices(configured: configured, latest: latest, download: download, stage: stage, discard: discard)
}

/// A check persists across launches, handles a clock reset and never starts a download.
@Test @MainActor func dailyUpdateSchedule() async throws {
    try await withPreferences { defaults in
        let first = AppUpdates(defaults: defaults, services: services())
        #expect(first.automatic)
        await first.check(manual: false)
        #expect(first.phase == .available(offer))
        #expect(first.bannerVisible && !first.transferActive)
        first.dismiss()
        #expect(!first.bannerVisible && first.phase == .available(offer))
        let date = try #require(first.lastCheck)
        let next = AppUpdates(defaults: defaults, services: services())
        #expect(abs(next.delay(at: date) - 86_400) < 0.01)
        #expect(next.delay(at: date.addingTimeInterval(86_401)) == 0)
        #expect(next.delay(at: date.addingTimeInterval(-5)) == 0)
        await next.check(manual: false)
        #expect(next.phase == .idle)
        next.automatic = false
        defaults.removeObject(forKey: AppUpdates.checkedKey)
        let off = AppUpdates(defaults: defaults, services: services(latest: { installed in
            #expect(installed == "0.3.0")
            return nil
        }), installed: "0.3.0")
        #expect(!off.automatic && off.lastCheck == nil)
        await off.check(manual: false)
        #expect(off.phase == .idle)
        await off.check(manual: true)
        #expect(off.phase == .current && off.bannerVisible)
    }
}

/// Remove the old opt-in without changing the saved schedule or forcing a check on upgrade.
@Test(arguments: [true, false]) @MainActor func migratePublicUpdates(automatic: Bool) async {
    await withPreferences { defaults in
        let lastCheck = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 3_600)
        defaults.set(true, forKey: "privateAppReleaseAccess")
        defaults.set(automatic, forKey: AppUpdates.automaticKey)
        defaults.set(lastCheck.timeIntervalSince1970, forKey: AppUpdates.checkedKey)
        let updates = AppUpdates(defaults: defaults, services: services())
        #expect(defaults.object(forKey: "privateAppReleaseAccess") == nil)
        #expect(defaults.object(forKey: AppUpdates.automaticKey) as? Bool == automatic)
        #expect(updates.automatic == automatic && updates.lastCheck == lastCheck)
        #expect(updates.delay(at: lastCheck.addingTimeInterval(3_600)) == 82_800)
        await updates.check(manual: false)
        #expect(updates.phase == .idle && updates.lastCheck == lastCheck)
        await updates.check(manual: true)
        #expect(updates.phase == .available(offer))
    }
}

/// A launch notice must not block a scheduled check. Background failures stay out of the way.
@Test @MainActor func updateNoticeAndOfflineChecks() async {
    await withPreferences { defaults in
        let offline = services(latest: { _ in throw URLError(.notConnectedToInternet) })
        let first = AppUpdates(defaults: defaults, services: offline, launchNotice: "Installed")
        await first.check(manual: false)
        #expect(first.lastCheck != nil && first.phase == .launch("Installed"))
        defaults.set(Date.now.timeIntervalSince1970 - 86_401, forKey: AppUpdates.checkedKey)
        let next = AppUpdates(defaults: defaults, services: offline)
        await next.check(manual: false)
        #expect(next.phase == .unavailable && !next.bannerVisible)
        await next.check(manual: true)
        #expect(next.phase == .unavailable && next.bannerVisible)
    }
}

/// Browser-only releases and mismatched confirmations must never enter the download pipeline.
@Test @MainActor func rejectUnconfirmedUpdate() async {
    await withPreferences { defaults in
        let old = AppRelease(tag: offer.tag, size: 100, archiveID: 1, checksumID: 2, signatureID: nil)
        for (release, configured) in [(old, true), (offer, false), (offer, true)] {
            let client = services(configured: configured, latest: { _ in release })
            let updates = AppUpdates(defaults: defaults, services: client)
            updates.confirm(release)
            #expect(!updates.transferActive)
            await updates.check(manual: true)
            let other = AppRelease(tag: offer.tag, size: 100, archiveID: 4, checksumID: 5, signatureID: 6)
            updates.confirm(configured && release.signed ? other : release)
            #expect(updates.phase == .available(release) && updates.transfer == nil)
        }
    }
}

/// Once staged, suppress checks until the user withdraws consent or relaunches the app.
@Test @MainActor func stageAndCancelAppUpdate() async {
    await withPreferences { defaults in
        for failDiscard in [false, true] {
            let client = services(download: { release, progress in
                #expect(release == offer)
                progress(0.6)
                return (Data([10]), "digest", Data([12]))
            }, stage: { release, data in
                #expect(release == offer && data.archive == Data([10]) && data.checksum == "digest")
                #expect(data.signature == Data([12]))
            }, discard: {
                if failDiscard { throw UpdateInstaller.Failure.locked }
            })
            let updates = AppUpdates(defaults: defaults, services: client)
            await updates.check(manual: true)
            updates.confirm(offer)
            #expect(updates.transferActive)
            await updates.transfer?.value
            #expect(updates.phase == .ready(offer) && !updates.canCheck && updates.progress == 1)
            updates.automatic = false
            await updates.check(manual: true)
            #expect(updates.ready)
            updates.removePending()
            #expect(updates.discardFailed == failDiscard)
            #expect(updates.ready == failDiscard)
            #expect(updates.canCheck != failDiscard)
        }
    }
}

/// Late progress or completion from a cancelled download cannot stage the release.
@Test @MainActor func cancelAppDownload() async {
    await withPreferences { defaults in
        let updates = AppUpdates(defaults: defaults, services: services(download: { _, progress in
            progress(0.5)
            progress(0.3)
            progress(.infinity)
            try? await Task.sleep(for: .seconds(5))
            progress(1)
            return (Data(), "", Data())
        }))
        await updates.check(manual: true)
        updates.confirm(offer)
        let task = updates.transfer
        for _ in 0..<100 where updates.progress == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(updates.progress == 0.5)
        updates.cancelDownload()
        await task?.value
        #expect(updates.phase == .available(offer) && updates.canCheck && updates.progress == 0)
    }
}

/// Display the installer's safe reason, keeping the installed copy unchanged.
@Test @MainActor func failedAppVerification() async {
    await withPreferences { defaults in
        let updates = AppUpdates(defaults: defaults, services: services(
            download: { _, _ in (Data(), "", Data()) },
            stage: { _, _ in throw UpdateInstaller.Failure.location }))
        await updates.check(manual: true)
        updates.confirm(offer)
        await updates.transfer?.value
        #expect(updates.phase == .failed(offer, UpdateInstaller.Failure.location.localizedDescription))
        #expect(updates.bannerVisible && updates.canCheck)
    }
}

/// A restart must be explicit, verified and limited to one quit attempt.
@Test @MainActor func restartReadyAppUpdate() async {
    await withPreferences { defaults in
        let client = services(download: { _, _ in (Data(), "", Data()) }, stage: { _, _ in })
        let updates = AppUpdates(defaults: defaults, services: client)
        await updates.check(manual: true)
        updates.restartNow { Issue.record("An offer is not an installation") }
        updates.confirm(offer)
        updates.restartNow { Issue.record("The download is not ready") }
        await updates.transfer?.value
        #expect(updates.ready)

        // Cancelling a quit prompt must not schedule a restart on a subsequent normal quit.
        updates.restartNow {
            #expect(updates.restartRequested)
            updates.restartNow { Issue.record("Reentrant restart") }
            updates.removePending()
            #expect(updates.ready)
        }
        #expect(!updates.restartRequested)
        #expect(updates.prepareForQuit { Issue.record("Unexpected restart on normal quit") })

        var starts = 0
        updates.dismiss()
        updates.restartNow {
            let allowed = updates.prepareForQuit { throw CocoaError(.executableLoad) }
            #expect(!allowed && updates.restartFailed && updates.bannerVisible && updates.ready)
        }
        updates.restartNow {
            let allowed = updates.prepareForQuit { starts += 1 }
            #expect(allowed && !updates.restartFailed)
        }
        #expect(starts == 1)
        updates.removePending()
        updates.restartNow { Issue.record("Update was removed") }
    }
}

/// A protected task keeps both the running session and the staged update intact.
@Test @MainActor func restartDuringNodeTask() async throws {
    try await withPreferences { defaults in
        let updates = AppUpdates(defaults: defaults, services: services(
            download: { _, _ in (Data(), "", Data()) }, stage: { _, _ in }))
        await updates.check(manual: true)
        updates.confirm(offer)
        await updates.transfer?.value
        let identity = try UpdaterIdentity()
        let model = Manager(file: nil, loadIdentity: { identity })
        let delegate = ManagerDelegate()
        delegate.model = model
        delegate.updates = updates
        for panel in [Panel.sending, .firmware, .editNode] {
            model.panel = panel
            model.firmware.phase = .installing
            #expect(model.restartBlocker != nil)
            updates.restartNow {
                #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
            }
            #expect(updates.ready && !updates.restartRequested && model.panel == panel)
        }
        model.panel = nil
        model.connecting = true
        #expect(model.restartBlocker != nil)
        model.connecting = false
        model.managingKey = true
        #expect(model.restartBlocker != nil)
        model.managingKey = false
        model.page = .add
        model.nodeDraft.friendlyName = "Relay"
        #expect(model.restartBlocker != nil)
        model.nodeDraft = NodeDraft()
        #expect(model.restartBlocker == nil)
    }
}
