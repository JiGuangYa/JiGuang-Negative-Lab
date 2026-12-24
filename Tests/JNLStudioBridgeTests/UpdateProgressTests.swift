import Foundation
import Testing
import JNLStudio
@testable import JNLStudioBridge

/// A download the test finishes by hand. Nothing leaves the process.
@MainActor
private final class SlowUpdate: StudioUpdateHost {
    let root: URL
    let feed = URL(string: "https://updates.invalid/update.json")!
    private let gate = AsyncStream<Void>.makeStream()
    let needsPassword = false
    let canUpdate = true

    init(root: URL) { self.root = root }

    struct Verifier: UpdateSignatureVerifying {
        func verify(signature: String, data: Data) -> Bool { true }
    }

    func controller() -> UpdateController {
        UpdateController(host: self, verifier: Verifier(), feedURL: feed, updatesDirectory: root.appendingPathComponent("updates"),
                         currentVersion: "1.2.3", currentBuild: 42)
    }

    func finish() { gate.continuation.finish() }

    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        (try JSONEncoder().encode(UpdateManifest(version: "1.3.0", build: 43, minimumSystemVersion: "1.0",
                                                 archive: "next.zip", length: 3, signature: "")), 200)
    }

    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        progress(1)
        for await _ in gate.stream {}
        let file = root.appendingPathComponent("download")
        try Data([1, 2, 3]).write(to: file)
        return (file, 200)
    }

    nonisolated func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate {
        StagedUpdate(manifest: archive.manifest, bundleURL: directory.appendingPathComponent("next"))
    }

    func clearSwap() {}
    func readiness(of update: StagedUpdate) -> UpdateReadiness { .installable }
    func install(_ update: StagedUpdate, elevated: Bool) throws {}
    func relaunch() throws {}
    func showFailure(_ error: Error) { Issue.record("dialog") }
    func showUpToDate(version: String) { Issue.record("dialog") }
    func showMoveToApplications() { Issue.record("dialog") }
    func showReadyWhileBusy(_ update: StagedUpdate) { Issue.record("dialog") }
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool { Issue.record("dialog"); return false }
}

@MainActor
struct UpdateProgressTests {
    @Test func progressTravelsBesideTheStateAndCanBeHidden() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let host = SlowUpdate(root: session.root)
        session.updater = host.controller()
        try await session.send("state")
        func events() -> [[String: Any]] {
            session.messages.filter { $0["event"] as? String == "studio.update" }.compactMap { $0["payload"] as? [String: Any] }
        }
        func state() -> StudioState { session.bridge.snapshot() }
        let check = Task { try await session.send("command", ["type": "checkUpdates"])?["error"] == nil }
        while events().last?["received"] as? Int != 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(events().first?["phase"] as? String == "checking")
        #expect(events().last?["phase"] as? String == "downloading" && events().last?["version"] as? String == "1.3.0")
        #expect(state().update == .checking && state().enabledCommands?.contains("checkUpdates") == false)

        // The library is not compared again for every step of the download.
        try await Task.sleep(for: .milliseconds(60))
        let revision = session.bridge.revision
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.bridge.revision == revision)

        try await session.send("command", ["type": "hideUpdate"])
        #expect(state().update == .idle && state().enabledCommands?.contains("checkUpdates") == true)
        let quiet = events().count
        host.finish()
        #expect(try await check.value && events().count == quiet)
        #expect(state().update == .ready && state().availableVersion == "1.3.0")
    }
}
