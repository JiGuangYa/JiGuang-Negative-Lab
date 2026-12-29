import Foundation
import Testing
import JNLCore
@testable import JNLRender
import JNLStudio
@testable import JNLStudioBridge

private struct GradientDecoder: ScanDecoder {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        if url.lastPathComponent == "card.jpg" {
            let card = try PlainJPEG.decode(url)
            return DecodedScan(card, metadata: .init(pixelWidth: card.width, pixelHeight: card.height))
        }
        if url.lastPathComponent == "broken.tif" {
            throw StudioError(code: "decode", message: "broken.tif")
        }
        if url.lastPathComponent.hasPrefix("part-") { return try StitchBridgeTests.part(url) }
        if url.lastPathComponent.hasPrefix("strip-") {
            let width = url.lastPathComponent == "strip-4.png" ? 640 : 960
            let pixels = (0..<(width * 112)).map { i -> SIMD4<Float> in
                let ramp = Float(i / width) / 180
                let level: Float = (16..<144).contains(i % 160) ? 0.05 + ramp : 0.9
                return SIMD4(level, 0.7 * level, 0.3 * level, 1)
            }
            return DecodedScan(try LinearImage(width: width, height: 112, pixels: pixels),
                               metadata: .init(pixelWidth: width, pixelHeight: 112))
        }
        let pixels = (0..<6144).map { i -> SIMD4<Float> in
            let ramp = Float(i % 96) / 100
            return SIMD4(ramp, 0.7 * ramp, 0.3 * ramp, 1)
        }
        return DecodedScan(try LinearImage(width: 96, height: 64, pixels: pixels),
                           metadata: .init(pixelWidth: 96, pixelHeight: 64,
                                           sourceOrientation: url.lastPathComponent.hasPrefix("6") ? 6 : 8),
                           input: StudioGeometry.isRAW(url) ? .raw(lensCorrection: false, preview: true) : .scan)
    }
}

/// The headers of a JPEG around one plain byte per pixel, so a saved card can
/// be decoded again without a codec.
private enum PlainJPEG {
    static func encode(_ width: Int, _ height: Int, _ rgba: Data, _ quality: Double) -> Data {
        let size = [UInt8(height >> 8), UInt8(height & 255), UInt8(width >> 8), UInt8(width & 255)]
        let source = [UInt8](rgba)
        var file: [UInt8] = [0xff, 0xd8, 0xff, 0xc0, 0, 11, 8]
        file += size
        file += [1, 1, 0x11, 0, 0xff, 0xda, 0, 2]
        let gray = rgba.count == width * height
        for index in 0..<width * height { file.append(min(254, source[gray ? index : index * 4 + 1])) }
        file += [0xff, 0xd9]
        return Data(file)
    }

    static func decode(_ url: URL) throws -> LinearImage {
        let bytes = [UInt8](try Data(contentsOf: url))
        let frame = try #require(bytes.indices.first { bytes[$0] == 0xff && bytes[$0 + 1] == 0xc0 })
        let height = Int(bytes[frame + 5]) << 8 | Int(bytes[frame + 6]), width = Int(bytes[frame + 7]) << 8 | Int(bytes[frame + 8])
        return try LinearImage(width: width, height: height, pixels: bytes.dropLast(2).suffix(width * height).map {
            SIMD4(repeating: $0 < 128 ? 0 : 1)
        })
    }
}

@MainActor
final class Session {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var messages = [[String: Any]]()
    var frames = [Int]()
    var sizes = [String: [Int]]()
    lazy var platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: root.lastPathComponent)!,
        choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
    /// Set before the first message.
    var updater: UpdateController?
    lazy var bridge = StudioBridge(platform: platform, version: "1.2.3.42", updater: updater,
        makeEngine: { PortableEngine(decoder: GradientDecoder(), encoder: CompositeEncoder(jpeg: PlainJPEG.encode)) },
        post: { [weak self] data in self?.messages.append(try! JSONSerialization.jsonObject(with: data) as! [String: Any]) },
        pixels: { [weak self] p, frame in
            #expect(frame.data.count == frame.rowBytes * frame.height)
            self?.frames.append(p.revision)
            self?.sizes[p.purpose] = [frame.width, frame.height]
        })

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    @discardableResult
    func send(_ method: String, _ params: [String: Any] = [:], version: Int = 1, id: UUID = UUID()) async throws -> [String: Any]? {
        var params = params
        if method == "preview", let key = params["assetID"] as? String, params["renderRevision"] == nil {
            params["renderRevision"] = bridge.snapshot().renderRevisions[key]
        }
        let input: [String: Any] = ["v": version, "id": id.uuidString, "kind": "request", "method": "studio." + method, "params": params]
        await bridge.receive(try JSONSerialization.data(withJSONObject: input))
        return messages.first { $0["id"] as? String == id.uuidString }
    }

    func load() async throws -> UUID {
        try await send("state")
        let url = root.appendingPathComponent("Negative 01.png")
        try Data([1]).write(to: url)
        try await send("command", ["type": "import", "paths": [url.path]])
        return try #require(bridge.store.selectedAssetID)
    }

    func cleanup() {
        bridge.disconnect()
        _ = bridge.store.flushPendingSave()
        platform.defaults.removePersistentDomain(forName: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
struct BridgeTests {
    @Test func safetyCardCopiesToBothChosenFolders() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let camera = session.root.appendingPathComponent("Card/DCIM/100CAM")
        let extra = session.root.appendingPathComponent("Extra")
        for folder in [camera, extra] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let original = camera.appendingPathComponent("01.tif")
        try Data([9, 8]).write(to: original)
        var destinations = [session.root, extra]
        session.platform.choosePanel = { _ in [destinations.removeFirst()] }
        let importing = Task { @MainActor () -> Void in
            _ = try await session.send("command", ["type": "import", "paths": [original.path]])
        }
        for (index, key) in ["card.title", "card.confirm"].enumerated() {
            for _ in 0..<500 where session.messages.count(where: { $0["event"] as? String == "studio.prompt" }) == index {
                try await Task.sleep(for: .milliseconds(5))
            }
            let payload = try #require(session.messages.last { $0["event"] as? String == "studio.prompt" }?["payload"])
            let prompt = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
            #expect(prompt.title.first?.key == key)
            try await session.send("respond", ["id": prompt.id.uuidString, "text": "", "alternative": index == 1])
        }
        try await importing.value
        for folder in [session.root, extra] {
            #expect(try Data(contentsOf: folder.appendingPathComponent("100CAM/01.tif")) == Data([9, 8]))
        }
        #expect(session.bridge.store.activeRolls.count == 2)
    }

    @Test func safetyArchivePickerAndSchedule() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let root = session.root
        session.platform.choosePanel = { if case .safetyFolder = $0 { return [root] }; return [] }
        try await session.send("command", ["type": "archive", "action": "choose"])
        for _ in 0..<3000 where session.bridge.snapshot().archive.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.bridge.snapshot().archive.folder == root.path)
        #expect(session.bridge.snapshot().archive.last != nil)
        try await session.send("command", ["type": "archive", "action": "stop"])
        #expect(session.bridge.snapshot().archive.folder == nil)
    }

    @Test func safetyHistoryOpensOnlyForALiveRoll() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let id = try #require(store.selectedRollID)
        try await session.send("command", ["type": "rollHistory", "action": "open", "rollID": id.uuidString])
        #expect(session.bridge.snapshot().rollHistory?.rollID == id)
        try await session.send("command", ["type": "rollHistory", "action": "close"])
        #expect(session.bridge.snapshot().rollHistory == nil)
    }

    @Test func findOriginalsUsesTheFolderPicker() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        try FileManager.default.removeItem(at: #require(store.selectedAsset?.url))
        store.refreshSourceAvailability()
        var chosen = false
        session.platform.choosePanel = { if case .relink = $0 { chosen = true }; return [] }
        try await session.send("command", ["type": "findOriginals"])
        #expect(chosen && store.missingOriginalCount == 1)
    }

    @Test func handshakeAndErrors() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let response = try await session.send("hello")
        let hello = response?["result"] as? [String: Any]
        #expect(hello?["build"] as? Int == 42)
        let bad = try await session.send("hello", version: 2)
        #expect((bad?["error"] as? [String: Any])?["code"] as? String == "unsupported_version")
        let missing = try await session.send("unknown")
        #expect(missing?["ok"] as? Bool == false)
    }

    @Test func thePaletteFindsAndOpensPlaces() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        store.rolls.append(FilmRoll(name: "Kyoto spring"))
        let roll = store.rolls[1].id.uuidString
        let found = try #require(try await session.send("palette", ["text": "kyoto"])?["result"] as? [String: Any])
        let place = try #require((found["places"] as? [[String: Any]])?.first)
        #expect(place["target"] as? String == "roll" && place["id"] as? String == roll)
        try await session.send("command", ["type": "openPlace", "target": "roll", "id": roll])
        #expect(store.selectedRollID?.uuidString == roll)
        try await session.send("command", ["type": "preferences", "values": ["recentCommand": "edit.convert"]])
        let recent = try #require(try await session.send("palette", ["text": ""])?["result"] as? [String: Any])
        #expect(recent["recentCommands"] as? [String] == ["edit.convert"])
        #expect((recent["places"] as? [[String: Any]])?.count == 1)
    }

    @Test func deferredPromptCannotBeReplayed() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let id = try #require(session.bridge.store.selectedRollID)
        try await session.send("command", ["type": "roll", "id": id.uuidString, "action": "rename"])
        let event = try #require(session.messages.first { $0["event"] as? String == "studio.prompt" })
        let payload = try #require(event["payload"] as? [String: Any])
        let promptID = try #require(payload["id"] as? String)
        let prompt = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(prompt.title.first?.key == "studio.renameRoll")
        #expect(prompt.cancel.first?.key == "studio.cancel")
        #expect(prompt.initialText?.first?.key == "studio.literal")
        let name = "取消“%@” 01"
        try await session.send("respond", ["id": promptID, "text": name])
        session.bridge.publish()
        let eventData = try #require(session.messages.last { $0["event"] as? String == "studio.notice" }?["payload"])
        let notice = try JSONDecoder().decode(Notice.self, from: JSONSerialization.data(withJSONObject: eventData))
        #expect(notice.message.first?.key == "studio.renamed")
        #expect(notice.message.first?.arguments == [name])
        let replay = try await session.send("respond", ["id": promptID, "text": "Day"])
        #expect(replay?["ok"] as? Bool == false)
        #expect(session.bridge.store.selectedRoll?.name == name)
    }

    @Test func aRemovedRollIsRestoredFromTheTrashOrByImportingItAgain() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge, store = bridge.store
        let roll = try #require(store.selectedRoll), file = try #require(store.selectedAsset?.url)
        func answer(_ values: [String: Any]) async throws -> Prompt {
            let payload = try #require(session.messages.last { $0["event"] as? String == "studio.prompt" }?["payload"] as? [String: Any])
            let prompt = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
            try await session.send("respond", values.merging(["id": prompt.id.uuidString]) { $1 })
            return prompt
        }
        try await session.send("command", ["type": "roll", "id": roll.id.uuidString, "action": "remove"])
        #expect(try await answer(["text": ""]).alternative == nil)
        bridge.publish()
        let notice = try #require(session.messages.last { $0["event"] as? String == "studio.notice" }?["payload"] as? [String: Any])
        #expect(notice["action"] as? String == "undo" && bridge.snapshot().rolls.first?.removedAt != nil)
        #expect(try await session.send("command", ["type": "roll", "id": roll.id.uuidString, "action": "rename"])?["ok"] as? Bool == false)
        await store.selectSection(.trash)
        #expect(bridge.snapshot().enabledCommands?.contains("restoreRoll") == true)
        try await session.send("command", ["type": "restoreRoll"])
        #expect(store.activeRolls.map(\.id) == [roll.id] && store.trashCount == 0)

        try await session.send("command", ["type": "roll", "id": roll.id.uuidString, "action": "remove"])
        _ = try await answer(["text": ""])
        let importing = Task { @MainActor () -> Void in _ = try await session.send("command", ["type": "import", "paths": [file.path]]) }
        let asked = session.messages.count { $0["event"] as? String == "studio.prompt" }
        for _ in 0..<400 where session.messages.count(where: { $0["event"] as? String == "studio.prompt" }) == asked {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try await answer(["alternative": true]).alternative?.first?.key == "studio.restoreDuplicates")
        try await importing.value
        #expect(store.activeRolls.map(\.id) == [roll.id] && store.rolls.count == 1 && store.trashCount == 0)
    }

    @Test func importProgressCancelAndConversionCrossTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge, store = bridge.store
        func events(_ name: String) -> [[String: Any]] {
            session.messages.filter { $0["event"] as? String == name }.compactMap { $0["payload"] as? [String: Any] }
        }
        #expect(bridge.snapshot().maskHint == true && bridge.snapshot().preferences.convertsImports == false)
        store.onImportProgress?(ImportProgress(completed: 1, total: 3, filename: "a.png"))
        #expect((events("studio.importing").last?["progress"] as? [String: Any])?["filename"] as? String == "a.png")
        store.onImportProgress?(nil)
        #expect(events("studio.importing").last?.isEmpty == true)

        var paths = [String]()
        for name in ["a", "b"] {
            let folder = session.root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("scan \(name)".utf8).write(to: folder.appendingPathComponent("1.png"))
            paths.append(folder.path)
        }
        /// Starts the import and waits for its question about the folders.
        func ask() async throws -> (Task<Void, any Error>, String) {
            let asked = events("studio.prompt").count
            let running = Task { @MainActor () -> Void in _ = try await session.send("command", ["type": "import", "paths": paths]) }
            for _ in 0..<400 where events("studio.prompt").count == asked { try await Task.sleep(for: .milliseconds(5)) }
            return (running, try #require(events("studio.prompt").last?["id"] as? String))
        }
        let (cancelled, first) = try await ask()
        #expect(bridge.snapshot().enabledCommands?.contains("cancelImport") == true)
        #expect(bridge.snapshot().enabledCommands?.contains("importPhotos") == false && bridge.snapshot().restartBlocked == true)
        try await session.send("command", ["type": "cancelImport"])
        try await session.send("respond", ["id": first, "text": ""])
        try await cancelled.value
        #expect(store.rolls.count == 1 && !store.isImporting)

        try await session.send("command", ["type": "preferences", "values": ["convertsImports": true]])
        #expect(bridge.snapshot().preferences.convertsImports == true)
        try await session.send("command", ["type": "preferences", "values": ["convertsImports": false]])
        let (running, second) = try await ask()
        try await session.send("respond", ["id": second, "text": ""])
        try await running.value
        #expect(store.rolls.map(\.name).suffix(2) == ["a", "b"] && bridge.snapshot().maskHint == nil)
        bridge.publish()
        #expect(events("studio.notice").last?["action"] as? String == "convertAll")
        try await session.send("command", ["type": "queue", "action": "follow"])
        for _ in 0..<1000 where store.isBatchRunning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.rolls[1].assets[0].isConverted && store.rolls[2].assets[0].isConverted && !store.rolls[0].assets[0].isConverted)
    }

    @Test func failedPreviewAndThumbnailShareOneAlertUntilSelectionChanges() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let url = session.root.appendingPathComponent("broken.tif")
        try Data([0]).write(to: url) // The working scan imported next has different content.
        try await session.send("command", ["type": "import", "paths": [url.path]])
        let id = try #require(session.bridge.store.selectedAssetID)
        await session.bridge.store.awaitPreview()
        session.bridge.publish()
        for purpose in ["preview", "thumb"] {
            let rpc = UUID()
            try await session.send("preview", ["assetID": id.uuidString, "purpose": purpose, "revision": 1,
                                               "maxDimension": 96, "original": false], id: rpc)
            func response() -> [String: Any]? {
                session.messages.first { $0["id"] as? String == rpc.uuidString }
            }
            for _ in 0..<100 where response() == nil { try await Task.sleep(for: .milliseconds(10)) }
            let error = try #require(response()?["error"] as? [String: Any])
            #expect(error["code"] as? String == "preview_reported")
        }
        #expect(session.messages.filter { $0["event"] as? String == "studio.error" }.count == 1)
        _ = try await session.load()
        await session.bridge.store.awaitPreview()
        #expect(session.bridge.store.reportedPreviewFailure == nil)
        #expect(session.bridge.store.previewImage != nil)
    }

    @Test func invalidDetailDoesNotConsumeRevision() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load().uuidString
        var params: [String: Any] = ["assetID": id, "purpose": "detail", "revision": 7,
                                     "maxDimension": 96, "original": false]
        params["region"] = ["x": -0.2, "y": 0, "width": 1, "height": 1]
        let invalid = try await session.send("preview", params)
        #expect((invalid?["error"] as? [String: Any])?["code"] as? String == "invalid_params")
        params["region"] = ["x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5]
        try await session.send("preview", params)
        for _ in 0..<200 where session.frames.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.frames == [7])
        let stale = try await session.send("preview", params)
        #expect(stale?["ok"] as? Bool == false)
    }

    @Test func exportSheetPreviewsTheGalleryMargin() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        func request(_ purpose: String, _ frame: [String: Any]?) async throws {
            var params: [String: Any] = ["assetID": id.uuidString, "purpose": purpose, "revision": 1,
                                         "maxDimension": 640, "original": false]
            params["frame"] = frame
            let rpc = UUID()
            try await session.send("preview", params, id: rpc)
            for _ in 0..<400 where !session.messages.contains(where: { $0["id"] as? String == rpc.uuidString }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let reply = try #require(session.messages.first { $0["id"] as? String == rpc.uuidString })
            #expect(reply["ok"] as? Bool == true)
        }
        try await request("exportPicture", nil)
        try await request("exportFrame", ["matte": "white", "shape": "square", "margin": 0.1, "caption": ["number"]])
        let picture = try #require(session.sizes["exportPicture"]), sheet = try #require(session.sizes["exportFrame"])
        #expect(sheet[0] == sheet[1] && sheet[0] > picture[0] && sheet[1] > picture[1])
    }

    @Test func contactSheetsArePreviewedAndPrinted() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        try await session.send("command", ["type": "contactSheet", "action": "open"])
        let sheet = try #require(session.bridge.snapshot().contactSheet)
        #expect(sheet.count == 1 && sheet.printed == nil && sheet.files.isEmpty)
        let recipe: [String: Any] = ["layout": "medium", "size": "a4", "paper": "white", "format": "tiff",
                                     "pixelsPerInch": 300, "showsFilm": true, "annotations": ["number"]]
        let rpc = UUID()
        try await session.send("preview", ["assetID": id.uuidString, "purpose": "contactSheet", "revision": 1, "maxDimension": 594,
                                           "original": false, "contactSheet": recipe, "page": 0], id: rpc)
        for _ in 0..<400 where !session.messages.contains(where: { $0["id"] as? String == rpc.uuidString }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(session.sizes["contactSheet"] == [420, 594])
        let file = session.root.appendingPathComponent("roll.tif")
        var asked = [String]()
        session.platform.choosePanel = { panel in
            asked.append(panel.webPicker.kind + " " + panel.webPicker.name)
            return [file]
        }
        try await session.send("command", ["type": "contactSheet", "action": "print", "recipe": recipe])
        for _ in 0..<2000 where session.bridge.store.contactSheet?.files.isEmpty != false {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(asked.first?.hasPrefix("saveSheet ") == true && asked.first?.hasSuffix(".tif") == true)
        #expect(session.bridge.snapshot().contactSheet?.files == [file.path])
        #expect(try Data(contentsOf: file).count > 2480 * 3508 * 3)
        try await session.send("command", ["type": "contactSheet", "action": "close"])
        #expect(session.bridge.snapshot().contactSheet == nil && session.bridge.snapshot().contactSheetRecipe.layout == .medium)
    }

    @Test func theWhiteOfAnotherRollNeedsOne() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        #expect(try await session.send("command", ["type": "whiteSource", "action": "open"])?["ok"] as? Bool == false)
        store.mutateSelectedAsset { $0.isConverted = true }
        try await session.send("command", ["type": "whiteSource", "action": "open"])
        for _ in 0..<800 where session.bridge.snapshot().whiteSource?.isSearching != false { try await Task.sleep(for: .milliseconds(5)) }
        let state = try #require(session.bridge.snapshot().whiteSource)
        #expect(state.choices.isEmpty && state.selected == nil && state.current == nil && !state.summary.isEmpty)
        #expect(try await session.send("command", ["type": "whiteSource", "action": "choose"])?["ok"] as? Bool == false)
        for action in ["apply", "remove"] { try await session.send("command", ["type": "whiteSource", "action": action]) }
        #expect(store.rolls[0].borrowedWhite == nil && store.whiteSource != nil)
        try await session.send("command", ["type": "whiteSource", "action": "close"])
        #expect(session.bridge.snapshot().whiteSource == nil)
    }

    @Test func rollsAreComparedFrameByFrame() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        try await session.send("command", ["type": "consistency", "action": "open"])
        for _ in 0..<800 where session.bridge.snapshot().consistency?.pending != 0 { try await Task.sleep(for: .milliseconds(5)) }
        let state = try #require(session.bridge.snapshot().consistency)
        #expect(state.report.frames.map(\.id) == [id] && state.current == id && state.report.measuredCount == 0)
        #expect(state.notes.map { $0.map(\.key) } == [["consistency.tooFew"]])
        #expect(!state.range.isOn && state.range.refusal?.map(\.key) == ["studio.sharedRangeFew"])
        for action in ["range", "ownRange"] { try await session.send("command", ["type": "consistency", "action": action]) }
        #expect(session.bridge.store.rolls[0].sharedRange == nil)
        try await session.send("command", ["type": "consistency", "action": "select", "id": id.uuidString])
        #expect(session.bridge.store.selectedAssetIDs == [id])
        try await session.send("command", ["type": "consistency", "action": "outliers", "issue": "warm"])
        #expect(session.bridge.store.selectedAssetIDs == [id])
        try await session.send("command", ["type": "consistency", "action": "close"])
        #expect(session.bridge.snapshot().consistency == nil)
    }

    @Test func theFrameLogIsFilledThroughTheStore() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        try await session.send("command", ["type": "frameLog", "action": "set", "field": "aperture", "text": "2,8"])
        try await session.send("command", ["type": "frameLog", "action": "set", "field": "shutter", "text": "1/60 s"])
        #expect(session.bridge.snapshot().record?.values == ["", "", "f/2.8", "1/60", "", "", ""])
        #expect(session.bridge.snapshot().record?.exposureValue == nil && session.bridge.snapshot().frameLog == nil)

        try await session.send("command", ["type": "frameLog", "action": "open"])
        try await session.send("command", ["type": "frameLog", "action": "number", "numbering": ["start": 24, "isDescending": true]])
        try await session.send("command", ["type": "frameLog", "action": "set", "id": id.uuidString, "field": "place", "text": "鸭川"])
        try await session.send("command", ["type": "frameLog", "action": "fill", "id": id.uuidString, "field": "place"])
        var log = try #require(session.bridge.snapshot().frameLog)
        #expect(log.rows.map(\.id) == [id] && log.rows[0].position == 1 && log.rows[0].filename == "Negative 01.png")
        #expect(log.rows[0].values == ["24", "", "f/2.8", "1/60", "", "鸭川", ""])
        #expect(log.numbering == FrameNumbering(start: 24, isDescending: true) && log.notice?.map(\.key) == ["record.saved"])
        try await session.send("command", ["type": "frameLog", "action": "set", "id": id.uuidString, "field": "date", "text": "soon"])
        log = try #require(session.bridge.snapshot().frameLog)
        #expect(log.isWarning && log.notice?.first?.arguments.first == "soon" && log.notice?.first?.argumentKeys == ["1": "record.date"])
        try await session.send("command", ["type": "frameLog", "action": "fillDates", "text": "2008-01-02"])
        #expect(session.bridge.snapshot().frameLog?.rows.first?.values[1] == "2008-01-02")
        #expect(try await session.send("command", ["type": "frameLog", "action": "set", "text": "x"])?["ok"] as? Bool == false)
        try await session.send("command", ["type": "frameLog", "action": "close"])
        #expect(session.bridge.snapshot().frameLog == nil)
    }

    @Test func photosMoveToAnotherRollThroughTheStore() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        try await session.send("command", ["type": "movePhotos", "action": "open"])
        let draft = try #require(session.bridge.snapshot().moveDraft)
        #expect(draft.count == 1 && draft.rollID == nil && !draft.isSplit)
        #expect(try await session.send("command", ["type": "movePhotos", "action": "apply", "rollID": UUID().uuidString])?["ok"] as? Bool == false)
        #expect(store.rolls.count == 1)
        try await session.send("command", ["type": "movePhotos", "action": "apply", "name": "Night"])
        #expect(session.bridge.snapshot().moveDraft == nil)
        #expect(store.rolls.last?.name == "Night" && store.rolls.last?.assets.map(\.id) == [id])
        // The only photo of a roll cannot be split from itself.
        #expect(try await session.send("command", ["type": "movePhotos", "action": "split"])?["ok"] as? Bool == false)
    }

    @Test func aFilmOfOnesOwnIsSetFromTheRollMenu() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let roll = store.rolls[0].id.uuidString
        try await session.send("command", ["type": "filmStock", "action": "open", "rollID": roll])
        #expect(session.bridge.snapshot().stockDraft?.rollName == store.rolls[0].name)
        try await session.send("command", ["type": "filmStock", "action": "apply", "name": "Lucky SHD 400", "family": "blackAndWhiteNegative"])
        #expect(store.rolls[0].filmStock == "Lucky SHD 400" && session.bridge.snapshot().stockDraft == nil)
        let first = session.bridge.snapshot().filmStocks.first
        #expect(first?.name == "Lucky SHD 400" && first?.family == .blackAndWhiteNegative && first?.isBuiltIn == false)
        try await session.send("command", ["type": "roll", "id": roll, "action": "stock", "value": "Kodak Gold 200"])
        #expect(store.rolls[0].filmStock == "Kodak Gold 200")
        #expect(try await session.send("command", ["type": "roll", "id": roll, "action": "stock", "value": "Nobody Knows"])?["ok"] as? Bool == false)
    }

    @Test func smartAlbumsAreEditedThroughTheStore() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        try await session.send("command", ["type": "mark", "value": ["rating": 5]])
        try await session.send("command", ["type": "album", "action": "new"])
        var draft = try #require(session.bridge.snapshot().albumDraft)
        #expect(draft.isNew && draft.count == 1 && draft.canSave && draft.album.rules.map(\.field) == [.rating])
        let rule = draft.album.rules[0].id.uuidString
        func change(_ field: String, _ value: String) async throws {
            let rules: [[String: Any]] = [["id": rule, "field": field, "comparison": "contains", "value": value]]
            let album: [String: Any] = ["id": draft.album.id.uuidString, "name": "", "matchesAll": true, "rules": rules]
            try await session.send("command", ["type": "album", "action": "change", "album": album])
        }
        // The value of another kind of rule does not carry over.
        try await change("filename", "4")
        draft = try #require(session.bridge.snapshot().albumDraft)
        #expect(!draft.canSave && draft.album.rules[0].value.isEmpty && draft.suggestions == ["filename": []])
        try await change("filename", "negative")
        #expect(session.bridge.snapshot().albumDraft?.count == 1)
        try await session.send("command", ["type": "album", "action": "save", "name": "Negatives"])
        var state = session.bridge.snapshot()
        let album = try #require(state.smartAlbums.first)
        #expect(state.albumDraft == nil && album.name == "Negatives" && state.selectedAlbumID == album.id)
        #expect(state.selectedSection == .smartAlbum && state.filteredAssets == [id] && state.counts[album.id.uuidString] == 1)
        try await session.send("command", ["type": "browse", "values": ["selectedSection": "allPhotos"]])
        try await session.send("command", ["type": "browse", "values": ["selectedSection": "smartAlbum", "selectedAlbumID": album.id.uuidString]])
        #expect(session.bridge.snapshot().selectedSection == .smartAlbum)
        try await session.send("command", ["type": "album", "action": "edit", "id": album.id.uuidString])
        #expect(session.bridge.snapshot().albumDraft?.isNew == false)
        try await session.send("command", ["type": "album", "action": "cancel"])
        state = session.bridge.snapshot()
        #expect(state.albumDraft == nil && state.smartAlbums == [album])
    }

    @Test func theYearbookOpensAndLeadsToAnAlbum() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        try await session.send("command", ["type": "mark", "value": ["rating": 5]])
        try await session.send("command", ["type": "yearbook", "action": "open"])
        let book = try #require(session.bridge.snapshot().yearbook)
        #expect(book.photos == 1 && book.keepers == 1 && book.isMonthly && book.year == nil)
        try await session.send("command", ["type": "yearbook", "action": "open", "year": book.years[0]])
        #expect(session.bridge.snapshot().yearbook?.year == book.years[0])
        #expect(try await session.send("command", ["type": "yearbook", "action": "album"])?["ok"] as? Bool == false)
        try await session.send("command", ["type": "yearbook", "action": "album", "kind": "rating", "label": "5"])
        let state = session.bridge.snapshot()
        #expect(state.yearbook == nil && state.albumDraft?.count == 1)
        try await session.send("command", ["type": "yearbook", "action": "open"])
        try await session.send("command", ["type": "yearbook", "action": "close"])
        #expect(session.bridge.snapshot().yearbook == nil)
    }

    @Test func theRollsOfTheSidebarAreFilteredAndGrouped() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        // One roll has nothing to sort.
        #expect(try await session.send("command", ["type": "rollList", "action": "group", "grouping": "stock"])?["ok"] as? Bool == false)
        var other = FilmRoll(name: "Harbour", filmStock: "HP5 Plus")
        other.assets = []
        store.rolls.append(other)
        let first = try #require(store.activeRolls.first)
        try await session.send("command", ["type": "rollList", "action": "group", "grouping": "stock"])
        try await session.send("command", ["type": "rollList", "action": "filter", "value": "harb"])
        var list = session.bridge.snapshot().rollList
        #expect(list.grouping == .stock && list.filter == "harb" && list.groups.map(\.title) == ["HP5 Plus"])
        #expect(list.groups[0].rolls == [other.id] && list.other == first.id)
        try await session.send("command", ["type": "rollList", "action": "filter"])
        try await session.send("command", ["type": "rollList", "action": "toggle", "value": "stock.hp5 plus"])
        list = session.bridge.snapshot().rollList
        #expect(list.other == nil && list.groups.first { $0.title == "HP5 Plus" }?.isFolded == true)
    }

    /// The web UI opens a panel when its value appears. While the engine is
    /// busy, closing and opening arrive together, and a panel that was never
    /// seen closed would not come back.
    @Test func aPanelThatOpensAgainAtOnceIsSeenClosedInBetween() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge
        bridge.stateDebounce = .seconds(60)
        for (panel, extra) in [("yearbook", [:]), ("contactSheet", [:]), ("frameLog", [:])] as [(String, [String: Any])] {
            func send(_ action: String) async throws {
                let answer = try await session.send("command", ["type": panel, "action": action].merging(extra) { $1 })
                #expect(answer?["ok"] as? Bool == true, "\(panel) \(action)")
            }
            try await send("open")
            bridge.publish()
            session.messages.removeAll()
            try await send("close")
            try await send("open")
            bridge.publish()
            let seen = session.messages.filter { ["studio.state", "studio.delta"].contains($0["event"] as? String) }.map { message in
                let payload = message["payload"] as? [String: Any]
                return (payload?["state"] as? [String: Any] ?? payload)?[panel] != nil
            }
            #expect(seen == [false, true], "\(panel) \(seen)")
            try await send("close")
            bridge.publish()
        }
    }

    @Test func theLightboxIsDrivenThroughTheStore() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        try await session.send("command", ["type": "lightbox", "action": "open"])
        try await session.send("command", ["type": "lightbox", "action": "open"])
        let state = try #require(session.bridge.snapshot().lightbox)
        #expect(state.position == 1 && state.count == 1 && !state.isPlaying && state.details.count == 1)
        // One photo makes no slideshow.
        #expect(try await session.send("command", ["type": "lightbox", "action": "play"])?["ok"] as? Bool == false)
        try await session.send("command", ["type": "mark", "value": ["rating": 4, "isFavorite": true], "advance": true])
        let mark = try #require(session.bridge.snapshot().lightbox?.mark)
        #expect(mark.number == 1 && mark.filename == "Negative 01.png" && mark.rating == 4 && mark.isFavorite)
        func settings(_ scale: Int) -> [String: Any] {
            ["type": "lightbox", "action": "settings",
             "settings": ["backdrop": "gray", "showsDetails": false, "interval": 8, "loops": true, "loupeScale": scale]]
        }
        #expect(try await session.send("command", settings(3))?["ok"] as? Bool == false)
        try await session.send("command", settings(2))
        #expect(session.bridge.snapshot().lightboxSettings.backdrop == .gray && store.lightboxSettings.loupeScale == 2)

        // The picture, its thumbnail to begin with and the part under the loupe.
        func pixels(_ purpose: String, _ extra: [String: Any]) async throws -> [Int]? {
            let rpc = UUID()
            var params: [String: Any] = ["assetID": id.uuidString, "purpose": purpose, "revision": 1, "maxDimension": 64,
                                         "original": false, "reference": "current"]
            params.merge(extra) { $1 }
            try await session.send("preview", params, id: rpc)
            for _ in 0..<800 where !session.messages.contains(where: { $0["id"] as? String == rpc.uuidString }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            return session.sizes[purpose]
        }
        #expect(try await pixels("lightbox", [:]) != nil)
        for _ in 0..<800 where store.thumbnails[id] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await pixels("lightboxDraft", ["draft": true]) != nil)
        #expect(try await pixels("lightboxLoupe", ["region": ["x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5]]) != nil)
        try await session.send("command", ["type": "lightbox", "action": "close"])
        #expect(session.bridge.snapshot().lightbox == nil)
    }

    @Test func aDelayedLightboxComparisonBelongsToOneVisit() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let photos = try ["A.png", "B.png"].map { name in
            let url = session.root.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url.path
        }
        try await session.send("command", ["type": "import", "paths": photos])
        let store = session.bridge.store
        await store.awaitPreview()
        func send(_ action: String, _ view: UUID? = nil) async throws {
            var request = ["type": "lightbox", "action": action]
            request["id"] = view?.uuidString
            let reply = try await session.send("command", request)
            #expect(reply?["ok"] as? Bool == true)
        }
        try await send("open")
        let opened = try #require(session.bridge.snapshot().lightbox?.viewID)
        let first = try #require(store.selectedAssetID)
        try await send("compare", opened)
        #expect(store.lightbox?.showsOriginal == true)
        try await send("compare", opened)
        #expect(store.lightbox?.showsOriginal == false)

        // The button can put the photo back before the key goes up.
        try await send("compare", opened)
        try await send("compare")
        try await send("compare", opened)
        #expect(store.lightbox?.showsOriginal == false)
        let visit = try #require(session.bridge.snapshot().lightbox?.viewID)
        #expect(visit != opened)

        try await send("next")
        #expect(store.selectedAssetID != first)
        try await send("compare", visit)
        #expect(store.lightbox?.showsOriginal == false)
        try await send("previous")
        #expect(store.selectedAssetID == first)
        let returned = try #require(session.bridge.snapshot().lightbox?.viewID)
        #expect(returned != visit)
        try await send("compare", visit)
        #expect(store.lightbox?.showsOriginal == false)
        try await send("close")
        try await send("compare", returned)
        #expect(store.lightbox == nil && !store.isShowingOriginal)
        try await send("open")
        try await send("compare", returned)
        #expect(store.lightbox?.showsOriginal == false)
        try await send("close")
        await store.awaitPreview()
    }

    @Test func recipesTravelAsLinksAndCards() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset {
            $0.isConverted = true
            $0.adjustments.exposure = 0.5
        }
        try await session.send("command", ["type": "recipe", "action": "share"])
        try await session.send("command", ["type": "recipe", "action": "edit", "name": "清晨", "note": "逆光"])
        let state = try #require(session.bridge.snapshot().recipe)
        #expect(state.mode == .share && state.name == "清晨" && state.link?.hasPrefix("jnl-recipe:v1:") == true)
        #expect(state.values.contains { $0.title.first?.key == "inspector.exposure" && $0.value.first?.arguments == ["+0.50"] })
        func picture(_ name: String, revision: Int = 1) async throws -> [Int] {
            let rpc = UUID()
            try await session.send("preview", ["assetID": id.uuidString, "purpose": "recipe." + name, "revision": revision,
                                               "maxDimension": 480, "original": false, "recipe": name], id: rpc)
            for _ in 0..<800 where !session.messages.contains(where: { $0["id"] as? String == rpc.uuidString }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            return try #require(session.sizes["recipe." + name])
        }
        let card = try await picture("card")
        #expect(card.max() == 480)
        let file = session.root.appendingPathComponent("card.jpg")
        var asked = [String]()
        session.platform.choosePanel = { panel in
            asked.append(panel.webPicker.kind)
            return [file]
        }
        try await session.send("command", ["type": "recipe", "action": "save"])
        for _ in 0..<2000 where store.recipe?.file == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.bridge.snapshot().recipe?.file == file.path)
        // As a chat delivers it: the comment is gone, the code is still there.
        let bytes = try Data(contentsOf: file)
        let marker = try #require(bytes.range(of: Data("jnl-recipe:".utf8)))
        var stripped = bytes
        stripped.replaceSubrange(marker, with: Data(repeating: 0x20, count: marker.count))
        try stripped.write(to: file)
        try await session.send("command", ["type": "recipe", "action": "close"])
        #expect(session.bridge.snapshot().recipe == nil)

        try await session.send("command", ["type": "recipe", "action": "open"])
        try await session.send("command", ["type": "recipe", "action": "read", "text": "?"])
        #expect(session.bridge.snapshot().recipe?.failure?.first?.key == "studio.recipeNotFound")
        try await session.send("command", ["type": "recipe", "action": "choose"])
        for _ in 0..<2000 where store.recipe?.isBusy != false { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asked == ["saveCard", "recipe"])
        #expect(session.bridge.snapshot().recipe?.name == "清晨" && session.bridge.snapshot().recipe?.isRead == true)
        #expect(try await picture("before") == picture("after"))
        try await session.send("command", ["type": "recipe", "action": "preset"])
        try await session.send("command", ["type": "recipe", "action": "apply"])
        #expect(session.bridge.snapshot().recipe == nil && store.customDevelopmentPresets.map(\.name) == ["清晨"])
    }

    @Test func noUpdaterDisablesChecks() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        #expect(session.bridge.snapshot().enabledCommands?.contains("checkUpdates") == false)
        for command in ["checkUpdates", "restartUpdate"] {
            let result = try await session.send("command", ["type": command])
            #expect((result?["error"] as? [String: Any])?["code"] as? String == "not_available")
        }
    }

    @Test func healingUsesStudioMovementAndReviewRules() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load().uuidString
        let store = session.bridge.store
        await store.awaitPreview()
        let manual = HealSpot(points: [.center], source: .init(x: 0.625, y: 0.5))
        let pending = HealSpot(points: [.center], origin: .automatic, isEnabled: false)
        let reviewed = HealSpot(points: [.center], origin: .automatic, isEnabled: false, isPendingReview: false)
        store.mutateSelectedAsset { $0.adjustments.healSpots = [manual, pending, reviewed] }
        #expect(session.bridge.snapshot().healProposals == [pending.id])
        try await session.send("command", [
            "type": "heal", "assetID": id, "id": manual.id.uuidString,
            "action": "properties", "values": ["opacity": 0.8]
        ])
        let move = try await session.send("command", [
            "type": "heal", "assetID": id, "id": manual.id.uuidString, "action": "move",
            "point": ["x": 0.99, "y": 0.75]
        ])
        #expect(move?["ok"] as? Bool == true)
        let moved = try #require(store.selectedAsset?.adjustments.healSpots?.first)
        #expect(moved.opacity == 0.8)
        #expect(moved.anchor.x == 0.875 && moved.source.x == 1 && moved.source.y == 0.75)
        try await session.send("command", ["type": "heal", "assetID": id, "action": "discard"])
        #expect(store.selectedAsset?.adjustments.healSpots == [moved, reviewed])
        try await session.send("command", ["type": "undo"])
        try await session.send("command", ["type": "heal", "assetID": id, "action": "accept"])
        #expect(store.selectedAsset?.adjustments.healSpots?.map(\.isEnabled) == [true, true, false])
        try await session.send("command", ["type": "heal", "assetID": id, "action": "removeDetected"])
        #expect(store.selectedAsset?.adjustments.healSpots == [moved])
        let stale = try await session.send("command", [
            "type": "heal", "assetID": id, "action": "remove", "id": reviewed.id.uuidString
        ])
        #expect(stale?["ok"] as? Bool == false)
        #expect(store.selectedAsset?.adjustments.healSpots == [moved])
    }

    @Test func settledPreviewDoesNotWaitForStateOrEditTimers() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let bridge = session.bridge
        // Simulate both timers being overdue on Windows. Neither deadline
        // can deliver a revision or start the render during this test.
        bridge.stateDebounce = .seconds(60)
        bridge.store.previewDebounce = .seconds(60)
        let id = try await session.load().uuidString
        await bridge.store.awaitPreview()
        let initial = try await session.send("state")
        let state = try #require(initial?["result"] as? [String: Any])
        let previous = try #require((state["renderRevisions"] as? [String: Int])?[id])
        defer { bridge.store.invalidatePreviewRendering() }

        func request(_ revision: Int, _ render: Int, draft: Bool = false) async throws -> [String: Any] {
            let rpc = UUID()
            try await session.send("preview", [
                "assetID": id, "purpose": "preview", "revision": revision, "renderRevision": render,
                "original": false, "draft": draft, "maxDimension": draft ? 320 : 1800
            ], id: rpc)
            for _ in 0..<200 {
                if let response = session.messages.first(where: { $0["id"] as? String == rpc.uuidString }) {
                    return response
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw StudioError(code: "timeout", message: "Preview was left waiting for a timer")
        }

        let group = UUID().uuidString
        for exposure in [0.25, 0.5] {
            try await session.send("command", ["type": "adjust", "id": id, "group": group, "values": ["exposure": exposure]])
        }
        let draft = try await request(1, previous, draft: true)
        #expect(draft["ok"] as? Bool == true)
        let asset = try #require(bridge.store.selectedAsset)
        #expect(!bridge.store.previewIsCurrent(for: asset))

        // Pointer release can precede publication. Reject the stale frame,
        // but supply the revision needed for the canvas's next request.
        let stale = try await request(2, previous)
        #expect((stale["error"] as? [String: Any])?["code"] as? String == "cancelled")
        let delta = try #require(session.messages.last { $0["event"] as? String == "studio.delta" })
        let payload = try #require(delta["payload"] as? [String: Any])
        let update = try #require(payload["state"] as? [String: Any])
        let current = try #require((update["renderRevisions"] as? [String: Int])?[id])
        #expect(current != previous)
        let full = try await request(3, current)
        #expect(full["ok"] as? Bool == true)
        #expect(session.frames == [1, 3])
        #expect(bridge.store.previewIsCurrent(for: asset))
        #expect(bridge.store.thumbnailIsCurrent(for: asset))
        let image = try #require(bridge.store.previewImage)
        let duplicate = try await request(4, current)
        #expect(duplicate["ok"] as? Bool == true)
        #expect(bridge.store.previewImage === image)
    }

    @Test func latestWinsAndCoalescedUndo() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load().uuidString
        let group = UUID().uuidString
        let store = session.bridge.store
        let before = store.selectedAsset?.adjustments.exposure
        for revision in 1...5 {
            try await session.send("command", ["type": "adjust", "id": id, "group": group, "values": ["exposure": Double(revision)/10]])
            try await session.send("preview", ["assetID": id, "purpose": "preview", "revision": revision,
                                               "maxDimension": 1800, "original": false])
        }
        for _ in 0..<200 where session.frames.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.frames == [5])
        #expect(store.selectedAsset?.adjustments.exposure == 0.5)
        try await session.send("command", ["type": "undo"])
        #expect(store.selectedAsset?.adjustments.exposure == before)
        try await session.send("command", ["type": "redo"])
        #expect(store.selectedAsset?.adjustments.exposure == 0.5)
    }
}

private struct CameraFixture: ScanHeaderReader, ScanExporter {
    func metadata(for url: URL) throws -> ImageMetadata {
        .init(pixelWidth: 96, pixelHeight: 64, camera: "Header", sourceOrientation: 6)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        #expect(orientation == .sensor)
        let scan = try GradientDecoder().decode(url, orientation: orientation, maxDimension: maxDimension)
        return try DecodedScan(scan.image, metadata: metadata(for: url), input: .raw(lensCorrection: false, preview: true))
    }

    func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                metadata: ExportMetadata?, sourceURL: URL) throws -> Bool {
        guard case .raw(false, false) = request.healInput else { throw RenderError.invalidSettings }
        #expect(request.rawSourceOrientation == .sensor && request.rawOrientationFlag == 6)
        #expect(request.nativePixelWidth == 64 && request.nativePixelHeight == 96)
        try Data(sourceURL.lastPathComponent.utf8).write(to: file)
        return true
    }
}

extension BridgeTests {
    @Test func cameraHeadersAndNativeExport() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let url = session.root.appendingPathComponent("camera.dng")
        let output = session.root.appendingPathComponent("test-output")
        let engine = PortableEngine(decoder: CameraFixture(), encoder: CameraFixture())
        // Header reads must not require raster access.
        let metadata = await engine.metadata(for: url)
        #expect(metadata.camera == "Header")
        try Data([1]).write(to: url)
        let asset = FilmAsset(url: url, rawSourceOrientation: .sensor)
        let preview = try await engine.request(asset)
        guard case .raw(false, true) = preview.healInput else {
            Issue.record("The preview must request RAW preview healing.")
            return
        }
        let success = try await engine.export(asset: asset, colorLook: nil, flatFieldProfile: nil,
            rollDensityReference: nil, to: output, recipe: .standardJPEG, metadata: nil)
        #expect(success)
        let name = try String(contentsOf: output, encoding: .utf8)
        #expect(name == url.lastPathComponent)
    }
}

extension BridgeTests {
    @Test func rollArchiveCommandRebasesWithoutChangingRenderInputs() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let asset = try await session.load()
        let bridge = session.bridge
        await bridge.store.awaitPreview()
        bridge.publish()
        let before = bridge.snapshot()
        let id = try #require(before.selectedRollID).uuidString
        let notes = "Night \"A\"\n<bridge> & river"
        let edit = try await session.send("command", [
            "type": "rollArchive", "rollID": id, "filmCamera": " Leica M6 ", "filmLens": "35 mm",
            "ratedISO": 400, "rollNotes": notes
        ])
        #expect(edit?["ok"] as? Bool == true)
        bridge.publish()
        let after = bridge.snapshot()
        #expect(after.delta(from: before) == nil)
        #expect(after.renderRevisions[asset.uuidString] == before.renderRevisions[asset.uuidString])
        let event = try #require(session.messages.last { $0["event"] as? String == "studio.state" })
        let payload = try #require(event["payload"])
        let state = try JSONDecoder().decode(StudioState.self, from: JSONSerialization.data(withJSONObject: payload))
        let roll = try #require(state.rolls.first)
        #expect(roll.filmCamera == "Leica M6" && roll.filmLens == "35 mm" && roll.ratedISO == 400)
        #expect(roll.rollNotes == notes && state.canUndo)
        try await session.send("command", ["type": "rollArchive", "rollID": id, "field": "ratedISO"])
        #expect(bridge.snapshot().rolls.first?.ratedISO == nil)
        #expect(bridge.snapshot().rolls.first?.rollNotes == notes)
        try await session.send("command", ["type": "undo"])
        #expect(bridge.snapshot().rolls.first?.archive == roll.archive)
        try await session.send("command", ["type": "undo"])
        #expect(bridge.snapshot().rolls.first?.archive == before.rolls.first?.archive)
        try await session.send("command", ["type": "redo"])
        #expect(bridge.snapshot().rolls.first?.archive == roll.archive)
        let stale = try await session.send("command", ["type": "rollArchive", "rollID": UUID().uuidString])
        #expect(stale?["ok"] as? Bool == false)
    }

    @Test func rollArchiveEscapingAndLegacyXMP() throws {
        let json = Data(#"{"title":"Scan","rating":3,"colorLabel":0,"filmStock":"Gold","rollName":"Trip"}"#.utf8)
        var tags = try JSONDecoder().decode(ExportMetadata.self, from: json)
        let legacy = PortableTIFF.xmpPacket(for: tags)
        #expect(legacy.contains(#"<dc:description><rdf:Alt><rdf:li xml:lang="x-default">Gold · Trip</rdf:li></rdf:Alt></dc:description>"#))
        #expect(legacy.contains("<dc:subject><rdf:Bag><rdf:li>胶片扫描</rdf:li><rdf:li>film scan</rdf:li><rdf:li>Gold</rdf:li><rdf:li>Trip</rdf:li></rdf:Bag></dc:subject>"))
        tags.filmCamera = ""
        tags.rollNotes = " \n"
        #expect(PortableTIFF.xmpPacket(for: tags) == legacy)
        tags.filmCamera = "Leica & Co"
        tags.filmLens = "35 <mm>"
        tags.ratedISO = 400
        tags.rollNotes = "A \"test\"\nB & C"
        let packet = PortableTIFF.xmpPacket(for: tags)
        #expect(packet.contains("Gold · Leica &amp; Co · 35 &lt;mm&gt; · ISO 400 · Trip · A &quot;test&quot;\nB &amp; C"))
        #expect(packet.contains("<rdf:li>Leica &amp; Co</rdf:li><rdf:li>35 &lt;mm&gt;</rdf:li><rdf:li>ISO 400</rdf:li></rdf:Bag>"))
    }

    @Test func incrementalStateRebasesOnStructuralChanges() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let bridge = session.bridge
        let url = session.root.appendingPathComponent("negative.tif")
        try Data([1]).write(to: url)
        let assets = (0..<100).map { FilmAsset(url: url, filename: "Frame \($0)") }
        bridge.store.rolls = [FilmRoll(name: "Roll", assets: assets)]
        bridge.publish()
        let old = bridge.snapshot()
        #expect(session.messages.last?["event"] as? String == "studio.state")
        bridge.store.rolls[0].assets[15].rating = 3
        bridge.publish()
        let state = bridge.snapshot()
        let delta = try #require(state.delta(from: old))
        #expect(session.messages.last?["event"] as? String == "studio.delta")
        #expect(delta.baseRevision == old.revision)
        #expect(delta.replacements.map(\.asset.id) == [assets[15].id])
        #expect(delta.replacements.first?.asset.rating == 3)
        #expect(delta.state.rolls.isEmpty && delta.state.metadata.isEmpty)
        #expect(delta.reuseFilter && delta.reuseMissing)
        bridge.store.rolls[0].assets.swapAt(0, 1)
        #expect(bridge.snapshot().delta(from: state) == nil)
        bridge.store.rolls[0].assets.swapAt(0, 1)
        bridge.store.rolls[0].name = "Changed"
        #expect(bridge.snapshot().delta(from: state) == nil)
        bridge.disconnect()
        try await session.send("state")
        #expect(session.messages.last?["result"] != nil)
    }
}

extension BridgeTests {
    @Test func photoSourceAndSelectionLabel() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let first = try await session.load()
        let store = session.bridge.store
        let secondFile = session.root.appendingPathComponent("second.png")
        try Data([2]).write(to: secondFile)
        try await session.send("command", ["type": "import", "paths": [secondFile.path]])
        let second = try #require(store.selectedAssetID)
        await store.selectSection(.allPhotos)
        await store.selectAsset(second)
        store.setColorLabel(.blue)
        await store.selectAsset(first)
        store.setColorLabel(.red)
        store.selectAllVisible()
        #expect(store.selectedAssetID == first)
        for expected in [1, 0] {
            try await session.send("command", ["type": "mark", "value": ["colorLabel": 1], "advance": true])
            #expect(store.selectedAssets.map(\.colorLabel) == [expected, expected])
        }
        func photo(_ action: String) async throws {
            try await session.send("command", ["type": "photo", "id": second.uuidString, "action": action])
        }
        try await photo("copy")
        #expect(store.adjustmentClipboard?.sourceFilename == secondFile.lastPathComponent)
        await store.selectAsset(first)
        store.selectAllVisible()
        var revealed: URL?
        session.platform.revealFile = { revealed = $0 }
        try await photo("reveal")
        #expect(revealed == secondFile)
        await store.selectAsset(first)
        store.selectAllVisible()
        try FileManager.default.removeItem(at: secondFile)
        store.refreshSourceAvailability()
        var relink: String?
        session.platform.choosePanel = { if case .relink(let name) = $0 { relink = name }; return [] }
        try await photo("relinkPhoto")
        #expect(relink == store.rolls.first { $0.assets.contains { $0.id == second } }?.name)
        #expect(store.selectedAssetID == first)
    }

    @Test func stalePhotoMenuCannotRestoreAFrameOutsideTrash() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let live = try await session.load()
        let store = session.bridge.store
        let other = session.root.appendingPathComponent("trash.png")
        try Data([2]).write(to: other)
        await store.importURLs([other], into: store.selectedRollID)
        let trashed = try #require(store.filteredAssets.first { $0.id != live }?.id)
        await store.selectAsset(trashed)
        try await session.send("command", ["type": "trash"])
        await store.selectSection(.trash)
        #expect(store.filteredAssets.map(\.id) == [trashed])

        // A menu can be requested for the last painted tile while a browse
        // command has already switched Studio to a different collection.
        let stale = try await session.send("photoMenu", ["id": live.uuidString])
        let result = try #require(stale?["result"] as? [String: Any])
        #expect(result["commands"] as? [String] == [])
        let attempt = try await session.send("command", ["type": "photo", "id": live.uuidString, "action": "restore"])
        #expect(attempt?["ok"] as? Bool == false)
        #expect(store.selectedAssetID == trashed)
        try await session.send("command", ["type": "photo", "id": trashed.uuidString, "action": "restore"])
        #expect(store.trashCount == 0)
    }

    @Test func theFailedPhotosOfABatchAreListedWithTheirReason() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let bridge = session.bridge, store = bridge.store
        let photo = try #require(store.selectedAsset)
        store.mutateSelectedAsset { $0.isConverted = false }
        store.batchFailures = BatchFailures(.conversion, [.init(photo, StudioMessage("studio.unsupported", "无法读取图像：%@", photo.filename))])
        #expect(bridge.snapshot().failures == nil)
        try await session.send("command", ["type": "failures", "action": "open"])
        let list = try #require(bridge.snapshot().failures)
        #expect(list.photos.map(\.id) == [id] && list.photos[0].reason.first?.key == "studio.unsupported" && list.work == .conversion)
        try await session.send("command", ["type": "failures", "action": "close"])
        #expect(bridge.snapshot().failures == nil && store.canRetryBatch)
    }

    @Test func slidesAreMarkedForThePhotoTheSelectionAndTheRoll() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        let menu = try await session.send("photoMenu", ["id": id.uuidString])
        let commands = (menu?["result"] as? [String: Any])?["commands"] as? [String]
        #expect(commands?.contains("treatAsSlide") == true && commands?.contains("treatAsNegative") == false)
        try await session.send("command", ["type": "treatAsSlide"])
        #expect(store.selectedAsset?.isSlide == true)
        #expect(try await session.send("command", ["type": "convert"])?["ok"] as? Bool == false)
        try await session.send("command", ["type": "photo", "id": id.uuidString, "action": "treatAsNegative"])
        #expect(store.selectedAsset?.isSlide == nil)
        let roll = try #require(store.selectedAssetRoll?.id)
        try await session.send("command", ["type": "roll", "id": roll.uuidString, "action": "slide"])
        #expect(store.selectedAssetRoll?.isSlide == true && store.selectedAssetRoll?.assets.allSatisfy { $0.isSlide == true } == true)
        try await session.send("command", ["type": "roll", "id": roll.uuidString, "action": "negative"])
        #expect(store.selectedAssetRoll?.isSlide == nil && store.selectedAsset?.isSlide == nil)
        try await session.send("command", ["type": "treatAsBlackAndWhite"])
        #expect(store.selectedAsset?.filmKind == .blackAndWhite && store.selectedAssetRoll?.kind == .negative)
        try await session.send("command", ["type": "roll", "id": roll.uuidString, "action": "blackAndWhite"])
        #expect(store.selectedAssetRoll?.kind == .blackAndWhite)
    }

    @Test func aLockedPhotoIsRefusedAndUnlocked() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        try await session.send("command", ["type": "lock"])
        #expect(store.selectedAsset?.isLocked == true)
        #expect(try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["exposure": 1]])?["ok"] as? Bool == false)
        #expect(try await session.send("command", ["type": "reset"])?["ok"] as? Bool == false)
        try await session.send("command", ["type": "browse", "values": ["libraryFilter": [
            "minimumRating": 0, "favoritesOnly": false, "developmentState": "any", "lockedOnly": true
        ]]])
        #expect(store.libraryFilter.lockedOnly == true && store.filteredAssets.map(\.id) == [id])
        try await session.send("command", ["type": "lock", "unlock": id.uuidString])
        #expect(store.selectedAsset?.isLocked == nil && store.canPerform(.reset))
    }

    @Test func oneStepGeometryResetAndComposition() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load().uuidString
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        let geometry = ["straightenDegrees": 3, "keystoneHorizontal": 0.15, "keystoneVertical": 0.2]
        try await session.send("command", ["type": "adjust", "id": id, "values": geometry])
        let before = try #require(store.selectedAsset?.adjustments)
        #expect(before.hasGeometryCorrection)
        try await session.send("command", ["type": "resetGeometry"])
        #expect(store.selectedAsset?.adjustments.hasGeometryCorrection == false)
        try await session.send("command", ["type": "undo"])
        #expect(store.selectedAsset?.adjustments == before)
        try await session.send("command", ["type": "redo"])
        #expect(store.selectedAsset?.adjustments.hasGeometryCorrection == false)
        await store.awaitPreview()
        let rect = NormalizedRect(x: 0.05, y: 0.10, width: 0.30, height: 0.45)
        let crop = FrameCrop(aspect: .free, orientation: .landscape, rect: rect)
        store.mutateSelectedAsset { $0.adjustments.crop = crop }
        try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "ratio3x2"])
        let changed = try #require(store.selectedAsset?.adjustments.crop)
        #expect(changed.aspect == .ratio3x2)
        #expect(changed.rect.x < 0.2)
        try await session.send("command", ["type": "crop", "id": id, "action": "orientation"])
        let flipped = try #require(store.selectedAsset?.adjustments.crop)
        #expect(flipped.orientation != changed.orientation)
        #expect(flipped.rect.x < 0.2)
        try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "free"])
        #expect(store.selectedAsset?.adjustments.crop?.rect == flipped.rect)
        try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "film67"])
        #expect(store.selectedAsset?.adjustments.crop?.preset == .film67)
        try await session.send("command", ["type": "undo"])
        #expect(store.selectedAsset?.adjustments.crop?.preset == .free)
    }

    @Test func cropGesturesFollowTheSharedGeometry() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load().uuidString
        let store = session.bridge.store
        store.mutateSelectedAsset {
            $0.isConverted = true
            $0.adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        }
        let before = store.selectedAsset?.adjustments
        try await session.send("command", ["type": "crop", "id": id, "action": "open"])
        #expect(store.spatialEditingMode == .crop)
        func drag(_ grip: String, _ group: UUID, from: (Double, Double), to: (Double, Double), keepsShape: Bool = false) async throws {
            try await session.send("command", ["type": "cropDrag", "id": id, "group": group.uuidString, "grip": grip,
                "start": ["x": from.0, "y": from.1], "point": ["x": to.0, "y": to.1], "width": 600, "height": 400,
                "keepsShape": keepsShape, "fromCenter": false])
        }
        // One gesture: every position counts from where it started.
        let group = UUID()
        try await drag("left", group, from: (126, 200), to: (140, 200))
        try await drag("left", group, from: (126, 200), to: (186, 200))
        var crop = try #require(store.selectedAsset?.adjustments.crop?.rect)
        #expect(abs(crop.x - 0.3) < 1e-9 && abs(crop.x + crop.width - 0.8) < 1e-9)
        try await session.send("command", ["type": "undo"])
        #expect(store.selectedAsset?.adjustments == before && store.spatialEditingMode == .crop)
        try await drag("straighten", UUID(), from: (580, 200), to: (580, 224.5))
        #expect(abs((store.selectedAsset?.adjustments.straightenDegrees ?? 0) - 5) < 0.05)
        let turned = try #require(store.selectedAsset?.adjustments.crop?.rect)
        try await session.send("command", ["type": "crop", "id": id, "action": "nudge", "dx": 4, "dy": 0])
        crop = try #require(store.selectedAsset?.adjustments.crop?.rect)
        #expect(abs(crop.x - turned.x - 0.01) < 1e-9)
        try await session.send("command", ["type": "crop", "id": id, "action": "cancel"])
        #expect(store.selectedAsset?.adjustments.crop == before?.crop && store.spatialEditingMode == .none)
        #expect((store.selectedAsset?.adjustments.straightenDegrees ?? 0) == 0)

        // Closing the tool asks for the finished photo first, which ends the
        // crop in the engine. Giving up still goes back to where it opened,
        // and a second crop goes back to the first, not to the start.
        try await session.send("command", ["type": "crop", "id": id, "action": "open"])
        try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "square"])
        store.finishSpatialEditing(silent: true)
        try await session.send("command", ["type": "crop", "id": id, "action": "cancel"])
        #expect(store.selectedAsset?.adjustments.crop == before?.crop)
        try await session.send("command", ["type": "crop", "id": id, "action": "open"])
        try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "square"])
        let kept = store.selectedAsset?.adjustments.crop
        try await session.send("command", ["type": "crop", "id": id, "action": "open"])
        try await session.send("command", ["type": "crop", "id": id, "action": "nudge", "dx": -4, "dy": 0])
        try await session.send("command", ["type": "crop", "id": id, "action": "cancel"])
        #expect(kept?.aspect == .square && store.selectedAsset?.adjustments.crop == kept)
        // Quick hands: a ratio and Escape in one breath, while a render runs.
        store.schedulePreviewRender()
        let hurried = ["open", "ratio", "cancel"].map { action in
            Task { @MainActor () -> Void in
                _ = try await session.send("command", ["type": "crop", "id": id, "action": action, "aspect": "ratio3x2"])
            }
        }
        for command in hurried { try await command.value }
        #expect(store.selectedAsset?.adjustments.crop == kept)
        // A drag that follows a ratio at once keeps that ratio.
        store.schedulePreviewRender()
        let ratio = Task { @MainActor () -> Void in
            _ = try await session.send("command", ["type": "crop", "id": id, "action": "ratio", "aspect": "ratio3x2"])
        }
        let grab = UUID()
        let dragged = Task { @MainActor () -> Void in
            try await drag("topRight", grab, from: (400, 100), to: (380, 110))
            try await drag("topRight", grab, from: (400, 100), to: (350, 130))
        }
        try await ratio.value
        try await dragged.value
        #expect(store.selectedAsset?.adjustments.crop?.aspect == .ratio3x2 && session.bridge.commandTurn == nil)
        // An export that follows a crop at once has that crop, and an undo
        // after both takes back the crop, not what came before it.
        let folder = session.root.appending(path: "Exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.schedulePreviewRender()
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.exportRecipe))
        let busy: [[String: Any]] = [
            ["type": "crop", "id": id, "action": "ratio", "aspect": "square"],
            ["type": "export", "ids": [id], "folder": folder.path, "recipe": recipe],
            ["type": "undo"]
        ]
        let sent = busy.map { command in Task { @MainActor () -> Void in _ = try await session.send("command", command) } }
        for command in sent { try await command.value }
        #expect(store.exportJobs.first?.asset.adjustments.crop?.aspect == .square)
        #expect(store.selectedAsset?.adjustments.crop?.aspect == .ratio3x2 && session.bridge.commandTurn == nil)
        for _ in 0..<500 where !store.exportJobs.allSatisfy({ $0.status.isFinished }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.exportJobs.map(\.status) == [.completed])
        store.mutateSelectedAsset { $0.adjustments.crop = kept }
        store.finishSpatialEditing(silent: true)
        store.cropBaseline = nil
        // Without an open crop there is nothing to give up.
        try await session.send("command", ["type": "crop", "id": id, "action": "cancel"])
        #expect(store.selectedAsset?.adjustments.crop == kept)
        await store.awaitPreview()
    }

    @Test func theSameAnswerIsGivenAgainButARenderDoesNotRepeatItself() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge, store = bridge.store
        bridge.stateDebounce = .seconds(60)
        let done = StudioMessage("studio.done", "导出队列完成，共 %@ 项", 1)
        func notices() -> Int { session.messages.count { $0["event"] as? String == "studio.notice" } }
        store.statusNotice = done
        bridge.publish()
        session.messages.removeAll()
        // The second export was over before its progress could be shown.
        store.statusNotice = StudioMessage("studio.export", "正在导出 %@…", "A.png")
        store.statusNotice = done
        bridge.publish()
        #expect(notices() == 1)
        bridge.publish()
        #expect(notices() == 1)
    }

    @Test func keysExplainThemselvesRowsMoveAndTheLayoutStays() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        #expect(store.selectedAsset?.isConverted == false)
        for _ in 0..<2 {
            session.messages.removeAll()
            try await session.send("command", ["type": "explain", "action": "crop"])
            let notice = session.messages.last { $0["event"] as? String == "studio.notice" }?["payload"] as? [String: Any]
            #expect(((notice?["message"] as? [[String: Any]])?.first?["key"] as? String) == "studio.convertFirst")
        }
        let files = try (0..<5).map { index in
            let url = session.root.appendingPathComponent("row\(index).png")
            try Data([UInt8(index + 3)]).write(to: url)
            return url
        }
        await store.importURLs(files, into: store.selectedRollID)
        let photos = store.filteredAssets.map(\.id)
        await store.selectAsset(photos[1])
        try await session.send("command", ["type": "select", "row": "down", "columns": 3])
        for _ in 0..<200 where store.selectedAssetID == photos[1] { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.selectedAssetID == photos[4])

        #expect(session.bridge.snapshot().preferences.layout == nil)
        let layout: [String: Any] = ["sidebar": false, "inspector": true, "sidebarWidth": 210.5, "contactWidth": 300,
                                     "inspectorWidth": 350, "thumbnail": 160]
        try await session.send("command", ["type": "preferences", "values": ["layout": layout]])
        let saved = try #require(session.bridge.snapshot().preferences.layout)
        #expect(!saved.sidebar && saved.inspector && saved.sidebarWidth == 210.5 && saved.thumbnail == 160)
        await store.awaitPreview()
    }

    @Test func mixedSelectionAndWholeRollExports() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        let roll = try #require(store.selectedRollID)
        store.mutateSelectedAsset { $0.isConverted = true }
        let second = session.root.appendingPathComponent("second.png")
        try Data([2]).write(to: second)
        await store.importURLs([second], into: roll)
        store.selectAllVisible()
        try await session.send("command", ["type": "prepareExport"])
        let other = try #require(store.filteredAssets.first { $0.id != id }?.id)
        #expect(store.alert == nil && session.bridge.snapshot().exportDraftIDs == [id])
        #expect(session.bridge.snapshot().exportSkipped?.undeveloped == [other])
        try await session.send("command", ["type": "prepareExport", "skipped": "select"])
        #expect(session.bridge.snapshot().exportDraftIDs == nil && session.bridge.snapshot().exportSkipped == nil)
        #expect(session.bridge.snapshot().selectedAssetIDs == [other])
        // A photo that is not ready any more is left out, not refused.
        try await session.send("command", ["type": "export", "ids": [id.uuidString, other.uuidString], "folder": session.root.path,
                                           "recipe": JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))])
        #expect(store.exportJobs.map(\.asset.id) == [id])
        try await session.send("command", ["type": "prepareExport", "rollID": roll.uuidString])
        #expect(session.bridge.snapshot().exportDraftIDs == [id])
    }

    @Test func rollSubfoldersReachThePreflight() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        try await session.send("command", ["type": "prepareExport"])
        try await session.send("command", ["type": "exportPlan", "action": "rollFolders", "value": true])
        #expect(session.bridge.snapshot().exportPlans.usesRollFolders == true)
        store.checkExport(folder: session.root)
        for _ in 0..<3000 where store.exportPreflight == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.bridge.snapshot().exportPreflight?.folderExample?.contains("/") == true)
    }

    @Test func previousExportOnlyOpensTheSheetToReview() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        let quick = ["type": "prepareExport", "previous": true] as [String: Any]
        try await session.send("command", quick)
        #expect(session.bridge.snapshot().exportSetupReason?.first?.key == "studio.firstExport")
        try await session.send("command", ["type": "export", "ids": [id.uuidString], "folder": session.root.path,
                                           "recipe": JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))])
        try await session.send("command", quick)
        #expect(session.bridge.snapshot().exportDraftIDs == nil && session.bridge.snapshot().exportJobs.count == 2)
    }

    @Test func grayPreflightMatchesTheQueuedRecipe() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset {
            $0.isConverted = true
            $0.adjustments.monochrome = MonochromeSettings()
            $0.adjustments.preserveSprockets = false
        }
        let recipe = ExportRecipe(format: .tiff, bitDepth: .sixteen, colorSpace: .displayP3, grayscale: true)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe))
        try await session.send("command", ["type": "prepareExport"])
        try await session.send("command", ["type": "checkExport", "recipe": wire, "folder": session.root.path])
        for _ in 0..<3000 where store.exportPreflight == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.bridge.snapshot().exportPreflight?.grayFiles == 1)
        try await session.send("command", ["type": "export", "ids": [id.uuidString], "folder": session.root.path, "recipe": wire])
        let job = try #require(store.exportJobs.first)
        #expect(job.recipe.grayscale == true && job.recipe.colorSpace == .sRGB)
        #expect(store.exportRecipe == recipe)
        store.recordExport(job)
        #expect(session.bridge.snapshot().changedExports.isEmpty)
        store.exportRecipe.grayscale = nil
        #expect(session.bridge.snapshot().changedExports == [id])
    }

    @Test func retryFailedPreservesCancelledJobs() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let asset = try #require(store.selectedAsset)
        store.isExportQueuePausedForSave = true
        store.exportJobs = [ExportJobStatus.failed, .cancelled, .failed].enumerated().map { i, status in
            ExportJob(asset: asset, destinationURL: session.root.appendingPathComponent("file-\(i).jpg"),
                      recipe: .standardJPEG, status: status)
        }
        try await session.send("command", ["type": "queue", "action": "retryFailed"])
        #expect(session.bridge.snapshot().exportJobs.map(\.status) == [.queued, .cancelled, .queued])
    }

    @Test func theExportPanelIsToldWhatHappensToExistingFiles() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        let folder = session.root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))
        let name = try #require(store.selectedAsset?.filenameStem) + "-JNL.jpg"
        try Data("old".utf8).write(to: folder.appendingPathComponent(name))
        try await session.send("command", ["type": "prepareExport"])
        #expect(session.bridge.snapshot().exportSameName == .rename)
        func check(_ policy: String) async throws -> ExportPreflight? {
            store.exportPreflight = nil
            try await session.send("command", ["type": "checkExport", "recipe": recipe, "folder": folder.path, "sameName": policy])
            for _ in 0..<3000 where store.exportPreflight == nil { try await Task.sleep(for: .milliseconds(5)) }
            return session.bridge.snapshot().exportPreflight
        }
        #expect(try await check("rename")?.renamed == 1)
        #expect(try await check("skip")?.skipped == 1)
        #expect(try await check("replace")?.replaced == 1)
        try await session.send("command", ["type": "export", "recipe": recipe, "folder": folder.path, "ids": [id.uuidString],
                                           "sameName": "replace"])
        #expect(store.exportJobs.map(\.filename) == [name] && store.exportJobs.first?.onSameName == .replace)
        #expect(session.bridge.snapshot().exportPreflight == nil)
    }

    @Test func aSignatureGoesIntoPortableFiles() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        #expect(session.bridge.snapshot().preferences.exportAuthor == nil)
        try await session.send("command", ["type": "preferences", "values": ["exportAuthor": "Li", "exportCopyright": "© 2026 Li & Co"]])
        #expect(session.bridge.snapshot().preferences.exportAuthor == "Li" && store.exportCopyright == "© 2026 Li & Co")

        func file(_ metadata: ExportMetadata?) throws -> Data {
            let url = session.root.appendingPathComponent(UUID().uuidString)
            try Data().write(to: url)
            let recipe = ExportRecipe(format: .tiff, bitDepth: .eight, embedsMetadata: false)
            _ = try PortableTIFF().encode(to: url, recipe: recipe, metadata: recipe.embedded(metadata)) { consume in
                try consume(0, RenderedPixels(width: 1, height: 1, colorSpace: recipe.colorSpace, bitDepth: .eight, data: Data([1, 2, 3, 255])))
            }
            return try Data(contentsOf: url)
        }
        var metadata = store.exportMetadata(for: try #require(store.selectedAsset))
        metadata.rating = 5
        #expect(try file(metadata) == file(nil))
        (metadata.creator, metadata.rights) = ("Li", "© 2026 Li & Co")
        let data = try file(metadata)
        func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } }
        let directory = number(4, 4)
        let entries = (0..<number(directory, 2)).map { directory + 2 + 12 * $0 }
        #expect(entries.map { number($0, 2) } == [256, 257, 258, 259, 262, 273, 277, 278, 279, 284, 315, 700, 33432, 34675])
        func text(_ tag: Int) -> String? {
            guard let entry = entries.first(where: { number($0, 2) == tag }) else { return nil }
            let count = number(entry + 4, 4), start = count <= 4 ? entry + 8 : number(entry + 8, 4)
            return String(decoding: data[start..<start + count], as: UTF8.self)
        }
        #expect(text(315) == "Li\0" && text(33432) == "© 2026 Li & Co\0")
        #expect(text(700)?.contains("Li &amp; Co") == true && text(700)?.contains("Rating") == false)
    }

    @Test func changedExportsAreListedAndExportedAgain() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        #expect(session.bridge.snapshot().changedExports.isEmpty)
        // Nothing to export again: the command has no effect.
        _ = try? await session.send("command", ["type": "prepareExport", "changed": true])
        #expect(session.bridge.snapshot().exportDraftIDs == nil)
        let photo = try #require(store.selectedAsset)
        store.recordExport(ExportJob(
            asset: photo, colorLook: store.colorLook(for: photo),
            destinationURL: session.root.appendingPathComponent("second.jpg"), recipe: .standardJPEG
        ))
        #expect(session.bridge.snapshot().changedExports.isEmpty && store.selectedAsset?.lastExport != nil)
        store.updateAdjustment(\.exposure, 1, actionName: "曝光")
        #expect(session.bridge.snapshot().changedExports == [id])
        try await session.send("command", ["type": "prepareExport", "changed": true])
        #expect(session.bridge.snapshot().exportDraftIDs == [id])
        store.cancelExportSetup()
        let roll = try #require(store.selectedRollID)
        try await session.send("command", ["type": "prepareExport", "rollID": roll.uuidString, "changed": true])
        #expect(session.bridge.snapshot().exportDraftIDs == [id])
        try Data([1]).write(to: session.root.appendingPathComponent("second.jpg"))
        var revealed: URL?
        session.platform.revealFile = { revealed = $0 }
        try await session.send("command", ["type": "prepareExport", "reveal": id.uuidString])
        #expect(revealed?.lastPathComponent == "second.jpg")
        await store.awaitPreview()
    }

    @Test func templatePickersAndRecommendation() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        try await session.send("command", ["type": "analyzeStrip"])
        let deadline = ContinuousClock.now + .seconds(180)
        while store.isAnalyzingFilmStrip && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        var draft = try #require(store.filmStripSplitDraft)
        draft.previewPixelSize = CGSize(width: 900, height: 100)
        draft.automaticSegmentation = .init(axis: .horizontal, frames: [], confidence: 0)
        store.filmStripSplitDraft = draft
        let builtIn = store.builtInFilmStripTemplates[0]
        let state = session.bridge.snapshot()
        #expect(state.stripLayout?.recommendedTemplateID == builtIn.id)
        #expect(state.stripLayout?.templateID == nil)
        let revision = try #require(state.stripRevision)
        try await session.send("command", ["type": "editStrip", "revision": revision, "templateID": builtIn.id.uuidString])
        #expect(session.bridge.snapshot().stripLayout?.templateID == builtIn.id)
        let output = session.root.appendingPathComponent("exported.jnltemplate.json")
        var choices = [String]()
        session.platform.choosePanel = { panel in
            let picker = panel.webPicker
            choices.append(picker.kind)
            if picker.kind == "saveTemplate" {
                #expect(picker.name.hasSuffix(".jnltemplate.json"))
                #expect(!picker.name.contains("·"))
            }
            return [output]
        }
        try await session.send("command", ["type": "template", "action": "export", "id": builtIn.id.uuidString])
        let exported = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: Data(contentsOf: output))
        #expect(exported.templates.first?.isBuiltIn == false)
        try await session.send("command", ["type": "template", "action": "import"])
        #expect(choices == ["saveTemplate", "template"])
        let imported = try #require(store.customFilmStripTemplates.first)
        #expect(imported.id != builtIn.id && imported.name != builtIn.name)
        let layout = try #require(session.bridge.snapshot().stripLayout)
        #expect(layout.recommendedTemplateID == imported.id)
        #expect(layout.templateID == builtIn.id)
        let bad = session.root.appendingPathComponent("broken.json")
        try Data("invalid".utf8).write(to: bad)
        try await session.send("command", ["type": "template", "action": "import", "paths": [output.path, bad.path]])
        #expect(store.customFilmStripTemplates == [imported])
        #expect(store.alert?.parts.first?.key == "studio.importTemplateError")
        #expect(store.alert?.parts.first?.arguments == [bad.lastPathComponent])
        let invalid = try await session.send("command", ["type": "template", "action": "export", "id": UUID().uuidString])
        #expect(invalid?["ok"] as? Bool == false)
        #expect(choices.count == 2)
    }

    @Test func transactionalImports() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        for type in ["look", "preset"] {
            let files = ["A", "B"].map { session.root.appendingPathComponent($0 + (type == "look" ? ".cube" : ".json")) }
            func writeValid(_ file: URL) throws {
                let preset = DevelopmentPreset(name: file.lastPathComponent, adjustments: .neutral)
                let cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
                let data = try type == "look" ? Data(cube.utf8) : JSONEncoder().encode(DevelopmentPresetDocument(presets: [preset]))
                try data.write(to: file)
            }
            try writeValid(files[0])
            try Data("invalid".utf8).write(to: files[1])
            let store = session.bridge.store
            let params: [String: Any] = ["type": type, "action": "import", "paths": files.map(\.path)]
            try await session.send("command", params)
            #expect(store.showingError?.contains("导入失败") == true)
            #expect(store.alert?.parts.first?.key == (type == "look" ? "studio.lutImport" : "studio.importPresetError"))
            if type == "look" { #expect(store.alert?.parts.last?.key == "studio.lutSample") }
            #expect(type == "look" ? store.customColorLooks.isEmpty : store.customDevelopmentPresets.isEmpty)
            store.showingError = nil
            try writeValid(files[1])
            try await session.send("command", params)
            #expect(type == "look" ? store.customColorLooks.count == 2 : store.customDevelopmentPresets.count == 2)
        }
    }

    @Test func backupAndRecoveredWrites() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let manager = FileManager.default
        let catalog = store.storage.library
        let queue = store.storage.exportQueue
        for path in [catalog, queue] {
            if manager.fileExists(atPath: path.path) { try manager.removeItem(at: path) }
            try manager.createDirectory(at: path, withIntermediateDirectories: false)
        }
        store.exportRecipe = .archivalTIFF
        store.setRating(4)
        #expect(store.terminationPrompt()?.kind == .quitWithoutSaving)
        #expect(session.bridge.snapshot().protection == .saveFailed)
        try manager.removeItem(at: catalog)
        store.setRating(5)
        #expect(!store.flushPendingSave())
        #expect(session.bridge.snapshot().protection == .saveFailed)
        try manager.removeItem(at: queue)
        #expect(store.flushPendingSave())
        #expect(session.bridge.snapshot().protection == nil)
        for _ in 0..<100 where store.backupStatus.date == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.bridge.snapshot().backupDate != nil)
        #expect(session.bridge.snapshot().recoveryBackupDate == nil)
    }
}

extension BridgeTests {
    @Test func automaticBatchSplitPublishesIndependentFrames() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let store = session.bridge.store
        let assets = try [4, 6].map { count in
            let url = session.root.appendingPathComponent("strip-\(count).png")
            try Data([1]).write(to: url)
            return FilmAsset(url: url)
        }
        store.rolls = [FilmRoll(name: "Strips", assets: assets)]
        await store.selectSection(.allPhotos)
        await store.selectAsset(assets[0].id)
        store.selectAllVisible()
        try await session.send("command", ["type": "analyzeStrip"])
        let deadline = ContinuousClock.now + .seconds(30)
        while store.isAnalyzingFilmStrip && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let preview = session.bridge.snapshot()
        let revision = try #require(preview.stripRevision)
        #expect(preview.stripLayout?.batchPerStrip == false)
        #expect(preview.stripLayout?.frames.count == 4)
        for enabled in [true, false, true] {
            try await session.send("command", ["type": "editStrip", "revision": revision, "batchPerStrip": enabled])
            #expect(session.bridge.snapshot().stripLayout?.batchPerStrip == enabled)
        }
        session.messages.removeAll()
        let response = try await session.send("command", ["type": "split", "revision": revision])
        try #require(response?["ok"] as? Bool == true)
        func notices() -> [String] {
            session.messages.compactMap { message in
                guard message["event"] as? String == "studio.notice",
                      let payload = message["payload"] as? [String: Any],
                      let phrases = payload["message"] as? [[String: Any]] else { return nil }
                return phrases.last?["key"] as? String
            }
        }
        #expect(notices().contains("studio.batchAutoProgress"))
        // Its own limit: the preview above may have used up most of the first.
        let splitDeadline = ContinuousClock.now + .seconds(120)
        while !notices().contains("studio.batchAutoDone") && ContinuousClock.now < splitDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(notices().contains("studio.batchAutoDone"))
        let payload = try #require(session.messages.last { $0["event"] as? String == "studio.state" }?["payload"])
        let result = try JSONDecoder().decode(StudioState.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(result.stripLayout == nil && result.selectedAssetIDs.count == 10)
        #expect(!store.isAnalyzingFilmStrip)
        for (asset, count) in zip(assets, [4, 6]) {
            #expect(result.rolls[0].assets.filter { $0.sourceAssetID == asset.id }.count == count)
        }
    }

    @Test(arguments: [0, 1, 2])
    func sensorTemplateOnLegacyBatch(primary: Int) async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let store = session.bridge.store
        let assets = try ["sensor", "6-legacy", "8-legacy"].map { name in
            let url = session.root.appendingPathComponent(name + ".dng")
            try Data([1]).write(to: url)
            return FilmAsset(url: url, rawSourceOrientation: name == "sensor" ? .sensor : nil)
        }
        let frames = [
            FilmStripFrame(index: 1, crop: .init(x: 0.1, y: 0.2, width: 0.2, height: 0.5), confidence: 1),
            FilmStripFrame(index: 2, crop: .init(x: 0.5, y: 0.1, width: 0.35, height: 0.7), confidence: 1)
        ]
        let template = FilmStripTemplate(name: "Sensor", axis: .horizontal, frames: frames, rawCoordinates: .sensor)
        store.customFilmStripTemplates = [template]
        store.rolls = [FilmRoll(name: "Mixed", assets: assets)]
        await store.selectSection(.allPhotos)
        await store.selectAsset(assets[primary].id)
        store.selectAllVisible()
        let response = try await session.send("command", ["type": "analyzeStrip"])
        try #require(response?["ok"] as? Bool == true)
        // The three cases run real strip analysis concurrently in debug builds.
        let deadline = ContinuousClock.now + .seconds(180)
        while store.isAnalyzingFilmStrip && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!store.isAnalyzingFilmStrip, "Film strip analysis timed out")
        let state = session.bridge.snapshot()
        let revision = try #require(state.stripRevision)
        let draft = try #require(store.filmStripSplitDraft)
        #expect(draft.rawCoordinates.count == 3)
        try await session.send("command", ["type": "editStrip", "revision": revision, "templateID": template.id.uuidString])
        let preview = try #require(session.bridge.snapshot().stripLayout)
        #expect(preview.templateID == template.id)
        #expect(preview.frames == template.frames(for: primary == 0 ? .sensor : .sensorRotated180))
        try await session.send("command", ["type": "split", "revision": revision])
        for (i, asset) in assets.enumerated() {
            let children = store.rolls[0].assets.filter { $0.sourceAssetID == asset.id }
            let expected = template.frames(for: i == 0 ? .sensor : .sensorRotated180)
            #expect(children.compactMap(\.sourceCrop) == expected.map(\.crop))
            #expect(children.compactMap(\.sourceFrameIndex) == [1, 2])
        }
    }
}

extension BridgeTests {
    @Test func renderRevisionTracksSourceAndLUTWithoutCatalogReplacement() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        let file = session.root.appendingPathComponent("test.cube")
        let cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        try Data(cube.utf8).write(to: file)
        store.importColorLooks(from: [file])
        await store.awaitPreview()
        let before = session.bridge.snapshot()
        store.customColorLooks.removeAll()
        let missing = session.bridge.snapshot()
        let key = id.uuidString
        let change = try #require(missing.delta(from: before))
        #expect(change.replacements.isEmpty)
        #expect(change.state.renderRevisions[key] != before.renderRevisions[key])
        let url = try #require(store.selectedAsset?.url)
        try Data([2, 3]).write(to: url)
        store.refreshSourceAvailability()
        let updated = session.bridge.snapshot()
        #expect(updated.renderRevisions[key] != missing.renderRevisions[key])
        #expect(updated.delta(from: missing)?.state.renderRevisions[key] == updated.renderRevisions[key])
        store.setRating(3)
        #expect(session.bridge.snapshot().renderRevisions == updated.renderRevisions)
        let rpc = UUID()
        try await session.send("preview", ["assetID": key, "purpose": "detail", "revision": 1,
            "maxDimension": 96, "original": false, "renderRevision": try #require(before.renderRevisions[key])], id: rpc)
        for _ in 0..<50 where !session.messages.contains(where: { $0["id"] as? String == rpc.uuidString }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let message = session.messages.first { $0["id"] as? String == rpc.uuidString }
        #expect((message?["error"] as? [String: Any])?["code"] as? String == "cancelled")
        #expect(session.frames.isEmpty)
    }
}

extension BridgeTests {
    @Test func scriptsRunStudioAndBridgeLinesWithoutOpeningTheDefaultLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = root.appendingPathComponent("library.json")
        try Data("[]".utf8).write(to: library)
        let alias = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: library)
        #expect(!StudioScript.allowed(library, defaults: [library]))
        #expect(!StudioScript.allowed(alias, defaults: [library]))
        let session = try await StudioScript(library: library) {
            PortableEngine(decoder: GradientDecoder(), encoder: PortableTIFF())
        }
        let file = root.appendingPathComponent("test.png")
        try Data([1]).write(to: file)
        func run(_ command: [String: Any]) async throws -> [String: Any] {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
            let response = await session.run(text)
            return try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
        }
        let imported = try await run(["command": "importPhotos", "choose": [file.path]])
        #expect(imported["ok"] as? Bool == true)
        let skipped = try await run(["type": "import", "paths": [file.path]])
        #expect(skipped["ok"] as? Bool == true)
        let unknown = try await run(["command": "invalid"])
        #expect(unknown["ok"] as? Bool == false)
        let rated = try await run(["command": "rate.4"])
        #expect(rated["ok"] as? Bool == true)
        _ = try await run(["type": "browse", "values": ["searchText": "rating:>3"]])
        let state = try await run(["method": "studio.state"])
        let result = try #require(state["result"] as? [String: Any])
        #expect((result["filteredAssets"] as? [String])?.count == 1)
        #expect(session.close())
        let rolls = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        #expect(rolls.count == 1 && rolls[0].assets[0].rating == 4)
    }
}

extension BridgeTests {
    @Test func processingIsWrittenThroughTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.load()
        let id = try #require(session.bridge.snapshot().rolls.first).id.uuidString
        try await session.send("command", ["type": "processing", "action": "set", "rollID": id, "field": "temperature", "text": "68F"])
        try await session.send("command", ["type": "processing", "action": "set", "rollID": id, "field": "push", "text": "half"])
        let state = session.bridge.snapshot()
        #expect(state.rolls[0].processing?.temperature == "20 °C" && state.rolls[0].processing?.push == nil)
        #expect(state.processingSource == nil && state.canUndo)
        let refused = try await session.send("command", ["type": "processing", "action": "repeat", "rollID": UUID().uuidString])
        #expect(refused?["ok"] as? Bool == false)
    }
}

extension BridgeTests {
    @Test func newPhotosAreOfferedThroughTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.load()
        let store = session.bridge.store, roll = try #require(store.rolls.first)
        let folder = try #require(store.newPhotosFolder(of: roll))
        try Data("a new file".utf8).write(to: folder.appendingPathComponent("zz-new.png"))
        try await session.send("command", ["type": "newPhotos", "action": "open", "rollID": roll.id.uuidString])
        await store.newPhotosTask?.value
        let draft = try #require(session.bridge.snapshot().newPhotosDraft)
        #expect(draft.files.map(\.name).contains("zz-new.png"))
        try await session.send("command", ["type": "newPhotos", "action": "toggle", "file": draft.files[0].id])
        #expect(session.bridge.snapshot().newPhotosDraft?.leftOut == [draft.files[0].id])
        try await session.send("command", ["type": "newPhotos", "action": "close"])
        #expect(session.bridge.snapshot().newPhotosDraft == nil)
    }
}
