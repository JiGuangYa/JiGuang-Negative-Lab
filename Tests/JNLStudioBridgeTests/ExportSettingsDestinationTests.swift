import Foundation
import JNLCore
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@MainActor
struct ExportSettingsDestinationTests {
    private let files = FileManager.default

    private func makeFolder(_ name: String, in session: Session) throws -> URL {
        let folder = session.root.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func choose(_ folder: URL, in session: Session) async throws {
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.archivalTIFF))
        var opened = false
        session.platform.choosePanel = { panel in
            guard case .exportFolder = panel else { return [] }
            opened = true
            return [folder]
        }
        try await session.send("command", ["type": "checkExport", "recipe": recipe, "chooseFolder": true,
                                           "folder": session.bridge.snapshot().exportDestinationFolder])
        try #require(opened)
        #expect(session.bridge.snapshot().exportSettingsFolder == folder.path)
    }

    private func expectLive(_ folder: URL, in session: Session) {
        #expect(session.bridge.store.exportDestinationFolder?.path == folder.path)
        #expect(session.bridge.snapshot().exportDestinationFolder == folder.path)
        #expect(session.platform.defaults.string(forKey: LibraryStore.exportFolderDefaultsKey) == folder.path)
    }

    @Test func browsingAndCancellingSettingsCannotRedirectAnActiveTether() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let live = try makeFolder("Live", in: session)
        let choice = try makeFolder("Choice", in: session)
        let camera = try makeFolder("Camera", in: session)
        store.exportDestinationFolder = live
        store.tetherInterval = .seconds(3600)
        store.beginTether(into: store.selectedRollID)
        await store.setTetherFolder(camera)?.value
        store.tetherDraft?.includesExisting = true
        store.setTetherAutoExport(true)
        store.startTether()
        defer { store.stopTether() }
        let id = try #require(store.tether?.id)
        try await choose(choice, in: session)
        expectLive(live, in: session)
        #expect(session.bridge.snapshot().tether?.destination == live.path && store.tetherAutoExports)
        let photo = camera.appendingPathComponent("F.png")
        try Data([1]).write(to: photo)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let shot = WatchedFile(url: photo, size: 1, modified: now)
        for time in [now, now + 1] { await store.pollTether([shot], at: time, for: id) }
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed && store.exportJobs.first?.rootFolder.path == live.path)
        #expect(try files.contentsOfDirectory(atPath: choice.path).isEmpty)
        try await session.send("command", ["type": "cancelExport", "settings": true])
        #expect(session.bridge.snapshot().exportSettingsFolder == nil)
        expectLive(live, in: session)
        try await session.send("command", ["type": "prepareExport"])
        #expect(session.bridge.snapshot().exportDestinationFolder == live.path)
    }

    @Test(arguments: [false, true])
    func settingsSaveChecksTheChosenDirectoryAndKeepsTheDraftForRetry(reselect: Bool) async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let live = try makeFolder("Live", in: session)
        let choice = try makeFolder("Choice", in: session)
        let detached = session.root.appendingPathComponent("Detached", isDirectory: true)
        store.exportDestinationFolder = live
        let before = store.exportRecipe
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.archivalTIFF))
        let save: [String: Any] = ["type": "export", "ids": [String](), "folder": choice.path, "recipe": recipe]
        try await choose(choice, in: session)
        expectLive(live, in: session)
        try files.moveItem(at: choice, to: detached)
        try files.createDirectory(at: choice, withIntermediateDirectories: false)
        let response = try await session.send("command", save)
        let error = response?["error"] as? [String: Any]
        let details = error?["details"] as? [[String: Any]]
        #expect(response?["ok"] as? Bool == false && details?.first?["key"] as? String == "studio.exportFolderChanged")
        #expect(session.bridge.snapshot().exportSettingsFolder == choice.path)
        expectLive(live, in: session)
        #expect(store.exportRecipe == before && store.exportJobs.isEmpty)
        if reselect {
            try await choose(choice, in: session)
            expectLive(live, in: session)
        } else {
            try files.removeItem(at: choice)
            try files.moveItem(at: detached, to: choice)
        }
        let retried = try await session.send("command", save)
        #expect(retried?["ok"] as? Bool == true)
        #expect(session.bridge.snapshot().exportSettingsFolder == nil)
        expectLive(choice, in: session)
        #expect(store.exportRecipe.format == .tiff && store.exportJobs.isEmpty)
        #expect(store.exportDestination?.directory == (try? ExportDirectory(choice)))
        try await session.send("command", ["type": "convert"])
        await store.awaitPreview()
        try await session.send("command", ["type": "prepareExport"])
        #expect(session.bridge.snapshot().exportDraftIDs?.count == 1)
        #expect(session.bridge.snapshot().exportDestinationFolder == choice.path)
    }
}
