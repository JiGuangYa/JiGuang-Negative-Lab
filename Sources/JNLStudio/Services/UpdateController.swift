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
    func download(_ url: URL, timeout: TimeInterval) async throws -> (URL, Int)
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
@MainActor
@Observable
package final class UpdateController {
    package private(set) var isChecking = false
    package private(set) var readyUpdate: StagedUpdate?
    package var isBannerDismissed = false
    /// Work a restart would cut short; set by the app once the store exists.
    @ObservationIgnored package var isBusy: () -> Bool = { false }

    package static let initialDelay: Duration = .seconds(5)
    package static let checkInterval: Duration = .seconds(4 * 60 * 60)
    package let currentVersion: String
    private let currentBuild: Int?
    private let feedURL: URL
    private let updatesDirectory: URL
    private let host: any StudioUpdateHost
    private let verifier: any UpdateSignatureVerifying
    @ObservationIgnored private var periodicCheck: Task<Void, Never>?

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

    package func start() {
        guard isEnabled, periodicCheck == nil else { return }
        // A build staged by a previous run was never installed; start over
        // from the server.
        try? FileManager.default.removeItem(at: updatesDirectory)
        host.clearSwap()

        periodicCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.initialDelay)
            while !Task.isCancelled {
                await self?.check(userInitiated: false)
                try? await Task.sleep(for: Self.checkInterval)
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
        guard canCheck, let currentBuild else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            try await fetchAndStage(currentBuild: currentBuild, userInitiated: userInitiated)
        } catch {
            if userInitiated { host.showFailure(error) }
        }
    }

    /// Same policy as the automatic check, with errors returned to the
    /// calling UI and no calls to the platform's modal presentation methods.
    package func checkWithoutDialogs() async throws {
        guard canCheck, let currentBuild else { throw CocoaError(.featureUnsupported) }
        isChecking = true
        defer { isChecking = false }
        try await fetchAndStage(currentBuild: currentBuild, userInitiated: false)
    }

    private func fetchAndStage(currentBuild: Int, userInitiated: Bool) async throws {
        let manifest = try await fetchManifest()
        let newestBuild = max(currentBuild, readyUpdate?.manifest.build ?? 0)
        guard manifest.build > newestBuild, manifest.runsOnThisSystem else {
            if userInitiated {
                if let readyUpdate {
                    offerRestart(for: readyUpdate)
                } else {
                    host.showUpToDate(version: currentVersion)
                }
            }
            return
        }
        guard host.canUpdate else {
            guard userInitiated else { throw CocoaError(.featureUnsupported) }
            host.showMoveToApplications()
            return
        }
        let archive = try await download(manifest)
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
        if userInitiated {
            offerRestart(for: update)
        }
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
        let (temporaryURL, status) = try await host.download(url, timeout: 60)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard status == 200 else { throw URLError(.badServerResponse) }

        try FileManager.default.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        let archive = updatesDirectory.appendingPathComponent(manifest.archive)
        try? FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: temporaryURL, to: archive)
        return archive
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
