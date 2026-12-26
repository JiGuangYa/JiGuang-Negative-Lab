import Foundation
import Testing
import JNLCore
import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct DarkroomTests {
    @Test func developmentControlsAndHistory() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        func adjust(_ values: [String: Any], group: UUID = UUID()) async throws {
            let response = try await session.send("command", [
                "type": "adjust", "id": id.uuidString, "values": values, "group": group.uuidString
            ])
            #expect(response?["ok"] as? Bool == true)
        }
        let preset = store.builtInDevelopmentPresets[1]
        try await session.send("command", ["type": "preset", "action": "apply", "id": preset.id.uuidString])
        let start = try #require(session.bridge.snapshot().editHistory?.last)
        let group = UUID()
        try await adjust(["presetAmount": 30], group: group)
        try await adjust(["presetAmount": 140], group: group)
        let blended = session.bridge.snapshot()
        #expect(blended.presetAmount == 140 && blended.editPosition == start.position + 1)
        try await adjust(["highlightRollOff": 0.3])
        try await adjust(["shadowRollOff": 0.2])
        try await adjust(["colorMixer": [["hue": 0.2, "saturation": -0.1, "luminance": 0.05]]])
        try await adjust(["pausedSections": ["mixer"]])
        let paused = try #require(store.selectedAsset?.adjustments)
        #expect(paused.activeMixer?[0].hue == 0.2 && paused.rendered.activeMixer == nil)
        #expect(paused.highlightRollOff == 0.3 && paused.shadowRollOff == 0.2)
        let end = try #require(session.bridge.snapshot().editHistory?.last)
        #expect(session.bridge.snapshot().presetAmount == nil)
        try await session.send("command", ["type": "jumpToStep", "id": start.id.uuidString])
        #expect(store.presetAmount == 100 && session.bridge.snapshot().canRedo)
        try await session.send("command", ["type": "jumpToStep", "id": end.id.uuidString])
        #expect(store.selectedAsset?.adjustments == paused)
        let saved = try #require(store.saveSnapshot(named: "A"))
        store.toggleSection(.mixer)
        store.applySnapshot(saved)
        #expect(store.selectedAsset?.adjustments == paused)
        store.createVirtualCopies()
        #expect(store.selectedAsset?.id != id && store.selectedAsset?.adjustments == paused)
        try await session.send("command", ["type": "select", "mode": "all"])
        let current = try #require(store.selectedAssetID)
        try await session.send("command", ["type": "adjust", "id": current.uuidString, "values": ["linkDevelopment": true]])
        #expect(session.bridge.snapshot().linkDevelopment == true)
        store.setExposure(1.3)
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.exposure == 1.3 })
    }

    @Test func onePhotoCannotTellFixedDust() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        #expect(try await session.send("command", ["type": "fixedDust", "action": "open"])?["ok"] as? Bool != true)
        #expect(session.bridge.snapshot().fixedDust == nil)
        for action in ["include", "all", "apply", "close"] {
            try await session.send("command", ["type": "fixedDust", "action": action, "id": 0, "value": true])
        }
        #expect(session.bridge.snapshot().fixedDust == nil && session.bridge.store.selectedAsset?.adjustments.healSpots == nil)
    }

    @Test func theLastDevelopmentReachesTheNextPhoto() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        #expect(session.bridge.snapshot().lastDevelopedID == nil)
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["exposure": 0.9]])
        #expect(session.bridge.snapshot().lastDevelopedID == id)
        store.createVirtualCopies()
        let copy = try #require(store.selectedAssetID)
        store.perform(.reset)
        #expect(session.bridge.snapshot().lastDevelopedID == id)
        #expect(try await session.send("command", ["type": "reuse"])?["ok"] as? Bool == true)
        #expect(store.asset(id: copy)?.adjustments.exposure == 0.9 && session.bridge.snapshot().adjustmentClipboard == nil)
    }

    @Test func aHeldPrinterKeyIsOneStep() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store, start = try #require(store.selectedAsset?.adjustments.temperature)
        try await session.send("command", ["type": "printerKeys"])
        #expect(session.bridge.snapshot().printer == PrinterKeys())
        let steps = store.editPosition, group = UUID().uuidString
        for fine in [false, true] {
            try await session.send("command", ["type": "fineTune", "control": "temperature", "up": true, "fine": fine, "group": group])
        }
        #expect(store.selectedAsset?.adjustments.temperature == start - 200 && store.editPosition == steps + 1)
        #expect(session.bridge.snapshot().printer?.changed == .temperature && session.bridge.snapshot().printer?.count == 2)
        try await session.send("command", ["type": "printerKeys"])
        #expect(session.bridge.snapshot().printer == nil)
    }

    @Test func aHeldLetterIsOneStep() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        // Speed edit applies to developed positives. The imported fixture is
        // an undeveloped negative until this explicit conversion completes.
        store.perform(.convert)
        await store.awaitPreview()
        let steps = store.editPosition, group = UUID().uuidString
        let start = try #require(store.selectedAsset?.adjustments.exposure)
        for by in [0.1, 0.25, -0.05] {
            try await session.send("command", ["type": "speedEdit", "control": "exposure", "by": by, "group": group])
        }
        #expect(abs((store.selectedAsset?.adjustments.exposure ?? 0) - start - 0.3) < 1e-9 && store.editPosition == steps + 1)
        try await session.send("command", ["type": "speedEdit", "control": "exposure", "reset": true, "group": UUID().uuidString])
        #expect(store.selectedAsset?.adjustments.exposure == FilmAdjustments().exposure && store.editPosition == steps + 2)
        // The slider that shows what the key changed.
        let id = try #require(store.selectedAssetID)
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["saturation": 0.2]])
        #expect(store.selectedAsset?.adjustments.saturation == 0.2)
    }

    @Test func theNegativeUnderTheHistogram() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isSlide = true }
        #expect(session.bridge.snapshot().negative == nil)
        store.mutateSelectedAsset {
            $0.isSlide = false
            $0.isConverted = true
            $0.adjustments.negativeConversionMethod = .densityV1
        }
        let shown = try #require(session.bridge.snapshot().negative)
        try await session.send("command", ["type": "negative", "action": "toggle"])
        #expect(session.bridge.snapshot().negative?.isOpen == !shown.isOpen)
        let photo = store.selectedAsset
        try await session.send("command", ["type": "negative", "action": "stop"])
        #expect(store.selectedAsset == photo && session.bridge.snapshot().negative?.pending == nil)
    }

    @Test func theTestStripSendsItsNineCells() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store, start = try #require(store.selectedAsset?.adjustments)
        await store.awaitPreview()
        func strip(_ values: [String: Any]) async throws {
            #expect(try await session.send("command", values.merging(["type": "testStrip"]) { $1 })?["ok"] as? Bool == true)
        }
        func cell(_ values: TestStripValues, _ revision: Int) async throws -> Bool {
            let data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values)), rpc = UUID()
            try await session.send("preview", [
                "assetID": id.uuidString, "renderRevision": 0, "purpose": "cell0", "revision": revision,
                "maxDimension": 720, "original": false, "strip": data
            ], id: rpc)
            func answer() -> [String: Any]? { session.messages.first { $0["id"] as? String == rpc.uuidString } }
            for _ in 0..<800 where answer() == nil { try await Task.sleep(for: .milliseconds(5)) }
            return try #require(answer())["ok"] as? Bool == true
        }
        try await strip(["action": "open"])
        try await strip(["action": "step", "step": "large"])
        let state = try #require(session.bridge.snapshot().testStrip)
        #expect(state.cells.count == 9 && state.step == .large)
        #expect(try await cell(state.cells[5].values, 1))
        try await strip(["action": "move", "dx": 1])
        try await strip(["action": "take"])
        #expect(session.bridge.snapshot().testStrip?.values == state.cells[5].values)
        #expect(try await !cell(state.cells[3].values, 2), "no longer part of the strip")
        #expect(store.selectedAsset?.adjustments == start)
        try await strip(["action": "finish"])
        #expect(session.bridge.snapshot().testStrip == nil)
        #expect(store.selectedAsset?.adjustments.temperature == start.temperature - 500)
    }

    @Test func aPresetIsShownWithoutTouchingThePhoto() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        let photo = store.selectedAsset, steps = store.editPosition
        for (revision, purpose) in ["preset", "presetThumb"].enumerated() {
            let rpc = UUID()
            try await session.send("preview", [
                "assetID": id.uuidString, "purpose": purpose, "revision": revision, "maxDimension": 160, "original": false,
                "reference": "preset:" + store.builtInDevelopmentPresets[1].id.uuidString
            ], id: rpc)
            func answer() -> [String: Any]? { session.messages.first { $0["id"] as? String == rpc.uuidString } }
            for _ in 0..<800 where answer() == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(answer()?["ok"] as? Bool == true)
        }
        #expect(store.selectedAsset == photo && store.editPosition == steps)
        #expect(session.bridge.snapshot().preferences.presetPreview == true)
        try await session.send("command", ["type": "preferences", "values": ["presetPreview": false]])
        #expect(session.bridge.snapshot().preferences.presetPreview == false)
    }

    @Test func headroomAndTheSettingsOfTheAutomaticBalanceArrive() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.perform(.convert)
        await store.awaitPreview()
        func calibration() -> DensityCalibration? { store.asset(id: id)?.adjustments.densityCalibration }
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["densityCalibration": ["whiteHeadroom": 1.4]]])
        #expect(calibration()?.whiteHeadroom == 1.4 && calibration()?.isHeadroomAutomatic == nil)
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["densityCalibration": [String: Any]()]])
        #expect(calibration() == nil)
        let preferences = session.bridge.snapshot().preferences
        #expect(preferences.balancesColour == true && preferences.keepsQuietScenes == true)
        try await session.send("command", ["type": "preferences", "values": ["balancesColour": false, "keepsQuietScenes": false]])
        #expect(!store.balancesColour && !store.keepsQuietScenes)
        #expect(try await session.send("command", ["type": "rollHeadroom"])?["ok"] as? Bool == true)
    }

    @Test func aPhotoIsMatchedToTheOneInFront() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.perform(.convert)
        await store.awaitPreview()
        store.selectedAssetIDs = [id]
        #expect(store.perform(.virtualCopy))
        let copy = try #require(store.allAssets.first { $0.id != id }?.id)
        let start = try #require(store.asset(id: copy)?.adjustments.exposure)
        await store.selectAsset(id)
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["exposure": 0.5]])
        store.selectedAssetIDs = [id, copy]
        try await session.send("command", ["type": "match", "action": "open"])
        for _ in 0..<1_500 where session.bridge.snapshot().match?.changes != 1 { try await Task.sleep(for: .milliseconds(5)) }
        let state = try #require(session.bridge.snapshot().match)
        #expect(state.reference == id && state.frames.map(\.id) == [copy] && state.changes == 1)
        #expect(state.frames[0].picture != nil && state.frames[0].label.contains("+0."))
        for (revision, side) in ["before", "after"].enumerated() {
            let rpc = UUID()
            try await session.send("preview", [
                "assetID": copy.uuidString, "purpose": "match-" + side, "revision": revision, "renderRevision": 0,
                "maxDimension": 400, "original": false, "match": side
            ], id: rpc)
            func answer() -> [String: Any]? { session.messages.first { $0["id"] as? String == rpc.uuidString } }
            for _ in 0..<800 where answer() == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(answer()?["ok"] as? Bool == true)
        }
        try await session.send("command", ["type": "match", "action": "settings", "colour": false, "strength": 0.5])
        #expect(session.bridge.snapshot().match?.colour == false && session.bridge.snapshot().match?.strength == 0.5)
        try await session.send("command", ["type": "match", "action": "settings", "strength": 1])
        try await session.send("command", ["type": "match", "action": "apply"])
        #expect(session.bridge.snapshot().match == nil)
        // The same negative, so the same light is found again.
        #expect(abs((store.asset(id: copy)?.adjustments.exposure ?? 0) - 0.5) < 0.06)
        try await session.send("command", ["type": "undo"])
        #expect(store.asset(id: copy)?.adjustments.exposure == start)
    }

    /// A real render: the places are measured in it and grey afterwards.
    @Test func twoGreysAreSetOverTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.perform(.convert)
        await store.awaitPreview()
        try await session.send("command", ["type": "greyPair", "action": "open"])
        #expect(session.bridge.snapshot().greyPair?.points.isEmpty == true)
        let center = try #require(store.selectedFraming?.scanCenter)
        try await session.send("command", ["type": "greyPair", "action": "place", "point": ["x": center.x, "y": center.y]])
        #expect(session.bridge.snapshot().greyPair?.points.count == 1)
        try await session.send("command", ["type": "greyPair", "action": "nudge", "dx": 0.05, "dy": 0])
        #expect(session.bridge.snapshot().greyPair?.points.first != center)
        // The same place twice has one lightness.
        try await session.send("command", ["type": "greyPair", "action": "place", "point": ["x": center.x, "y": center.y]])
        try await session.send("command", ["type": "greyPair", "action": "move", "index": 0, "point": ["x": center.x, "y": center.y]])
        for _ in 0..<1_500 where session.bridge.snapshot().greyPair?.dark == nil { try await Task.sleep(for: .milliseconds(5)) }
        let state = try #require(session.bridge.snapshot().greyPair)
        #expect(state.isRefused && state.targets == 0 && !state.summary.isEmpty)
        try await session.send("command", ["type": "greyPair", "action": "discard"])
        #expect(session.bridge.snapshot().greyPair == nil && store.asset(id: id)?.adjustments.toneCurve == nil)
    }

    @Test func curveTargetReadsBeforeTheChosenCurve() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        func level(_ channel: String) async throws -> CurvePoint {
            let answer = try await session.send("curveTarget", [
                "id": id.uuidString, "x": 0.54, "y": 0.48, "channel": channel
            ])
            let data = try JSONSerialization.data(withJSONObject: #require(answer?["result"]))
            let target = try JSONDecoder().decode(CurveTarget.self, from: data)
            return target.points[target.index]
        }
        let red = try await level("red")
        let master = try await level("master")
        let down = [CurvePoint(0, 0), CurvePoint(1, 0.6)]
        store.setToneCurve(ToneCurve(master: down))
        let masterAfter = try await level("master")
        #expect(masterAfter.x == master.x && masterAfter.y < master.y)
        store.setToneCurve(ToneCurve(master: down, red: down))
        let redAfter = try await level("red")
        #expect(redAfter.x == red.x && redAfter.y < red.y)
        #expect(try await level("master").x < master.x)
    }

    @Test func foldedSectionsFollowTools() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        #expect(session.bridge.snapshot().preferences.foldedSections == [])
        let before = store.editPosition
        let folded = ["tone", "curve", "local", "dust"]
        try await session.send("command", ["type": "preferences", "values": ["foldedSections": folded]])
        #expect(session.bridge.snapshot().preferences.foldedSections == [.tone, .curve, .local, .dust])
        let saved = session.platform.defaults.stringArray(forKey: "JNLFoldedSections") ?? []
        #expect(Set(saved) == Set(folded))
        let restored = try Session()
        defer { restored.cleanup() }
        restored.platform.defaults.set(saved, forKey: "JNLFoldedSections")
        _ = try await restored.load()
        #expect(restored.bridge.store.foldedSections == store.foldedSections)
        store.beginHealSpotEditing()
        #expect(store.foldedSections == [.tone, .curve, .local])
        store.spatialEditingMode = .radialMask
        store.curveTool = .master
        #expect(session.bridge.snapshot().preferences.foldedSections == [.tone])
        #expect(session.platform.defaults.stringArray(forKey: "JNLFoldedSections") == ["tone"])
        #expect(store.editPosition == before)
        try await session.send("command", ["type": "preferences", "values": ["foldedSections": [String]()]])
        #expect(store.foldedSections.isEmpty)
    }

    @Test func scopePreferenceReachesClient() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        for scope in PhotoScope.allCases {
            try await session.send("command", ["type": "preferences", "values": ["photoScope": scope.rawValue]])
            #expect(session.bridge.snapshot().preferences.photoScope == scope)
        }
    }

    @Test func clippingToggleAndMeasuredShareReachTheClient() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        await session.bridge.store.awaitPreview()
        #expect(session.bridge.snapshot().preferences.showClipping == false)
        try await session.send("command", ["type": "preferences", "values": ["showClipping": true, "showHistogram": true]])
        let state = session.bridge.snapshot()
        #expect(state.preferences.showClipping == true && session.bridge.store.showsClippingOverlay)
        #expect(state.histogram?.clipping != nil)
        try await session.send("command", ["type": "preferences", "values": ["showClipping": true]])
        #expect(session.bridge.store.showsClippingOverlay)
        #expect(session.bridge.store.routeShortcut("j"))
        #expect(!session.bridge.store.showsClippingOverlay)
    }

    @Test func theMagnifiedCastReachesTheClientAndIsNotSaved() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        await store.awaitPreview()
        let revision = session.bridge.snapshot().renderRevisions[id.uuidString]
        #expect(session.bridge.snapshot().castView == nil)
        try await session.send("command", ["type": "castView", "on": true])
        try await session.send("command", ["type": "castView", "on": true])
        #expect(session.bridge.snapshot().castView == true)
        #expect(session.bridge.snapshot().renderRevisions[id.uuidString] == revision)
        try await session.send("command", ["type": "castView"])
        #expect(session.bridge.snapshot().castView == nil)
        try await session.send("command", ["type": "castView", "on": false])
        store.setMonochrome(true)
        #expect(try await session.send("command", ["type": "castView", "on": true])?["ok"] as? Bool == false)
    }

    @Test func snapshotCommandsAnswerPromptsAndReachTheLibrary() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        let revision = session.bridge.snapshot().renderRevisions[id.uuidString]
        #expect(session.bridge.snapshot().enabledCommands?.contains("saveSnapshot") == true)
        try await session.send("command", ["type": "snapshot", "action": "save"])
        let prompt = try #require(session.messages.last { $0["event"] as? String == "studio.prompt" }?["payload"] as? [String: Any])
        try await session.send("respond", ["id": try #require(prompt["id"] as? String), "text": "A"])
        let snapshot = try #require(store.selectedSnapshots.first)
        #expect(snapshot.name == "A")
        // A snapshot is not an edit, so no tile or preview renders again.
        #expect(session.bridge.snapshot().renderRevisions[id.uuidString] == revision)
        #expect(session.bridge.snapshot().enabledCommands?.contains("applySnapshot." + snapshot.id.uuidString) == true)
        store.setExposure(1.5)
        try await session.send("command", ["type": "snapshot", "action": "apply", "id": snapshot.id.uuidString])
        #expect(store.selectedAsset?.adjustments == snapshot.adjustments)
        let unknown = try await session.send("command", ["type": "snapshot", "action": "apply", "id": UUID().uuidString])
        #expect(unknown?["ok"] as? Bool == false)
        try await session.send("command", ["type": "snapshot", "action": "delete", "id": snapshot.id.uuidString])
        #expect(store.selectedSnapshots.isEmpty)
    }

    @Test func comparisonPixelsLineUpWithTheDevelopedPicture() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        try await session.send("command", ["type": "convert"])
        await store.awaitPreview()
        store.setPreserveSprockets(false)
        await store.awaitPreview(settlingEdit: true)
        let snapshot = try #require(store.saveSnapshot(named: "A"))
        func compare(_ reference: String, _ revision: Int, _ extra: [String: Any] = [:]) async throws -> [String: Any]? {
            let rpc = UUID()
            var params: [String: Any] = ["assetID": id.uuidString, "purpose": "compare", "revision": revision,
                                         "maxDimension": 96, "original": false, "reference": reference]
            params.merge(extra) { $1 }
            try await session.send("preview", params, id: rpc)
            func answer() -> [String: Any]? { session.messages.first { $0["id"] as? String == rpc.uuidString } }
            for _ in 0..<500 where answer() == nil { try await Task.sleep(for: .milliseconds(10)) }
            return answer()
        }
        for (index, reference) in ["original", "snapshot:" + snapshot.uuidString,
                                   "preset:" + store.allDevelopmentPresets[0].id.uuidString].enumerated() {
            #expect(try await compare(reference, index)?["ok"] as? Bool == true)
            let asset = try #require(store.selectedAsset)
            let render = try #require(store.comparisonRender(ComparisonReference(token: reference), for: asset))
            let image = try await store.comparisonImage(render, maxDimension: 96)
            let preview = try #require(store.previewImage)
            // The aperture is rounded inwards when it is cut after the
            // development and outwards when it frames the scan: one source
            // pixel per edge, visible only because this scan has 96 of them.
            #expect(abs(image.width - preview.width) <= 2 && abs(image.height - preview.height) <= 2,
                    "\(reference) \(image.width)x\(image.height) for \(preview.width)x\(preview.height)")
        }
        // A revision that is one edit behind is still good: the other side did not change.
        #expect(try await compare("original", 10, ["renderRevision": -1])?["ok"] as? Bool == true)
        #expect(try await compare("original", 11, ["region": ["x": 0, "y": 0, "width": 0.5, "height": 0.5]])?["ok"] as? Bool == true)
        // The developed side is the preview itself, also in parts.
        #expect(try await compare("current", 14)?["ok"] as? Bool == true)
        #expect(try await compare("current", 15, ["region": ["x": 0.5, "y": 0.5, "width": 0.5, "height": 0.5]])?["ok"] as? Bool == true)
        #expect(try await compare("snapshot:" + UUID().uuidString, 12)?["ok"] as? Bool == false)
        #expect(try await compare("nonsense", 13)?["ok"] as? Bool == false)
    }
}

extension DarkroomTests {
    @Test func maskOverlayAndSampleUseTheUnadjustedInput() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let asset = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        await store.renderSelectedPreview()
        store.addRadialLocalAdjustment()
        let id = try #require(store.selectedLocalAdjustmentID)
        store.editMaskPart { $0.kind = .linear }
        store.addMaskPart(subtract: true)
        #expect(store.selectedLocalAdjustment?.parts.count == 2)
        #expect(store.selectedPart?.subtract == true)
        store.setMaskAmount(0.6)
        store.invertMask(true)
        await store.awaitPreview()
        let overlay = try await store.maskPreview(for: id, source: false)
        let pixels = try store.pipeline.raster(overlay)
        #expect(pixels.rgba[0] <= 154)
        #expect(pixels.color(pixels.width / 2, pixels.height / 2).red > 0.5)
        store.editMaskPart { $0.kind = .color }
        await store.awaitPreview()
        await store.sampleMask(at: .center)
        let sample = try #require(store.selectedPart?.sample)
        store.setLocalExposure(2)
        await store.awaitPreview()
        await store.sampleMask(at: .center)
        #expect(store.selectedPart?.sample == sample)
        try await session.send("preview", [
            "assetID": asset.uuidString, "purpose": "maskCoverage", "maskID": id.uuidString,
            "revision": 401, "original": false, "maxDimension": 512
        ])
        for _ in 0..<200 where !session.frames.contains(401) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.frames.contains(401))
    }
}

extension DarkroomTests {
    @Test func perspectiveCornersCrossTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let asset = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset { $0.isConverted = true }
        await store.renderSelectedPreview()
        try await session.send("command", ["type": "crop", "action": "open", "id": asset.uuidString])
        await store.awaitPreview()
        let corners = [["x": 0.28, "y": 0.3], ["x": 0.72, "y": 0.3], ["x": 0.75, "y": 0.7], ["x": 0.25, "y": 0.7]]
        let response = try await session.send("command", ["type": "crop", "action": "perspective", "id": asset.uuidString, "corners": corners])
        #expect(response?["ok"] as? Bool == true)
        #expect(store.spatialEditingMode == .none)
        #expect(store.selectedAsset?.adjustments.crop != nil)
        #expect(store.selectedAsset?.adjustments.hasGeometryCorrection == true)
    }
}
