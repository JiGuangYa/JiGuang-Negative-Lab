import Foundation
import JNLCore
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct PrintMapBridgeTests {
    /// The renderer is the judge: what a hard mask changes in the finished
    /// picture is exactly the area on the page.
    @Test func areasLieWhereTheMaskWorks() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store, engine = store.exportPipeline
        store.mutateSelectedAsset { $0.markDeveloped() }
        for _ in 0..<400 where store.filmAnalysis == nil || store.isRendering { try await Task.sleep(for: .milliseconds(5)) }
        func finished(_ asset: FilmAsset) async throws -> PrintRaster {
            try engine.raster(try await engine.thumbnail(for: asset, colorLook: nil, flatFieldProfile: nil, rollDensityReference: nil, maxDimension: 96))
        }
        let shapes: [(inout FilmAdjustments) -> Void] = [
            { _ in },
            { $0.crop = FrameCrop(rect: NormalizedRect(x: 0.2, y: 0.1, width: 0.6, height: 0.7)) },
            { $0.rotationQuarterTurns = 1 },
            { $0.isHorizontallyFlipped = true },
            {
                $0.rotationQuarterTurns = 3
                $0.isHorizontallyFlipped = true
                $0.geometryOrder = .scanFirst
                $0.straightenDegrees = 6
                $0.crop = FrameCrop(rect: NormalizedRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6))
            }
        ]
        for (index, shape) in shapes.enumerated() {
            store.mutateSelectedAsset {
                $0.adjustments = .neutral
                $0.adjustments.preserveSprockets = false
                shape(&$0.adjustments)
            }
            var asset = try #require(store.selectedAsset)
            asset.filmAnalysis = store.filmAnalysis
            let plain = try await finished(asset)
            asset.adjustments.localAdjustments = [RadialLocalAdjustment(
                mask: RadialMask(center: NormalizedPoint(x: 0.42, y: 0.56), radiusX: 0.2, radiusY: 0.16, feather: 0),
                tone: LocalToneAdjustment(exposure: -4))]
            let burned = try await finished(asset)
            let area = try #require(store.printMapAreas(for: asset).first?.area)
            let weight = try #require(area.weight)
            func isIn(_ x: Int, _ y: Int) -> Bool {
                weight((Double(x) + 0.5) / Double(plain.width), (Double(y) + 0.5) / Double(plain.height)) >= 0.5
            }
            var wrong = 0, inside = 0
            for y in 2..<plain.height - 2 {
                for x in 2..<plain.width - 2 {
                    let here = isIn(x, y)
                    // The small scan is enlarged, which softens the outline, and black stays black.
                    guard (-2...2).allSatisfy({ dy in (-2...2).allSatisfy { isIn(x + $0, y + dy) == here } }),
                          plain.color(x, y).green > 0.05 else { continue }
                    let changed = abs(plain.color(x, y).green - burned.color(x, y).green) > 0.02
                    if here { inside += 1 }
                    if here != changed { wrong += 1 }
                }
            }
            #expect(inside > 100 && wrong == 0, "shape \(index): \(wrong) of \(inside)")
        }
    }

    @Test func thePanelOverTheBridge() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        #expect(try await session.send("command", ["type": "printMap", "action": "open"])?["ok"] as? Bool == false)
        #expect(try await session.send("command", ["type": "burnEdges"])?["ok"] as? Bool == false)
        store.mutateSelectedAsset { $0.markDeveloped() }
        let mask = UUID()
        #expect(try await session.send("command", ["type": "burnEdges", "id": mask.uuidString])?["ok"] as? Bool == true)
        #expect(store.selectedAsset?.adjustments.localAdjustments?.map(\.id) == [mask])
        #expect(try await session.send("command", ["type": "printMap", "action": "open"])?["ok"] as? Bool == true)
        let page = try #require(session.bridge.snapshot().printMap)
        #expect(page.assetID == id && page.lines.count == 1 && page.lines[0].action[0].key == "printmap.burn" && page.lines[0].action[0].arguments == ["+⅓"])
        try await session.send("command", ["type": "printMap", "action": "edit", "settings": ["seconds": 30, "format": "pdf"]])
        #expect(session.bridge.snapshot().printMapSettings == PrintMapSettings(seconds: 30, format: .pdf))
        #expect(session.bridge.snapshot().printMap?.revision == 1)
        try await session.send("preview", ["assetID": id.uuidString, "revision": 1, "original": false, "maxDimension": 594, "purpose": "printMap", "printMap": true])
        for _ in 0..<400 where session.sizes["printMap"] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.sizes["printMap"] == [420, 594])
        try await session.send("command", ["type": "printMap", "action": "close"])
        #expect(session.bridge.snapshot().printMap == nil)
    }
}
