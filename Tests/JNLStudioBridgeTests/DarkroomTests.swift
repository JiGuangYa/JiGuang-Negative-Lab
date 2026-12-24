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
