import Foundation
import JNLStudio

/// Devhost only. Exercise the shared manifest, staging and restart paths
/// without making a network request, launching an installer or relaunching.
@MainActor
final class OfflineUpdates: StudioUpdateHost {
    private let directory: URL
    private let feed = URL(string: "https://updates.invalid/test/update.json")!
    private var checks = 0
    private var attempts = 0
    let needsPassword = false
    let canUpdate = true

    init(directory: URL) { self.directory = directory }

    private struct FixtureVerifier: UpdateSignatureVerifying {
        func verify(signature: String, data: Data) -> Bool {
            signature == "fixture" && data == Data([1, 2, 3])
        }
    }

    func controller() -> UpdateController {
        UpdateController(host: self, verifier: FixtureVerifier(), feedURL: feed,
                         updatesDirectory: directory.appendingPathComponent("updates"),
                         currentVersion: "1.1.0", currentBuild: 11)
    }

    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        guard url == feed else { throw URLError(.badURL) }
        // The browser checks the failure, current, then available states
        // in a single session so it also sees any stale banner or error.
        checks += 1
        if checks == 1 { return (Data("[]".utf8), 200) }
        let manifest = UpdateManifest(version: "1.2.0", build: checks == 2 ? 11 : 12,
                                      minimumSystemVersion: "1.0", archive: "build.zip",
                                      length: 3, signature: "fixture")
        return (try JSONEncoder().encode(manifest), 200)
    }

    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        guard url == feed.deletingLastPathComponent().appendingPathComponent("build.zip") else {
            throw URLError(.badURL)
        }
        // Broken off once, long enough for a person or a browser to see.
        attempts += 1
        progress(Int64(attempts))
        try await Task.sleep(for: .milliseconds(attempts == 1 ? 600 : 1500))
        if attempts == 1 { throw URLError(.networkConnectionLost) }
        let file = directory.appendingPathComponent("download")
        try Data([1, 2, 3]).write(to: file)
        return (file, 200)
    }

    nonisolated func stage(_ archive: VerifiedUpdateArchive, into directory: URL,
                           currentBuild: Int) throws -> StagedUpdate {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("staged")
        try FileManager.default.copyItem(at: archive.url, to: file)
        return StagedUpdate(manifest: archive.manifest, bundleURL: file)
    }

    func readiness(of update: StagedUpdate) -> UpdateReadiness {
        FileManager.default.fileExists(atPath: update.bundleURL.path) ? .installable : .damaged
    }

    func install(_ update: StagedUpdate, elevated: Bool) throws {
        try FileManager.default.copyItem(at: update.bundleURL, to: directory.appendingPathComponent("test-install"))
    }

    func relaunch() throws {
        try Data("restart".utf8).write(to: directory.appendingPathComponent("test-restart"))
    }

    func installOnQuit(_ controller: UpdateController) {
        controller.installReadyUpdateOnQuit()
        record("quit-hook")
    }

    private func record(_ event: String) {
        do { try Data(event.utf8).write(to: directory.appendingPathComponent(event)) }
        catch { FileHandle.standardError.write(Data("\(error)\n".utf8)) }
    }

    // Any attempt to present a native dialog is a test failure.
    func clearSwap() { record("clear") }
    func showFailure(_ error: Error) { record("dialog") }
    func showUpToDate(version: String) { record("dialog") }
    func showMoveToApplications() { record("dialog") }
    func showReadyWhileBusy(_ update: StagedUpdate) { record("dialog") }
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool {
        record("dialog")
        return false
    }
}
