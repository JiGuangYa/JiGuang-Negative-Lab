import JNLStudio
import AppKit
import Foundation
import Observation

/// Checks the update server 5 s after launch and every 4 hours, downloads and
/// verifies a newer build in the background, and swaps it in when the app
/// quits or the user restarts from the banner.
@MainActor
@Observable
final class UpdateController {
    private(set) var isChecking = false
    private(set) var readyUpdate: StagedUpdate?
    var isBannerDismissed = false
    /// Work a restart would cut short; set by the app once the store exists.
    @ObservationIgnored var isBusy: () -> Bool = { false }

    let appURL: URL
    let currentVersion: String
    private let bundleIdentifier: String?
    private let currentBuild: Int?
    private let teamIdentifier: String?
    private let feedURL: URL
    private let updatesDirectory: URL
    private let session = URLSession(configuration: .ephemeral)
    @ObservationIgnored private var periodicCheck: Task<Void, Never>?

    init(bundle: Bundle = .main) {
        appURL = bundle.bundleURL
        bundleIdentifier = bundle.bundleIdentifier
        currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        currentBuild = (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
        teamIdentifier = UpdateInstaller.teamIdentifier(of: bundle.bundleURL)
        // Command-line arguments land in the standard defaults' argument
        // domain, not in the QA suite selected by JNL_DEFAULTS_SUITE.
        feedURL = Self.feedOverride(in: .standard) ?? UpdateConfiguration.feedURL
        updatesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundle.bundleIdentifier ?? "com.jiguang.negative-lab", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    /// Only a packaged app has a build number to compare and a bundle to
    /// replace; `swift run` builds never update.
    var isEnabled: Bool {
        appURL.pathExtension == "app" && bundleIdentifier != nil && currentBuild != nil
    }

    var needsPassword: Bool {
        !UpdateInstaller.canReplaceWithoutAuthorization(appURL)
    }

    func start() {
        guard isEnabled, periodicCheck == nil else { return }
        // A build staged by a previous run was never installed; start over
        // from the server.
        try? FileManager.default.removeItem(at: updatesDirectory)
        try? FileManager.default.removeItem(at: UpdateInstaller.swapURL(for: appURL))

        periodicCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.check(userInitiated: false)
                try? await Task.sleep(for: UpdateConfiguration.checkInterval)
            }
        }
    }

    func checkForUpdates() {
        Task {
            await check(userInitiated: true)
        }
    }

    func restartToUpdate() {
        guard let update = readyUpdate, !isBusy() else { return }
        do {
            switch readiness(of: update) {
            case .installable:
                if needsPassword {
                    try UpdateInstaller.installWithAdministratorPrivileges(update, replacing: appURL)
                } else {
                    try UpdateInstaller.install(update, replacing: appURL)
                }
            case .superseded:
                // A newer build is already in place; just reopen it.
                discardStagedUpdate(update)
            case .damaged:
                discardStagedUpdate(update)
                throw UpdateInstaller.UpdateError.invalidArchive
            }
            readyUpdate = nil
            let relauncher = try UpdateInstaller.relaunch(appURL)
            NSApp.terminate(nil)
            // Still running: quitting was cancelled (the read-only library
            // prompt). The new build is already in place for the next launch.
            relauncher.terminate()
        } catch is CancellationError {
            return
        } catch {
            UpdateAlerts.showFailure(error)
        }
    }

    /// Quitting installs a ready update unless that would ask for a password
    /// on the way out.
    func installReadyUpdateOnQuit() {
        guard let update = readyUpdate, !needsPassword else { return }
        readyUpdate = nil
        guard readiness(of: update) == .installable else {
            // The next launch starts over from the server.
            discardStagedUpdate(update)
            return
        }
        try? UpdateInstaller.install(update, replacing: appURL)
    }

    private enum StagedUpdateReadiness {
        case installable
        /// The app on disk is already this build or newer.
        case superseded
        /// The staged bundle no longer verifies.
        case damaged
    }

    /// The staged bundle and the installed app as they are now, not as they
    /// were when the update was verified.
    private func readiness(of update: StagedUpdate) -> StagedUpdateReadiness {
        if UpdateInstaller.isSuperseded(update, byAppAt: appURL) { return .superseded }
        guard let bundleIdentifier,
              UpdateInstaller.isStillInstallable(
                  update,
                  bundleIdentifier: bundleIdentifier,
                  teamIdentifier: teamIdentifier
              ) else { return .damaged }
        return .installable
    }

    private func discardStagedUpdate(_ update: StagedUpdate) {
        readyUpdate = nil
        try? FileManager.default.removeItem(at: update.bundleURL.deletingLastPathComponent())
    }

    /// Automatic checks fail silently; only 检查更新… reports anything.
    private func check(userInitiated: Bool) async {
        guard isEnabled, !isChecking, let bundleIdentifier, let currentBuild else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            let manifest = try await fetchManifest()
            let newestBuild = max(currentBuild, readyUpdate?.manifest.build ?? 0)
            guard manifest.build > newestBuild, manifest.runsOnThisSystem else {
                if userInitiated {
                    if let readyUpdate {
                        offerRestart(for: readyUpdate)
                    } else {
                        UpdateAlerts.showUpToDate(version: currentVersion)
                    }
                }
                return
            }
            guard UpdateInstaller.canUpdate(appURL) else {
                if userInitiated {
                    UpdateAlerts.showMoveToApplications()
                }
                return
            }

            let archive = try await download(manifest)
            let directory = updatesDirectory.appendingPathComponent(String(manifest.build), isDirectory: true)
            let teamIdentifier = teamIdentifier
            let update = try await Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: archive) }
                return try UpdateInstaller.stage(
                    archive: archive,
                    manifest: manifest,
                    into: directory,
                    bundleIdentifier: bundleIdentifier,
                    currentBuild: currentBuild,
                    teamIdentifier: teamIdentifier
                )
            }.value
            if let previous = readyUpdate {
                try? FileManager.default.removeItem(at: previous.bundleURL.deletingLastPathComponent())
            }
            readyUpdate = update
            isBannerDismissed = false
            if userInitiated {
                offerRestart(for: update)
            }
        } catch {
            if userInitiated {
                UpdateAlerts.showFailure(error)
            }
        }
    }

    private func offerRestart(for update: StagedUpdate) {
        guard !isBusy() else {
            UpdateAlerts.showReadyWhileBusy(update)
            return
        }
        if UpdateAlerts.confirmRestart(for: update, needsPassword: needsPassword) {
            restartToUpdate()
        }
    }

    private func fetchManifest() async throws -> UpdateManifest {
        let request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(of: response)
        do {
            return try JSONDecoder().decode(UpdateManifest.self, from: data)
        } catch {
            throw UpdateInstaller.UpdateError.invalidManifest
        }
    }

    private func download(_ manifest: UpdateManifest) async throws -> URL {
        guard let url = manifest.archiveURL(relativeTo: feedURL) else {
            throw UpdateInstaller.UpdateError.invalidManifest
        }
        let (temporaryURL, response) = try await session.download(for: URLRequest(url: url, timeoutInterval: 60))
        try Self.checkStatus(of: response)

        try FileManager.default.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        let archive = updatesDirectory.appendingPathComponent(manifest.archive)
        try? FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: temporaryURL, to: archive)
        return archive
    }

    private static func checkStatus(of response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw URLError(.badServerResponse)
        }
    }

    /// `-UpdateFeedURL <url>` on the command line points a packaged app at a
    /// test feed: HTTPS, or HTTP on this Mac. Updates still have to carry the
    /// real signature.
    private static func feedOverride(in defaults: UserDefaults) -> URL? {
        guard let value = defaults.string(forKey: "UpdateFeedURL"),
              let url = URL(string: value),
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host)) else {
            return nil
        }
        return url
    }
}
