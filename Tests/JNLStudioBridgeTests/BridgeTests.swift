import Foundation
import Testing
import JNLCore
import JNLRender
import JNLStudio
@testable import JNLStudioBridge

private struct GradientDecoder: ScanDecoder {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        if url.lastPathComponent == "broken.tif" {
            throw StudioError(code: "decode", message: "broken.tif")
        }
        let pixels = (0..<6144).map { i -> SIMD4<Float> in
            let ramp = Float(i % 96) / 100
            return SIMD4(ramp, 0.7 * ramp, 0.3 * ramp, 1)
        }
        return DecodedScan(try LinearImage(width: 96, height: 64, pixels: pixels),
                           metadata: .init(pixelWidth: 96, pixelHeight: 64))
    }
}

@MainActor
private final class Session {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var messages = [[String: Any]]()
    var frames = [Int]()
    lazy var platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: root.lastPathComponent)!,
        choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
    lazy var bridge = StudioBridge(platform: platform, version: "1.2.3.42",
        makeEngine: { PortableEngine(decoder: GradientDecoder(), encoder: PortableTIFF()) },
        post: { [weak self] data in self?.messages.append(try! JSONSerialization.jsonObject(with: data) as! [String: Any]) },
        pixels: { [weak self] p, frame in
            #expect(frame.data.count == frame.rowBytes * frame.height)
            self?.frames.append(p.revision)
        })

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    @discardableResult
    func send(_ method: String, _ params: [String: Any] = [:], version: Int = 1, id: UUID = UUID()) async throws -> [String: Any]? {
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

    @Test func deferredPromptCannotBeReplayed() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let id = try #require(session.bridge.store.selectedRollID)
        try await session.send("command", ["type": "roll", "id": id.uuidString, "action": "rename"])
        let event = try #require(session.messages.first { $0["event"] as? String == "studio.prompt" })
        let payload = try #require(event["payload"] as? [String: Any])
        let promptID = try #require(payload["id"] as? String)
        try await session.send("respond", ["id": promptID, "text": "Night"])
        let replay = try await session.send("respond", ["id": promptID, "text": "Day"])
        #expect(replay?["ok"] as? Bool == false)
        #expect(session.bridge.store.selectedRoll?.name == "Night")
    }

    @Test func failedPreviewAndThumbnailShareOneAlertUntilSelectionChanges() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let url = session.root.appendingPathComponent("broken.tif")
        try Data([1]).write(to: url)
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
