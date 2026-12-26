import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// A locked photo keeps its look, whichever command is used.
@Suite(.serialized)
@MainActor
struct LockTests {
    /// Everything stored that decides how a photo looks.
    private func look(_ store: LibraryStore, _ id: UUID) throws -> String {
        var asset = try #require(store.asset(withID: id))
        asset.isLocked = nil
        asset.trashedAt = nil
        asset.isFavorite = false
        asset.rating = 0
        asset.colorLabel = 0
        asset.snapshots = nil
        asset.lastExport = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(asset), as: UTF8.self)
    }

    private static let cube = ColorLook(name: "暖调", sourceFilename: "warm.cube", cube: try! CubeLUT(
        title: "A", size: 2, values: Array(repeating: RGBValue(red: 0.5, green: 0.4, blue: 0.2), count: 8)
    ))

    /// Finished photos, so that every command has something to change.
    private func library(_ names: [String] = ["A.png", "B.png", "C.png"]) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names, looks: [Self.cube]) { assets in
            for index in assets.indices {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = DensityStatistics(
                    filmBaseLinear: .init(red: 0.7, green: 0.4, blue: 0.2),
                    maximumDensityLinear: .init(red: 0.05 * Double(index + 1), green: 0.03, blue: 0.02),
                    apertureSampleCount: 1_000, filmBaseSampleCount: 200, filmBaseSource: .filmBorder,
                    apertureHighlightLinear: .init(red: 0.1, green: 0.06, blue: 0.03)
                )
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.straightenDegrees = 1
                assets[index].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.1, y: 0.1, width: 0.6, height: 0.6))
                assets[index].adjustments.neutralWhiteBalance = NeutralWhiteBalance(
                    point: .init(x: 0.5, y: 0.5), sampledColor: .init(red: 0.5, green: 0.4, blue: 0.3), gains: .init(red: 0.9, green: 1, blue: 1.1))
                assets[index].adjustments.healSpots = [HealSpot(points: [.init(x: 0.3, y: 0.3)], source: .init(x: 0.5, y: 0.5))]
            }
        }
        library.store.frameSearchDelay = .milliseconds(1)
        return library
    }

    private func settle(_ store: LibraryStore) async throws {
        for _ in 0..<3000 where store.isBatchRunning || !store.pendingHealSpots.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await store.levelTask?.value
        await store.frameSearchTask?.value
        await store.awaitPreview()
    }

    private typealias Step = (name: String, run: @MainActor (LibraryStore) -> Void)

    /// Every step that changes one photo or the selection.
    private var steps: [Step] {
        let point = NormalizedPoint(x: 0.4, y: 0.4)
        return [
            ("exposure", { $0.setExposure(1.5) }), ("contrast", { $0.setContrast(0.3) }), ("highlights", { $0.setHighlights(0.3) }),
            ("shadows", { $0.setShadows(0.3) }), ("whites", { $0.setWhites(0.3) }), ("blacks", { $0.setBlacks(0.3) }),
            ("temperature", { $0.setTemperature(0.3) }), ("tint", { $0.setTint(0.3) }), ("skin", { $0.setSkinProtection(0.7) }),
            ("grading", { $0.setColorGradeAmount(0.4, range: .shadows) }), ("section", { $0.toggleSection(.tone) }),
            ("method", { $0.setNegativeConversionMethod($0.selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1 ? .adaptiveLegacy : .densityV1) }),
            ("sprockets", { $0.setPreserveSprockets(!($0.selectedAsset?.adjustments.preserveSprockets ?? true)) }), ("remove balance", { $0.clearNeutralWhiteBalance() }),
            ("headroom", { $0.setWhiteHeadroom(1.3) }), ("grade", { $0.setPaperGrade(3.5) }),
            ("monochrome", { $0.setMonochrome(true) }), ("curve", { $0.setToneCurve(CurveStyle.allCases.map { ToneCurve(master: $0.points) }.first { !$0.isNeutral }!) }),
            ("fine tuning", { $0.perform(StudioCommand.fineTuning[0]) }),
            ("clockwise", { $0.perform(.rotateRight) }), ("flip", { $0.perform(.flip) }), ("straighten", { $0.setStraighten(4) }),
            ("keystone", { $0.setKeystoneVertical(0.2) }), ("clear geometry", { $0.resetGeometryCorrection() }),
            ("crop", { $0.toggleCropEditing(); $0.setCrop(FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.2, y: 0.2, width: 0.3, height: 0.3))) }),
            ("film format", { $0.setCropAspect(.film67) }),
            ("clear crop", { $0.resetCrop() }), ("aperture", { $0.setManualAperture(.init(x: 0.2, y: 0.2, width: 0.5, height: 0.5)) }),
            ("mask", { $0.addRadialLocalAdjustment() }), ("edges", { $0.perform(.burnEdges) }),
            ("heal", { $0.toggleHealSpotEditing(); $0.addHealSpot(points: [point]) }), ("remove repairs", { $0.removeHealSpots(detectedOnly: false) }),
            ("preset", { store in store.applyDevelopmentPreset(store.allDevelopmentPresets.first { $0.adjustments.exposure != 0 || $0.adjustments.contrast != 0 }!.id) }),
            ("look", { $0.applyColorLook(Self.cube.id) }), ("reset", { $0.perform(.reset) }),
            ("slide", { $0.perform(.treatAsSlide) }), ("black and white", { $0.perform(.treatAsBlackAndWhite) }),
            ("convert", { $0.convertSelected() }), ("measure", { $0.reanalyzeSelectedFilm() }),
        ]
    }

    @Test func everyStepLeavesALockedPhotoAlone() async throws {
        for step in steps {
            let library = try await library()
            defer { library.close() }
            let store = library.store, ids = store.rolls[0].assets.map(\.id)
            // The step does something, so that it is worth trying.
            store.setLocked(true, [ids[1]])
            store.selectedAssetIDs = [ids[0], ids[1]]
            store.linkDevelopment = true
            let free = try look(store, ids[0]), locked = try look(store, ids[1])
            step.run(store)
            try await settle(store)
            // Developing is for those that are not done yet.
            if step.name != "convert" { #expect(try look(store, ids[0]) != free, "\(step.name) changes nothing") }
            #expect(try look(store, ids[1]) == locked, "\(step.name) in a selection")

            // On its own.
            store.finishSpatialEditing(silent: true)
            await store.selectAsset(ids[1])
            try await library.settle()
            let position = store.editPosition
            store.statusNotice = .empty
            step.run(store)
            let said = store.statusNotice.parts.first?.key
            #expect(said == nil || said == "studio.photoLocked", "\(step.name) says \(said ?? "")")
            try await settle(store)
            #expect(try look(store, ids[1]) == locked, "\(step.name) on the photo itself")
            #expect(store.editPosition == position, "\(step.name) left an undo step")
        }
    }

    /// New commands are covered as soon as they are in the list.
    @Test func noCommandOfTheMenusChangesALockedPhoto() async throws {
        let first = try await library()
        let commands = first.store.commands.filter {
            // These take back the lock, or the photo itself.
            ![.lock, .undo, .redo, .emptyTrash].contains($0)
        }
        first.close()
        #expect(commands.count > 100)
        var library = try await library(), used = 0
        for command in commands {
            if used == 25 { library.close(); library = try await self.library(); used = 0 }
            used += 1
            let store = library.store, ids = store.rolls[0].assets.map(\.id)
            guard ids.count == 3, store.activeRolls.count == 1 else { used = 25; continue }
            store.setLocked(true, [ids[1]])
            for selection in [[ids[1]], [ids[0], ids[1]]] {
                // A new album opens empty: back to the roll of the photos.
                await store.selectRoll(store.rolls[0].id)
                await store.selectAsset(selection[0])
                store.selectedAssetIDs = Set(selection)
                try await library.settle()
                let locked = try look(store, ids[1])
                library.platform.answers = ["x"]
                store.perform(command)
                store.perform(command, source: .photo(ids[1]))
                store.perform(command, source: .roll(store.rolls[0].id))
                try await settle(store)
                if store.asset(withID: ids[1]) != nil { #expect(try look(store, ids[1]) == locked, "\(command)") }
                store.finishSpatialEditing(silent: true)
                if store.match != nil { store.endMatch() }
                store.endLevel()
                if store.lightbox != nil { store.perform(.lightbox) }
                store.clearLibraryFilter()
                if store.asset(withID: ids[1])?.trashedAt != nil || store.rolls[0].removedAt != nil { used = 25; break }
            }
        }
        library.close()
    }

    @Test func aSelectionSaysWhatItSkippedAndLeadsThere() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        store.selectedAssetIDs = [ids[1], ids[2]]
        store.perform(.lock)
        #expect(store.isSelectionLocked && store.statusNotice.text == "已锁定 2 张的显影")
        #expect(store.title(for: .lock) == "解锁显影")
        store.selectedAssetIDs = Set(ids)
        #expect(store.title(for: .lock) == "锁定显影")
        store.perform(.rotateRight)
        #expect(store.rolls[0].assets.map { $0.adjustments.rotationQuarterTurns ?? 0 } == [1, 0, 0])
        #expect(store.statusNotice.text == "已顺时针旋转，跳过 2 张锁定的照片" && store.exportNotice == .locked)
        store.followExportNotice()
        #expect(store.selectedAssetIDs == [ids[1], ids[2]] && store.isSelectionLocked)
        // Nothing left to change: the reason, and a way out.
        #expect(!store.canPerform(.rotateRight) && !store.canPerform(.reset) && store.canPerform(.lock))
        #expect(store.refusal(of: .crop)?.parts.first?.key == "studio.photoLocked")
        store.setExposure(2)
        #expect(store.statusNotice.parts.first?.key == "studio.photoLocked" && store.exportNotice == .unlock)
        store.followExportNotice()
        #expect(store.rolls[0].assets.map { $0.isLocked } == [nil, nil, nil] && store.statusNotice.text == "已解锁 2 张")
        store.perform(.undo)
        #expect(store.rolls[0].assets.map { $0.isLocked } == [nil, true, true])
        store.perform(.undo)
        store.perform(.undo)
        #expect(store.rolls[0].assets.map { $0.isLocked } == [nil, nil, nil])
    }

    @Test func aLockedVersionProtectsWhatTheVersionsShare() async throws {
        let library = try await library(["A.png"])
        defer { library.close() }
        let store = library.store, master = library.asset.id
        store.perform(.lock)
        store.perform(.virtualCopy)
        try await library.settle()
        let copy = library.asset.id
        #expect(copy != master && library.asset.isLocked == nil)
        let locked = try look(store, master), crop = library.asset.adjustments.crop
        store.setExposure(1)
        #expect(library.asset.adjustments.exposure == 1)
        #expect(!store.canPerform(.rotateRight) && !store.canPerform(.crop) && !store.canPerform(.treatAsSlide))
        #expect(store.refusal(of: .crop)?.parts.first?.key == "studio.versionLocked")
        #expect(store.framingEditingDisabled && !store.inspectorEditingDisabled)
        store.setStraighten(5)
        store.resetCrop()
        store.setCropAspect(.film67)
        #expect(library.asset.adjustments.crop == crop && library.asset.adjustments.straightenDegrees == 1)
        #expect(store.statusNotice.parts.first?.key == "studio.versionLocked")
        // Even what gets past the commands.
        store.mutateAsset(copy) { $0.adjustments.crop = nil; $0.adjustments.contrast = 0.2 }
        #expect(library.asset.adjustments.crop == crop && library.asset.adjustments.contrast == 0.2)
        store.mutateAsset(master) { $0.adjustments.exposure = 3; $0.filmAnalysis = nil; $0.rating = 4 }
        #expect(store.asset(withID: master)?.rating == 4)
        #expect(try look(store, master) == locked)
    }

    @Test func stepsOfARollThatCannotLeaveOnePhotoOutAreRefused() async throws {
        let library = try await DarkroomLibrary(["A.dng", "B.dng"], looks: [Self.cube]) { assets in
            for index in assets.indices {
                assets[index].rawSourceOrientation = .sensor
                assets[index].rawEXIFOrientation = 6
                assets[index].adjustments.colorLookID = Self.cube.id
            }
        }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0], id = roll.assets[1].id
        let policy = roll.resolvedRAWOrientationPolicy
        store.setLocked(true, [id])
        let locked = try look(store, id), position = store.editPosition
        store.setRAWOrientationPolicy(policy == .camera ? .ignore : .camera, for: roll.id)
        #expect(store.rolls[0].resolvedRAWOrientationPolicy == policy && store.statusNotice.parts.first?.key == "studio.rollLocked")
        store.deleteColorLook(Self.cube)
        #expect(store.customColorLooks.count == 1 && store.editPosition == position && store.exportNotice == .locked)
        #expect(try look(store, id) == locked)
        // Reversal film for the rest of the roll.
        store.perform(.treatAsSlide, source: .roll(roll.id))
        #expect(store.rolls[0].kind == .slide && store.rolls[0].assets.map(\.filmKind) == [.slide, .negative])
        #expect(store.statusNotice.parts.last?.key == "studio.leftLocked" && !store.canPerform(.treatAsSlide, source: .roll(roll.id)))
        #expect(try look(store, id) == locked)
        store.setLocked(false, [id])
        store.deleteColorLook(Self.cube)
        #expect(store.customColorLooks.isEmpty)
    }

    @Test func snapshotsMarksFiltersAndTheFile() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, id = library.asset.id
        #expect(try !String(contentsOf: library.root.appendingPathComponent("library.json"), encoding: .utf8).contains("isLocked"))
        let early = try #require(store.saveSnapshot(named: "早"))
        store.setExposure(1)
        store.perform(.lock)
        #expect(store.inspectorEditingDisabled && !store.snapshotEditingDisabled)
        #expect(store.saveSnapshot(named: "完成") != nil)
        store.applySnapshot(early)
        #expect(library.asset.adjustments.exposure == 1)
        store.perform(.rate(5))
        store.perform(.favorite)
        #expect(library.asset.rating == 5 && library.asset.isFavorite)
        #expect(try library.saved()[0].isLocked == true)
        store.libraryFilter.lockedOnly = true
        #expect(store.filteredAssets.map(\.id) == [id] && store.libraryFilter.isActive && store.libraryFilter.activeCount == 1)
        store.clearLibraryFilter()
        for text in ["is:locked", "状态:锁定"] {
            store.searchText = text
            #expect(store.filteredAssets.map(\.id) == [id])
        }
        store.searchText = ""
        store.perform(.lock)
        #expect(try library.saved()[0].isLocked == nil)
        #expect(try !String(contentsOf: library.root.appendingPathComponent("library.json"), encoding: .utf8).contains("isLocked"))
    }

    @Test func onlyDevelopedPhotosCanBeLocked() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].isConverted = false }
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.lock) && store.refusal(of: .lock)?.parts.first?.key == "studio.convertFirst")
        store.selectedAssetIDs = Set(store.rolls[0].assets.map(\.id))
        store.perform(.lock)
        #expect(store.rolls[0].assets.map { $0.isLocked } == [nil, true])
        #expect(store.statusNotice.text == "已锁定 1 张的显影，1 张还没有去色罩，没有锁定")
        store.perform(.convert)
        for _ in 0..<3000 where store.isBatchRunning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.rolls[0].assets[0].isConverted)
    }
}
