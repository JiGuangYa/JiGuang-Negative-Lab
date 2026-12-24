import AppKit
import JNLStudio

extension UpdateController {
    convenience init(bundle: Bundle = .main) {
        // Command-line overrides live in the standard argument domain.
        let feed = Self.feedOverride(in: AppDefaults.store) ?? UpdateConfiguration.feedURL
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundle.bundleIdentifier ?? "com.jiguang.negative-lab", isDirectory: true)
        // Every launch clears the first folder. The second keeps a download
        // that was cut short.
        let directory = caches.appendingPathComponent("Updates", isDirectory: true)
        let host = MacUpdateHost(bundle: bundle, partial: caches.appendingPathComponent("UpdatesPartial", isDirectory: true))
        let packaged = bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil
        let build = (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
        self.init(host: host, verifier: CryptoKitUpdateVerifier(publicKey: UpdateConfiguration.publicKey),
                  feedURL: feed, updatesDirectory: directory,
                  currentVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                  currentBuild: packaged ? build : nil)
    }
}

private struct MacUpdateHost: StudioUpdateHost {
    let appURL: URL
    let bundleIdentifier: String
    let teamIdentifier: String?
    let session: URLSession
    let transfer: UpdateDownload

    init(bundle: Bundle, partial: URL) {
        session = URLSession(configuration: .ephemeral)
        transfer = UpdateDownload(folder: partial, session: session)
        appURL = bundle.bundleURL
        bundleIdentifier = bundle.bundleIdentifier ?? ""
        teamIdentifier = UpdateInstaller.teamIdentifier(of: bundle.bundleURL)
    }

    var needsPassword: Bool { !UpdateInstaller.canReplaceWithoutAuthorization(appURL) }
    var canUpdate: Bool { UpdateInstaller.canUpdate(appURL) }

    func clearSwap() { try? FileManager.default.removeItem(at: UpdateInstaller.swapURL(for: appURL)) }

    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        let transfer = transfer
        // Off the main actor: this takes the package apart byte by byte.
        let file = try await Task.detached(priority: .utility) {
            try await transfer.fetch(url, length: length, timeout: timeout, progress: progress)
        }.value
        return (file, 200)
    }

    nonisolated func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate {
        try UpdateInstaller.stage(archive, into: directory, bundleIdentifier: bundleIdentifier,
                                  currentBuild: currentBuild, teamIdentifier: teamIdentifier)
    }

    func readiness(of update: StagedUpdate) -> UpdateReadiness {
        if UpdateInstaller.isSuperseded(update, byAppAt: appURL) { return .superseded }
        return UpdateInstaller.isStillInstallable(update, bundleIdentifier: bundleIdentifier,
                                                  teamIdentifier: teamIdentifier) ? .installable : .damaged
    }

    func install(_ update: StagedUpdate, elevated: Bool) throws {
        if elevated {
            try UpdateInstaller.installWithAdministratorPrivileges(update, replacing: appURL)
        } else {
            try UpdateInstaller.install(update, replacing: appURL)
        }
    }

    func relaunch() throws {
        let relauncher = try UpdateInstaller.relaunch(appURL)
        NSApp.terminate(nil)
        // Quitting was cancelled. The new build is in place for the next launch.
        relauncher.terminate()
    }

    func showFailure(_ error: Error) { UpdateAlerts.showFailure(error) }
    func showUpToDate(version: String) { UpdateAlerts.showUpToDate(version: version) }
    func showMoveToApplications() { UpdateAlerts.showMoveToApplications() }
    func showReadyWhileBusy(_ update: StagedUpdate) { UpdateAlerts.showReadyWhileBusy(update) }
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool {
        UpdateAlerts.confirmRestart(for: update, needsPassword: needsPassword)
    }
}
