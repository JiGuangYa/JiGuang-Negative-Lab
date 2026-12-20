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

    func download(_ url: URL, timeout: TimeInterval) async throws -> (URL, Int) {
        #expect(timeout == 60)
        requests.append(url)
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
        let controller = host.controller()
        controller.start()
        controller.start()
        #expect(UpdateController.initialDelay == .seconds(5))
        #expect(UpdateController.checkInterval == .seconds(14_400))
        #expect(host.events == ["clear"])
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
}
