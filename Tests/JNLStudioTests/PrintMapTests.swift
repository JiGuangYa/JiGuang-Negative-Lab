import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct PrintMapStoreTests {
    private static func mask(_ exposure: Double, contrast: Double = 0, amount: Double? = nil, enabled: Bool = true,
                             components: [MaskComponent]? = nil, at x: Double = 0.5, radius: Double = 0.2) -> RadialLocalAdjustment {
        RadialLocalAdjustment(name: "蒙版", isEnabled: enabled,
                              mask: RadialMask(center: NormalizedPoint(x: x, y: 0.5), radiusX: radius, radiusY: radius, feather: 0.4),
                              tone: LocalToneAdjustment(exposure: exposure, contrast: contrast, saturation: 0.5),
                              components: components, amount: amount)
    }

    private func set(_ store: LibraryStore, _ masks: [RadialLocalAdjustment]?) {
        store.mutateSelectedAsset { $0.adjustments.localAdjustments = masks }
    }

    @Test func listsWhatAMaskAsksOfThePaper() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.printMap) && store.refusal(of: .printMap)?.parts.first?.key == "studio.printMapNothing")
        // Colour alone, a switched off mask and one without strength change nothing.
        set(store, [Self.mask(0), Self.mask(-1, enabled: false), Self.mask(-1, amount: 0)])
        #expect(!store.canPerform(.printMap))
        set(store, [
            Self.mask(-1), Self.mask(1, amount: 0.5), Self.mask(0, contrast: 0.2), Self.mask(-0.5, components: [MaskComponent(kind: .luminance)]),
            Self.mask(-0.5, at: 0, radius: 0.08), Self.mask(-0.3, components: [MaskComponent(kind: .linear)])
        ])
        #expect(store.canPerform(.printMap) && store.perform(.printMap))
        let session = try #require(store.printMap)
        let lines = session.lines
        #expect(lines.map { $0.action.parts[0].key } == ["burn", "dodge", "unchanged", "burn", "burn"].map { "printmap." + $0 })
        #expect(lines[0].action.text.contains("+1") && lines[0].time.parts[0].key == "printmap.longer" && lines[0].time.parts[0].arguments == ["10.0"])
        #expect(lines[1].action.text.contains("−½") && lines[1].time.parts[0].key == "printmap.shorter" && lines[1].time.parts[0].arguments == ["2.9"])
        #expect(lines[2].contrast == "+20" && lines[2].time.text == "—")
        #expect(!lines[3].isByHand && lines[3].time.parts[0].key == "printmap.impossible")
        #expect(lines.last?.softness.parts[0].key == "printmap.gradient" && lines[0].softness.text == "40%")

        store.setPrintMap(PrintMapSettings(seconds: 20, format: .pdf))
        #expect(store.printMap?.lines[0].time.parts[0].arguments == ["20.0"] && store.printMap?.revision == 1)
        store.endPrintMap()
        #expect(store.printMap == nil)
        // Remembered for the next time.
        #expect(LibraryStore.storedPrintMapSettings(library.platform.defaults) == PrintMapSettings(seconds: 20, format: .pdf))
        store.mutateSelectedAsset { $0.isSlide = true }
        #expect(!store.canPerform(.printMap) && store.refusal(of: .printMap)?.parts.first?.key == "studio.notForSlides")
    }

    @Test func oldExposureCountsAsMoreLight() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        var old = Self.mask(-0.5)
        old.tone.exposureModel = .encodedLegacy
        set(library.store, [old])
        let areas = library.store.printMapAreas(for: library.asset)
        #expect(areas.map(\.area.sixths) == [7])
    }

    @Test func savesAPageAndLeavesThePhotoAlone() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        set(store, [Self.mask(-0.5)])
        let before = library.asset
        store.perform(.printMap)
        let picture = try await store.printMapImage(maxDimension: 594)
        #expect(picture.size.width == 420 && picture.size.height == 594)
        let png = library.root.appendingPathComponent("Map")
        await store.savePrintMap(to: png)?.value
        let saved = try #require(store.printMap?.file)
        #expect(saved.lastPathComponent == "Map.png" && store.printMap?.isBusy == false && store.showingError == nil)
        #expect(try Data(contentsOf: saved).prefix(4) == Data([0x89, 0x50, 0x4e, 0x47]))
        store.revealPrintMap()
        #expect(library.platform.revealed == saved)
        store.setPrintMap(PrintMapSettings(format: .pdf))
        #expect(store.printMap?.file == nil)
        #expect(library.asset == before && !library.history.canUndo)

        // A folder that is gone is said, and the panel can be used again.
        await store.savePrintMap(to: library.root.appendingPathComponent("gone/Map.pdf"))?.value
        #expect(store.printMap?.file == nil && store.printMap?.isBusy == false && store.showingError != nil)
    }

    @Test func burnsTheEdgesOfAllSelectedPhotosInOneStep() async throws {
        let crop = FrameCrop(rect: NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1))
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            assets[1].adjustments.crop = crop
            var found = FilmAnalysis.fallback
            found.aperture = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            assets[1].filmAnalysis = found
            assets[2].isConverted = false
            assets[3].adjustments.localAdjustments = (0..<8).map { _ in Self.mask(0.1) }
        }
        defer { library.close() }
        let store = library.store
        store.perform(.selectAll)
        #expect(store.canPerform(.burnEdges))
        let before = store.rolls
        store.perform(.burnEdges)
        let assets = store.rolls[0].assets
        #expect(assets.map { $0.adjustments.resolvedLocalAdjustments.count } == [1, 1, 0, 8])
        let first = try #require(assets[0].adjustments.localAdjustments?.first), second = try #require(assets[1].adjustments.localAdjustments?.first)
        #expect(first.inverted == true && first.tone.exposure == -0.3 && first.isEnabled)
        let shown = store.selectedAsset?.adjustments.localAdjustments?.last?.id
        #expect(shown == nil || store.selectedLocalAdjustmentID == shown || store.selectedAssetID == assets[3].id)
        #expect(abs(first.mask.center.x - 0.5) < 0.01 && second.mask.center.x > 0.6 && second.mask.radiusX < first.mask.radiusX * 0.6)
        #expect(abs(second.mask.radiusY - first.mask.radiusY) < 0.01)
        // On the finished picture: nothing in the middle, everything in the corners.
        for asset in assets.prefix(2) {
            let weight = try #require(store.printMapAreas(for: asset).first?.area.weight)
            #expect(weight(0.5, 0.5) == 0 && weight(0.001, 0.001) > 0.98 && weight(0.999, 0.999) > 0.98 && weight(0.5, 0.02) > 0.5)
        }
        library.history.undo()
        #expect(store.rolls[0].assets == before[0].assets)
        #expect(!library.history.canUndo)
    }

    @Test func fullPhotosTakeNoMoreEdges() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        set(library.store, (0..<8).map { _ in Self.mask(0.1) })
        #expect(!library.store.canPerform(.burnEdges) && library.store.refusal(of: .burnEdges)?.parts.first?.key == "studio.maskLimit")
        library.store.mutateSelectedAsset { $0.isConverted = false }
        #expect(library.store.refusal(of: .burnEdges)?.parts.first?.key == "studio.convertFirst")
    }
}
