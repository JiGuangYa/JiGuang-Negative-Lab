import Foundation
import Observation

/// A verified copy of the next build, unpacked and waiting to be swapped in.
package struct StagedUpdate: Sendable, Equatable {
    package let manifest: UpdateManifest
    package let bundleURL: URL

    package init(manifest: UpdateManifest, bundleURL: URL) {
        self.manifest = manifest
        self.bundleURL = bundleURL
    }
}

package enum StudioUpdateError: LocalizedError {
    case invalidManifest
    case invalidSignature
    case invalidArchive
    case installFailed(String)

    package var errorDescription: String? {
        switch self {
        case .invalidManifest: L10n.string(.updateInvalidManifest)
        case .invalidSignature: L10n.string(.updateInvalidSignature)
        case .invalidArchive: L10n.string(.updateInvalidArchive)
        case .installFailed(let message): L10n.string(.updateInstallFailed, message)
        }
    }
}

package protocol UpdateSignatureVerifying: Sendable {
    func verify(signature: String, data: Data) -> Bool
}

/// The only way into a host's unpacker is through length and signature validation.
package struct VerifiedUpdateArchive: Sendable {
    package let url: URL
    package let manifest: UpdateManifest

    package init(url: URL, manifest: UpdateManifest, verifier: any UpdateSignatureVerifying) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard Int64(data.count) == manifest.length else { throw StudioUpdateError.invalidArchive }
        guard verifier.verify(signature: manifest.signature, data: data) else {
            throw StudioUpdateError.invalidSignature
        }
        self.url = url
        self.manifest = manifest
    }
}

package enum UpdateReadiness {
    case installable, superseded, damaged
}

/// Hosts supply the network transport, installer and dialogs. The shared
/// controller owns request policy, ordering, validation and staged state.
@MainActor
package protocol StudioUpdateHost: Sendable {
    var needsPassword: Bool { get }
    var canUpdate: Bool { get }
    func clearSwap()
    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int)
    /// One attempt. What has arrived stays with the host, and the next attempt
    /// carries on from there. `progress` takes the bytes on hand and may be
    /// called from any thread.
    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (_ received: Int64) -> Void) async throws -> (URL, Int)
    nonisolated func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate
    func readiness(of update: StagedUpdate) -> UpdateReadiness
    func install(_ update: StagedUpdate, elevated: Bool) throws
    func relaunch() throws
    func showFailure(_ error: Error)
    func showUpToDate(version: String)
    func showMoveToApplications()
    func showReadyWhileBusy(_ update: StagedUpdate)
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool
}

/// Checks the update server 5 s after launch and every 4 hours, downloads and
/// verifies a newer build in the background, and swaps it in when the app
/// quits or the user restarts from the banner.
///
/// There is one check at a time. Someone who asks while the automatic one is
/// downloading joins it and sees how far it has come.
@MainActor
@Observable
package final class UpdateController {
    /// A check the user asked for and still follows.
    package private(set) var isChecking = false
    package private(set) var readyUpdate: StagedUpdate?
    package var isBannerDismissed = false
    private var progress: UpdateProgress?
    /// The web host forwards progress on its own. As part of the state it
    /// would have the whole library compared several times a second.
    @ObservationIgnored package var onProgress: (UpdateProgress?) -> Void = { _ in }
    /// Work a restart would cut short; set by the app once the store exists.
    @ObservationIgnored package var isBusy: () -> Bool = { false }

    package static let initialDelay: Duration = .seconds(5)
    package static let checkInterval: Duration = .seconds(4 * 60 * 60)
    /// After a check the network cut short.
    package static let retryInterval: Duration = .seconds(15 * 60)
    /// Waits between attempts that brought nothing new. As long as every
    /// attempt gets further than the last, a download goes on.
    @ObservationIgnored package var attemptPauses: [Duration] = [.seconds(1), .seconds(3), .seconds(8), .seconds(15)]
    package let currentVersion: String
    private let currentBuild: Int?
    private let feedURL: URL
    private let updatesDirectory: URL
    private let host: any StudioUpdateHost
    private let verifier: any UpdateSignatureVerifying
    @ObservationIgnored private var periodicCheck: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Outcome, any Error>?
    @ObservationIgnored private var request = 0

    package init(host: any StudioUpdateHost, verifier: any UpdateSignatureVerifying, feedURL: URL,
                 updatesDirectory: URL, currentVersion: String, currentBuild: Int?) {
        self.host = host
        self.verifier = verifier
        self.feedURL = feedURL
        self.updatesDirectory = updatesDirectory
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
    }

    deinit { periodicCheck?.cancel() }

    package var isEnabled: Bool { currentBuild != nil }
    package var canCheck: Bool { isEnabled && !isChecking }
    package var needsPassword: Bool { host.needsPassword }
    /// Automatic downloads stay out of sight.
    package var shownProgress: UpdateProgress? { isChecking ? progress ?? UpdateProgress() : nil }

    private enum Outcome {
        case current, needsMoving, waiting(StagedUpdate), downloaded
    }

    package func start() {
        guard isEnabled, periodicCheck == nil else { return }
        // A build staged by a previous run was never installed; start over
        // from the server.
        try? FileManager.default.removeItem(at: updatesDirectory)
        host.clearSwap()

        periodicCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.initialDelay)
            while !Task.isCancelled {
                guard let pause = await self?.checkQuietly() else { return }
                try? await Task.sleep(for: pause)
            }
        }
    }

    package func checkForUpdates() {
        Task {
            await check(userInitiated: true)
        }
    }

    package func restartToUpdate() {
        do {
            try restartAfterConfirmation()
        } catch is CancellationError {
            return
        } catch {
            host.showFailure(error)
        }
    }

    /// The web host presents its own confirmation and reports failures through
    /// the bridge. Recheck readiness after the asynchronous confirmation.
    package func restartAfterConfirmation() throws {
        guard let update = readyUpdate, !isBusy() else { return }
        switch host.readiness(of: update) {
        case .installable:
            try host.install(update, elevated: needsPassword)
        case .superseded:
            // A newer build is already in place; just reopen it.
            discardStagedUpdate(update)
        case .damaged:
            discardStagedUpdate(update)
            throw StudioUpdateError.invalidArchive
        }
        readyUpdate = nil
        try host.relaunch()
    }

    /// Quitting installs a ready update unless that would ask for a password
    /// on the way out.
    package func installReadyUpdateOnQuit() {
        guard let update = readyUpdate, !needsPassword else { return }
        readyUpdate = nil
        guard host.readiness(of: update) == .installable else {
            // The next launch starts over from the server.
            discardStagedUpdate(update)
            return
        }
        try? host.install(update, elevated: false)
    }

    private func discardStagedUpdate(_ update: StagedUpdate) {
        readyUpdate = nil
        try? FileManager.default.removeItem(at: update.bundleURL.deletingLastPathComponent())
    }

    /// Automatic checks fail silently; only 检查更新… reports anything.
    package func check(userInitiated: Bool) async {
        guard userInitiated else {
            _ = await checkQuietly()
            return
        }
        guard canCheck else { return }
        do {
            switch try await follow() {
            case .current: host.showUpToDate(version: currentVersion)
            case .needsMoving: host.showMoveToApplications()
            case .waiting(let update): offerRestart(for: update)
            // The banner takes the place of the progress. A download can take
            // minutes, and a dialog would cut into whatever is being done by then.
            case .downloaded, nil: break
            }
        } catch {
            host.showFailure(error)
        }
    }

    /// Same policy as the automatic check, with errors returned to the
    /// calling UI and no calls to the platform's modal presentation methods.
    /// False when the user stopped following it in the meantime.
    @discardableResult
    package func checkWithoutDialogs() async throws -> Bool {
        guard canCheck else { throw CocoaError(.featureUnsupported) }
        let outcome = try await follow()
        if case .needsMoving = outcome { throw CocoaError(.featureUnsupported) }
        return outcome != nil
    }

    /// The download goes on out of sight, and 检查更新… brings it back.
    package func hideProgress() {
        guard isChecking else { return }
        request += 1
        isChecking = false
        onProgress(nil)
    }

    /// Nil once the user has hidden the progress: neither the result nor a
    /// failure is to come up then.
    private func follow() async throws -> Outcome? {
        request += 1
        let current = request
        isChecking = true
        onProgress(shownProgress)
        defer {
            if request == current {
                isChecking = false
                onProgress(nil)
            }
        }
        do {
            let outcome = try await join()
            return request == current ? outcome : nil
        } catch {
            guard request == current else { return nil }
            throw error
        }
    }

    /// Returns when to look again.
    private func checkQuietly() async -> Duration {
        guard isEnabled else { return Self.checkInterval }
        do {
            _ = try await join()
            return Self.checkInterval
        } catch is StudioUpdateError {
            // What the server offers is wrong. Fetching it again soon is no help.
            return Self.checkInterval
        } catch {
            return Self.retryInterval
        }
    }

    private func join() async throws -> Outcome {
        guard let currentBuild else { throw CocoaError(.featureUnsupported) }
        if let running { return try await running.value }
        let task = Task {
            defer {
                running = nil
                progress = nil
            }
            return try await fetchAndStage(currentBuild: currentBuild)
        }
        running = task
        return try await task.value
    }

    private func show(_ value: UpdateProgress) {
        guard value != progress else { return }
        progress = value
        if isChecking { onProgress(value) }
    }

    private func fetchAndStage(currentBuild: Int) async throws -> Outcome {
        let manifest = try await fetchManifest()
        let newestBuild = max(currentBuild, readyUpdate?.manifest.build ?? 0)
        guard manifest.build > newestBuild, manifest.runsOnThisSystem else {
            return readyUpdate.map(Outcome.waiting) ?? .current
        }
        guard host.canUpdate else { return .needsMoving }
        let archive = try await download(manifest)
        show(.init(phase: .verifying, version: manifest.version, received: Int(manifest.length), total: Int(manifest.length)))
        let directory = updatesDirectory.appendingPathComponent(String(manifest.build), isDirectory: true)
        let host = host
        let verifier = verifier
        let update = try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: archive) }
            let verified = try VerifiedUpdateArchive(url: archive, manifest: manifest, verifier: verifier)
            return try host.stage(verified, into: directory, currentBuild: currentBuild)
        }.value
        if let previous = readyUpdate {
            try? FileManager.default.removeItem(at: previous.bundleURL.deletingLastPathComponent())
        }
        readyUpdate = update
        isBannerDismissed = false
        return .downloaded
    }

    private func offerRestart(for update: StagedUpdate) {
        guard !isBusy() else {
            host.showReadyWhileBusy(update)
            return
        }
        if host.confirmRestart(for: update, needsPassword: needsPassword) {
            restartToUpdate()
        }
    }

    private func fetchManifest() async throws -> UpdateManifest {
        let (data, status) = try await host.fetch(feedURL, timeout: 30)
        guard status == 200 else { throw URLError(.badServerResponse) }
        do {
            return try JSONDecoder().decode(UpdateManifest.self, from: data)
        } catch {
            throw StudioUpdateError.invalidManifest
        }
    }

    private func download(_ manifest: UpdateManifest) async throws -> URL {
        guard let url = manifest.archiveURL(relativeTo: feedURL) else {
            throw StudioUpdateError.invalidManifest
        }
        let (temporaryURL, status) = try await transfer(manifest, from: url)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard status == 200 else { throw URLError(.badServerResponse) }

        try FileManager.default.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        let archive = updatesDirectory.appendingPathComponent(manifest.archive)
        try? FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: temporaryURL, to: archive)
        return archive
    }

    /// A slow connection breaks now and then. Carry on where it stopped, and
    /// give up only after several attempts in a row that got no further.
    private func transfer(_ manifest: UpdateManifest, from url: URL) async throws -> (URL, Int) {
        var shown = UpdateProgress(phase: .downloading, version: manifest.version, total: Int(manifest.length))
        var rate = TransferRate()
        var furthest: Int64 = 0
        var idle = 0
        show(shown)
        while true {
            let count = TransferCount()
            func update() {
                guard let received = count.received else { return }
                rate.add(received)
                shown.phase = .downloading
                shown.received = Int(received)
                shown.minutesLeft = rate.minutesLeft(until: manifest.length)
                show(shown)
            }
            let meter = Task {
                while !Task.isCancelled {
                    update()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { meter.cancel() }
            do {
                return try await host.download(url, length: manifest.length, timeout: 30) { count.report($0) }
            } catch where Self.isInterruption(error) {
                meter.cancel()
                update()
                let received = count.received ?? 0
                idle = received > furthest ? 0 : idle + 1
                furthest = max(furthest, received)
                guard idle < attemptPauses.count else { throw error }
                shown.phase = .interrupted
                shown.minutesLeft = nil
                rate = TransferRate()
                show(shown)
                try await Task.sleep(for: attemptPauses[idle])
            }
        }
    }

    /// The connection, as opposed to a refusal, a full disk or a bad package.
    private static func isInterruption(_ error: Error) -> Bool {
        if error is StudioUpdateError || error is CancellationError || error is CocoaError { return false }
        return (error as? URLError)?.code != .badServerResponse
    }

    /// `-UpdateFeedURL <url>` on the command line points a packaged app at a
    /// test feed: HTTPS, or HTTP on this Mac. Updates still have to carry the
    /// real signature.
    package static func feedOverride(in defaults: UserDefaults) -> URL? {
        guard let value = defaults.string(forKey: "UpdateFeedURL"),
              let url = URL(string: value),
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host)) else {
            return nil
        }
        return url
    }
}
