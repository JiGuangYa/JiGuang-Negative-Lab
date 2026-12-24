import Foundation
import Testing
@testable import JNLStudio

/// The feed and downloads never leave memory or the test's temporary directory.
@MainActor
private final class UpdateHost: StudioUpdateHost {
    let root: URL
    let feed = URL(string: "https://updates.invalid/test/update.json")!
    var build = 12
    var minimum = "1.0"
    var archive = "build.zip"
    var length: Int64 = 3
    var signature = "fixture"
    var feedStatus = 200
    var downloadStatus = 200
    var malformed = false
    var needsPassword = false
    var canUpdate = true
    var confirm = false
    var readiness = UpdateReadiness.installable
    var requests: [URL] = []
    var events: [String] = []
    /// What each attempt has on hand when the connection breaks.
    var breaks: [Int64] = []
    var breakError: any Error = URLError(.networkConnectionLost)
    /// Holds the download until the test lets go.
    var gate: AsyncStream<Void>?

    init() throws { root = try temporaryFolder() }
    deinit { try? FileManager.default.removeItem(at: root) }

    struct Verifier: UpdateSignatureVerifying {
        func verify(signature: String, data: Data) -> Bool {
            signature == "fixture" && data == Data([1, 2, 3])
        }
    }

    func controller(build: Int? = 11) -> UpdateController {
        UpdateController(host: self, verifier: Verifier(), feedURL: feed,
                         updatesDirectory: root.appendingPathComponent("updates"),
                         currentVersion: "1.1.0", currentBuild: build)
    }

    func clearSwap() { events.append("clear") }

    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        #expect(url == feed && timeout == 30)
        requests.append(url)
        let value = UpdateManifest(version: "1.2.0", build: build, minimumSystemVersion: minimum,
                                   archive: archive, length: length, signature: signature)
        return (malformed ? Data("[]".utf8) : try JSONEncoder().encode(value), feedStatus)
    }

    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        #expect(timeout == 30 && length == self.length)
        requests.append(url)
        if !breaks.isEmpty {
            progress(breaks.removeFirst())
            throw breakError
        }
        if let gate {
            progress(1)
            for await _ in gate {}
        }
        let file = root.appendingPathComponent("download")
        try Data([1, 2, 3]).write(to: file)
        return (file, downloadStatus)
    }

    nonisolated func stage(
        _ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int
    ) throws -> StagedUpdate {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bundle = directory.appendingPathComponent("JNL")
        try FileManager.default.copyItem(at: archive.url, to: bundle)
        return StagedUpdate(manifest: archive.manifest, bundleURL: bundle)
    }

    func readiness(of update: StagedUpdate) -> UpdateReadiness { readiness }
    func install(_ update: StagedUpdate, elevated: Bool) throws { events.append(elevated ? "elevate" : "install") }
    func relaunch() throws { events.append("restart") }
    func showFailure(_ error: Error) { events.append("failure") }
    func showUpToDate(version: String) { events.append(version) }
    func showMoveToApplications() { events.append("move") }
    func showReadyWhileBusy(_ update: StagedUpdate) { events.append("busy") }
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool {
        events.append("offer")
        return confirm
    }
}

@MainActor
struct UpdateControllerTests {
    @Test func webChecksPropagateFailuresAndLeaveConfirmationToTheBrowser() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        host.malformed = true
        await #expect(throws: StudioUpdateError.self) { try await controller.checkWithoutDialogs() }
        #expect(controller.canCheck && controller.readyUpdate == nil)
        host.malformed = false
        try await controller.checkWithoutDialogs()
        #expect(controller.readyUpdate?.manifest.version == "1.2.0")
        controller.isBusy = { true }
        try controller.restartAfterConfirmation()
        #expect(host.events.isEmpty)
        controller.isBusy = { false }
        try controller.restartAfterConfirmation()
        #expect(host.events == ["install", "restart"])
    }

    @Test func schedulingAndBuildPolicy() async throws {
        let host = try UpdateHost()
        let disabled = host.controller(build: nil)
        disabled.start()
        await disabled.check(userInitiated: true)
        #expect(host.requests.isEmpty && host.events.isEmpty)
        do {
            // Gone before its automatic check, which a slow machine would reach.
            let started = host.controller()
            started.start()
            started.start()
        }
        #expect(UpdateController.initialDelay == .seconds(5))
        #expect(UpdateController.checkInterval == .seconds(14_400))
        #expect(host.events == ["clear"])
        let controller = host.controller()
        host.build = 11
        await controller.check(userInitiated: true)
        host.build = 12
        host.minimum = "9999"
        await controller.check(userInitiated: true)
        host.minimum = "1..2"
        await controller.check(userInitiated: true)
        host.minimum = "1"
        host.canUpdate = false
        await controller.check(userInitiated: true)
        #expect(host.events == ["clear", "1.1.0", "1.1.0", "1.1.0", "move"])
        #expect(host.requests == Array(repeating: host.feed, count: 4))
    }

    @Test func rejectedDownloadsNeverStage() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        host.feedStatus = 503
        await controller.check(userInitiated: false)
        #expect(host.events.isEmpty)
        await controller.check(userInitiated: true)
        host.feedStatus = 200
        host.malformed = true
        await controller.check(userInitiated: true)
        host.malformed = false
        let invalidArchives = ["../dir.zip", "a/b.zip", "dir\\app.zip", "C:app.zip", ".zip", "app.exe"]
        for archive in invalidArchives {
            host.archive = archive
            await controller.check(userInitiated: true)
        }
        #expect(host.requests.allSatisfy { $0 == host.feed })
        host.archive = "build.zip"
        host.downloadStatus = 404
        await controller.check(userInitiated: true)
        host.downloadStatus = 200
        host.length = 2
        await controller.check(userInitiated: true)
        host.length = 3
        host.signature = "rejected"
        await controller.check(userInitiated: true)
        #expect(host.events == Array(repeating: "failure", count: invalidArchives.count + 5))
        #expect(controller.readyUpdate == nil && controller.canCheck)
        #expect(!FileManager.default.fileExists(atPath: host.root.appendingPathComponent("updates/build.zip").path))
    }

    @Test func supersedingAndBusyRestart() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        await controller.check(userInitiated: false)
        let first = try #require(controller.readyUpdate)
        #expect(try Data(contentsOf: first.bundleURL) == Data([1, 2, 3]))
        #expect(host.requests.last?.absoluteString == "https://updates.invalid/test/build.zip")
        controller.isBannerDismissed = true
        host.build = 13
        host.signature = "rejected"
        await controller.check(userInitiated: false)
        #expect(controller.readyUpdate == first && controller.isBannerDismissed)
        host.signature = "fixture"
        controller.isBusy = { true }
        await controller.check(userInitiated: true)
        #expect(controller.readyUpdate?.manifest.build == 13 && !controller.isBannerDismissed)
        // The banner says so. A dialog minutes after the question would cut
        // into other work, and comes only when asking about a finished one.
        #expect(host.events.isEmpty)
        await controller.check(userInitiated: true)
        #expect(!FileManager.default.fileExists(atPath: first.bundleURL.path))
        controller.restartToUpdate()
        host.needsPassword = true
        controller.installReadyUpdateOnQuit()
        #expect(host.events == ["busy"])
        controller.isBusy = { false }
        host.confirm = true
        await controller.check(userInitiated: true)
        #expect(host.events == ["busy", "offer", "elevate", "restart"])
        #expect(controller.readyUpdate == nil)
    }

    @Test func readinessIsRecheckedBeforeInstalling() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        for state in [UpdateReadiness.damaged, .superseded, .installable] {
            await controller.check(userInitiated: false)
            host.readiness = state
            if state == .installable { controller.installReadyUpdateOnQuit() }
            else { controller.restartToUpdate() }
            #expect(controller.readyUpdate == nil)
        }
        #expect(host.events == ["failure", "restart", "install"])
    }

    @Test func askingDuringTheAutomaticDownloadJoinsIt() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        var shown: [UpdateProgress?] = []
        controller.onProgress = { shown.append($0) }
        let (gate, release) = AsyncStream<Void>.makeStream()
        host.gate = gate
        let automatic = Task { await controller.check(userInitiated: false) }
        while host.requests.count < 2 { await Task.yield() }
        // Out of sight, and no reason to refuse someone who asks.
        #expect(controller.canCheck && controller.shownProgress == nil && shown.isEmpty)
        let asked = Task { await controller.check(userInitiated: true) }
        while !controller.isChecking { await Task.yield() }
        #expect(!controller.canCheck)
        #expect(controller.shownProgress?.phase == .downloading && controller.shownProgress?.version == "1.2.0")
        while controller.shownProgress?.received != 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.shownProgress?.total == 3 && controller.shownProgress?.minutesLeft == nil)

        // Put away, it may be asked for again. The first question has lost its answer.
        controller.hideProgress()
        #expect(controller.canCheck && controller.shownProgress == nil && shown.last == .some(nil))
        let again = Task { try await controller.checkWithoutDialogs() }
        while !controller.isChecking { await Task.yield() }
        #expect(controller.shownProgress?.received == 1)
        release.finish()
        await automatic.value
        await asked.value
        #expect(try await again.value)
        #expect(host.requests.count == 2 && host.events.isEmpty)
        #expect(controller.readyUpdate?.manifest.build == 12 && controller.shownProgress == nil)
        #expect(shown.contains { $0?.phase == .verifying } && shown.last == .some(nil))
    }

    @Test func aFailureNobodyWaitsForStaysSilent() async throws {
        let host = try UpdateHost()
        let controller = host.controller()
        let (gate, release) = AsyncStream<Void>.makeStream()
        host.gate = gate
        host.signature = "rejected"
        let asked = Task { await controller.check(userInitiated: true) }
        while host.requests.count < 2 { await Task.yield() }
        controller.hideProgress()
        release.finish()
        await asked.value
        #expect(host.events.isEmpty && controller.readyUpdate == nil && controller.canCheck)
    }

    @Test func aBrokenConnectionGoesOnAsLongAsItGetsFurther() async throws {
        let host = try UpdateHost()
        host.length = 90
        let controller = host.controller()
        controller.attemptPauses = Array(repeating: .zero, count: 3)
        var phases: [UpdatePhase] = []
        controller.onProgress = { if let phase = $0?.phase, phases.last != phase { phases.append(phase) } }
        // Far more breaks than idle attempts allowed.
        host.breaks = Array(stride(from: 10, through: 90, by: 10))
        await controller.check(userInitiated: true)
        #expect(host.breaks.isEmpty && host.requests.count == 11)
        #expect(phases.first == .checking && phases.contains(.interrupted) && phases.last == .verifying)
        // The stub hands over three bytes, which is no package of ninety.
        #expect(host.events == ["failure"])

        host.requests = []
        host.breaks = [40, 40, 20, 40, 40, 40]
        await controller.check(userInitiated: true)
        #expect(host.breaks == [40, 40] && host.requests.count == 5)
        #expect(host.events == ["failure", "failure"])

        // A full disk is not a matter of trying again.
        host.requests = []
        host.breakError = CocoaError(.fileWriteOutOfSpace)
        await controller.check(userInitiated: true)
        #expect(host.breaks == [40] && host.requests.count == 2)
    }

    @Test func remainingTimeFollowsTheLastTenSeconds() {
        let start = ContinuousClock.now
        var rate = TransferRate()
        rate.add(0, at: start)
        rate.add(1_000_000, at: start + .seconds(1))
        #expect(rate.minutesLeft(until: 45_000_000) == nil)
        rate.add(2_000_000, at: start + .seconds(2))
        #expect(rate.minutesLeft(until: 45_000_000) == 1)
        // The fast start is forgotten: 100 KB/s, 42 MB to go.
        for second in 3...20 { rate.add(2_000_000 + Int64(second - 2) * 100_000, at: start + .seconds(second)) }
        #expect(rate.minutesLeft(until: 45_800_000) == 7)
        // Starting over is not a negative speed.
        rate.add(0, at: start + .seconds(21))
        #expect(rate.minutesLeft(until: 45_000_000) == nil)
        #expect(UpdateProgress.megabytes(12_340_000) == "12.3")
        #expect(UpdateProgress(received: 5, total: 20).fraction == 0.25 && UpdateProgress().fraction == 0)
    }
}
