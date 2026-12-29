import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// What the hand expects: the everyday movements of someone who scans, culls
/// and prints film. Each test is one habit; docs/usability.md lists them.
@Suite(.serialized)
@MainActor
struct HabitTests {
    private let canvas = CGSize(width: 600, height: 400)

    private func close(_ lhs: Double, _ rhs: Double, _ tolerance: Double = 1e-6) -> Bool { abs(lhs - rhs) <= tolerance }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> NormalizedRect {
        NormalizedRect(x: x, y: y, width: width, height: height)
    }

    private func cropping(_ aspect: CropAspectPreset = .free, _ area: NormalizedRect = .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
                          _ body: (LibraryStore, DarkroomLibrary) async throws -> Void) async throws {
        let library = try await DarkroomLibrary { assets in
            assets[0].adjustments.crop = FrameCrop(aspect: aspect, orientation: .landscape, rect: area)
        }
        defer { library.close() }
        #expect(library.store.routeShortcut("r") && library.store.spatialEditingMode == .crop)
        try await library.settle()
        try await body(library.store, library)
    }

    private func drag(_ store: LibraryStore, from start: CGPoint, to end: CGPoint, keepsShape: Bool = false, fromCenter: Bool = false) {
        let crop = store.currentCrop.rect
        let shown = CGRect(origin: CGPoint(x: crop.x * canvas.width, y: crop.y * canvas.height),
                           size: CGSize(width: crop.width * canvas.width, height: crop.height * canvas.height))
        let drag = store.cropDrag(store.cropDragTarget(at: start, rect: shown), from: start)
        store.dragCrop(drag, to: end, canvas: canvas, keepsShape: keepsShape, fromCenter: fromCenter)
    }

    // MARK: Crop

    @Test func aCropEdgeKeepsItsDistanceToThePointer() async throws {
        try await cropping { store, _ in
            // Grabbed 6 pt outside the left edge at x = 120, moved 30 pt right.
            drag(store, from: CGPoint(x: 114, y: 150), to: CGPoint(x: 144, y: 150))
            let crop = store.currentCrop.rect
            #expect(close(crop.x, 0.25) && close(crop.x + crop.width, 0.8), "\(crop)")
            #expect(close(crop.y, 0.2) && close(crop.height, 0.6), "the other axis stays")
        }
    }

    @Test func aFixedRatioFollowsTheHandOnBothAxes() async throws {
        try await cropping(.square, rect(0.2, 0.2, 0.4, 0.6)) { store, _ in
            // Straight down from the bottom right corner makes it grow too.
            let start = store.currentCrop.rect
            drag(store, from: CGPoint(x: (start.x + start.width) * 600, y: 320), to: CGPoint(x: (start.x + start.width) * 600, y: 380))
            let crop = store.currentCrop.rect
            #expect(crop.height > 0.7 && close(crop.width * store.cropFrameAspect, crop.height), "\(crop)")
            #expect(close(crop.x, start.x) && close(crop.y, start.y), "the opposite corner stays")
        }
        try await cropping(.square, rect(0.3, 0.2, 0.4, 0.6)) { store, _ in
            // An edge grows around the middle of the opposite one.
            drag(store, from: CGPoint(x: 300, y: 320), to: CGPoint(x: 300, y: 280))
            let crop = store.currentCrop.rect
            #expect(close(crop.height, 0.5) && close(crop.x + crop.width / 2, 0.5) && close(crop.y, 0.2), "\(crop)")
        }
    }

    @Test func shiftKeepsTheShapeAndOptionTheCentreOfAFreeCrop() async throws {
        try await cropping { store, _ in
            drag(store, from: CGPoint(x: 480, y: 320), to: CGPoint(x: 540, y: 330), keepsShape: true)
            var crop = store.currentCrop.rect
            #expect(close(crop.width, crop.height, 1e-6) && crop.width > 0.6, "\(crop)")
            store.setCrop(FrameCrop(aspect: .free, orientation: .landscape, rect: rect(0.2, 0.2, 0.6, 0.6)))
            drag(store, from: CGPoint(x: 480, y: 200), to: CGPoint(x: 510, y: 200), fromCenter: true)
            crop = store.currentCrop.rect
            #expect(close(crop.x, 0.15) && close(crop.width, 0.7) && close(crop.height, 0.6), "\(crop)")
        }
    }

    @Test func draggingOutsideTheCropTurnsThePhotoWithTheHand() async throws {
        try await cropping { store, library in
            // The crop is centred on (300, 200). A quarter of a degree per
            // point at this radius; clockwise on screen is positive.
            drag(store, from: CGPoint(x: 580, y: 200), to: CGPoint(x: 580, y: 224.5))
            #expect(close(store.selectedAsset?.adjustments.straightenDegrees ?? 0, 5, 0.05))
            // The frame has room to turn in, so nothing moves under the hand.
            let turned = try #require(store.selectedAsset?.adjustments.crop?.rect)
            #expect(close(turned.x, 0.2) && close(turned.y, 0.2) && close(turned.width, 0.6) && close(turned.height, 0.6), "\(turned)")
            // Across the left side, where the angle jumps from 180° to −180°.
            store.setStraighten(0)
            drag(store, from: CGPoint(x: 20, y: 195), to: CGPoint(x: 20, y: 205))
            #expect(close(store.selectedAsset?.adjustments.straightenDegrees ?? 0, -2.05, 0.05))
            try await library.settle()
        }
    }

    @Test func insideTheCropMovesItAndTheEdgeOfThePictureStopsIt() async throws {
        try await cropping { store, _ in
            drag(store, from: CGPoint(x: 300, y: 200), to: CGPoint(x: 330, y: 100))
            #expect(store.currentCrop.rect.y == 0 && close(store.currentCrop.rect.x, 0.25))
            #expect(close(store.currentCrop.rect.width, 0.6) && close(store.currentCrop.rect.height, 0.6))
        }
    }

    @Test func escapeTakesTheCropBackAndUndoFindsIt() async throws {
        try await cropping { store, library in
            let before = store.selectedAsset?.adjustments
            drag(store, from: CGPoint(x: 480, y: 320), to: CGPoint(x: 420, y: 300))
            store.setStraighten(3)
            let changed = store.selectedAsset?.adjustments
            #expect(store.routeShortcut("escape"))
            #expect(store.spatialEditingMode == .none && store.selectedAsset?.adjustments == before)
            #expect(store.statusNotice.parts.first?.key == "studio.cancelledCrop")
            library.history.undo()
            #expect(store.selectedAsset?.adjustments.crop == changed?.crop && store.selectedAsset?.adjustments.straightenDegrees == 3)
            try await library.settle()
        }
        // Nothing changed: Escape only leaves, and adds no undo step.
        try await cropping { store, library in
            let steps = library.history.canUndo
            store.routeShortcut("escape")
            #expect(store.spatialEditingMode == .none && library.history.canUndo == steps)
        }
    }

    @Test func returnKeepsTheCrop() async throws {
        try await cropping { store, _ in
            drag(store, from: CGPoint(x: 480, y: 320), to: CGPoint(x: 420, y: 300))
            let changed = store.selectedAsset?.adjustments.crop
            #expect(store.routeShortcut("return"))
            #expect(store.spatialEditingMode == .none && store.selectedAsset?.adjustments.crop == changed)
        }
    }

    @Test func arrowKeysNudgeTheCropInsteadOfLeavingThePhoto() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { assets in
            assets[0].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: rect(0.2, 0.2, 0.6, 0.6))
        }
        defer { library.close() }
        let store = library.store, photo = store.selectedAssetID
        store.routeShortcut("r")
        try await library.settle()
        #expect(store.routeShortcut("right") && store.routeShortcut("right", repeating: true))
        #expect(store.routeShortcut("up", modifiers: .shift))
        #expect(close(store.currentCrop.rect.x, 0.205) && close(store.currentCrop.rect.y, 0.175))
        #expect(store.selectedAssetID == photo)
        // The whole run is one step back.
        library.history.undo()
        #expect(close(store.currentCrop.rect.x, 0.2) && close(store.currentCrop.rect.y, 0.2))
        #expect(store.spatialEditingMode == .crop, "taking back a nudge stays in the tool")
        store.routeShortcut("return")
        store.routeShortcut("right")
        for _ in 0..<200 where store.selectedAssetID == photo { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.selectedAssetID != photo, "outside the tool the arrows browse")
        try await library.settle()
    }

    @Test func undoKeepsTheDustBrushInTheHand() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.beginHealSpotEditing()
        store.addHealSpot(points: [NormalizedPoint(x: 0.4, y: 0.4)])
        for _ in 0..<400 where store.selectedAsset?.adjustments.healSpots?.isEmpty != false { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.selectedAsset?.adjustments.healSpots?.count == 1)
        library.history.undo()
        #expect(store.selectedAsset?.adjustments.healSpots?.isEmpty != false && store.spatialEditingMode == .healSpots)
        try await library.settle()
    }

    // MARK: Keys

    @Test func aKeyThatCannotWorkSaysWhy() async throws {
        let library = try await DarkroomLibrary { $0[0].isConverted = false }
        defer { library.close() }
        let store = library.store
        #expect(store.routeShortcut("r") && store.spatialEditingMode == .none)
        #expect(store.statusNotice.parts.first?.key == "studio.convertFirst")
        store.clearSelection()
        #expect(store.routeShortcut("3") && store.statusNotice.parts.first?.key == "studio.selectFirst")
    }

    @Test func holdingTheOriginalKeyShowsItOnlyWhileItIsDown() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        // A tap switches and stays.
        #expect(store.routeShortcut("\\") && store.isShowingOriginal)
        clock.advance(.milliseconds(349))
        #expect(store.routeShortcutRelease("\\") && store.isShowingOriginal)
        store.routeShortcut("\\")
        store.routeShortcutRelease("\\")
        #expect(!store.isShowingOriginal)
        // Held: key repeats do not flicker, the release returns.
        store.routeShortcut("\\")
        clock.advance(LibraryStore.holdDuration + .milliseconds(60))
        #expect(store.routeShortcut("\\", repeating: true) && store.isShowingOriginal)
        store.routeShortcutRelease("\\")
        #expect(!store.isShowingOriginal)
        // Exactly 350 ms is a hold, even without a repeat.
        #expect(store.routeShortcut("\\") && store.isShowingOriginal)
        clock.advance(.milliseconds(350))
        #expect(store.routeShortcutRelease("\\") && !store.isShowingOriginal)
        try await library.settle()
    }

    @Test func theOriginalKeyHasTheSameCutoffInTheLightbox() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        store.openLightbox()
        #expect(store.routeShortcut("\\") && store.lightbox?.showsOriginal == true)
        clock.advance(.milliseconds(349))
        #expect(store.routeShortcutRelease("\\") && store.lightbox?.showsOriginal == true)
        #expect(store.routeShortcut("\\") && store.lightbox?.showsOriginal == false)
        clock.advance(.milliseconds(350))
        #expect(store.routeShortcutRelease("\\") && store.lightbox?.showsOriginal == true)
        store.closeLightbox()
    }

    private func waitForRender(_ gate: RenderPause) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !gate.isWaiting {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    @Test(arguments: [349, 350])
    func theOriginalKeyReturnsDuringDecode(_ milliseconds: Int) async throws {
        let library = try await DarkroomLibrary { $0[0].isLocked = milliseconds == 349 }
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store), gate = RenderPause()
        defer { gate.resume() }
        let photo = library.asset, steps = store.editPosition
        TestEngine.$beforePreview.withValue({ await gate.pause() }) {
            #expect(store.routeShortcut("\\") && store.isShowingOriginal)
        }
        try await waitForRender(gate)
        try #require(store.isRendering && store.isShowingOriginal)
        let late = try #require(store.previewTask)
        #expect(!store.canPerform(.compare) && store.canPerform(.compare, source: .keyboard))
        clock.advance(.milliseconds(milliseconds))
        #expect(store.routeShortcutRelease("\\"))
        if milliseconds == 349 {
            try #require(store.isShowingOriginal)
            #expect(store.routeShortcut("\\") && store.routeShortcutRelease("\\"))
        }
        #expect(!store.isShowingOriginal)
        try #require(late.isCancelled)
        await store.awaitPreview()
        let developed = try #require(store.previewImage)
        gate.resume()
        await late.value
        #expect(store.previewImage === developed && !store.renderedPreviewGeometry.isOriginal && !store.isShowingOriginal)
        #expect(library.asset == photo && store.editPosition == steps)
    }

    @Test func aRefusedOriginalPressCannotToggleOnRelease() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store), gate = RenderPause()
        defer { gate.resume() }
        TestEngine.$beforePreview.withValue({ await gate.pause() }) { store.setExposure(0.5) }
        try await waitForRender(gate)
        #expect(!store.canPerform(.compare, source: .keyboard))
        store.routeShortcut("\\")
        #expect(!store.isShowingOriginal)
        gate.resume()
        await store.awaitPreview()
        clock.advance(.milliseconds(350))
        #expect(!store.routeShortcutRelease("\\") && !store.isShowingOriginal)
    }

    @Test func theOriginalKeyNeedsAPhotoAndKeepsAnOfflineScanOffline() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store), photo = library.asset
        store.clearSelection()
        #expect(!store.canPerform(.compare) && !store.canPerform(.compare, source: .keyboard))
        #expect(store.routeShortcut("\\") && store.statusNotice.parts.first?.key == "studio.selectFirst")
        await store.selectAsset(photo.id)
        clock.advance(.milliseconds(350))
        #expect(!store.routeShortcutRelease("\\") && !store.isShowingOriginal)

        try FileManager.default.removeItem(at: photo.url)
        store.refreshSourceAvailability()
        #expect(!store.canPerform(.compare))
        #expect(store.routeShortcut("\\"))
        await store.awaitPreview()
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(!store.isShowingOriginal && store.statusNotice.parts.first?.key == "studio.offline")
    }

    @Test func theOriginalKeyReturnsToTheSideItStartedOn() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store), gate = RenderPause()
        defer { gate.resume() }
        #expect(store.routeShortcut("\\") && store.routeShortcutRelease("\\"))
        await store.awaitPreview()
        try #require(store.renderedPreviewGeometry.isOriginal)
        TestEngine.$beforePreview.withValue({ await gate.pause() }) {
            #expect(store.routeShortcut("\\") && !store.isShowingOriginal)
        }
        try await waitForRender(gate)
        let late = try #require(store.previewTask)
        clock.advance(.milliseconds(350))
        #expect(store.routeShortcutRelease("\\") && store.isShowingOriginal)
        gate.resume()
        await late.value
        await store.awaitPreview()
        #expect(store.renderedPreviewGeometry.isOriginal)
    }

    @Test func losingFocusReleasesTheOriginalKeyOnce() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        #expect(store.routeShortcut("\\") && store.isShowingOriginal)
        clock.advance(.milliseconds(350))
        store.dropOriginalHold()
        #expect(!store.isShowingOriginal && !store.routeShortcutRelease("\\"))
        await store.awaitPreview()
        #expect(!store.renderedPreviewGeometry.isOriginal)
    }

    @Test func theOriginalKeyStaysWithItsPhotoAndView() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        #expect(store.routeShortcut("\\") && store.isShowingOriginal)
        let next = store.filteredAssets[1].id
        await store.selectAsset(next)
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(store.selectedAssetID == next && !store.isShowingOriginal)

        store.beginComparison(.sideBySide)
        #expect(store.routeShortcut("\\") && store.comparison?.isSwapped == true)
        clock.advance(.milliseconds(350))
        #expect(store.routeShortcutRelease("\\") && store.comparison?.isSwapped == false)
        #expect(store.routeShortcut("\\") && store.comparison?.isSwapped == true)
        store.endComparison()
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(!store.isShowingOriginal && store.comparison == nil)

        store.openLightbox()
        #expect(store.routeShortcut("\\") && store.lightbox?.showsOriginal == true)
        store.closeLightbox()
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(!store.isShowingOriginal && store.lightbox == nil)
    }

    @Test func reopeningTheSameComparisonDoesNotReviveAHold() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        store.beginComparison(.sideBySide)
        #expect(store.routeShortcut("\\") && store.routeShortcutRelease("\\"))
        #expect(store.comparison?.isSwapped == true)
        #expect(store.routeShortcut("\\") && store.comparison?.isSwapped == false)
        store.endComparison()
        store.beginComparison(.sideBySide)
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(store.comparison?.isSwapped == false)
        store.endComparison()

        store.openLightbox()
        #expect(store.routeShortcut("\\") && store.routeShortcutRelease("\\"))
        #expect(store.lightbox?.showsOriginal == true)
        #expect(store.routeShortcut("\\") && store.lightbox?.showsOriginal == false)
        store.closeLightbox()
        store.openLightbox()
        clock.advance(.milliseconds(350))
        store.routeShortcutRelease("\\")
        #expect(store.lightbox?.showsOriginal == false)
        store.closeLightbox()
    }

    @Test func aHeldLetterDoesNotFlickerItsTool() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.routeShortcut("r")
        for _ in 0..<5 { #expect(store.routeShortcut("r", repeating: true)) }
        #expect(store.spatialEditingMode == .crop)
        try await library.settle()
    }

    @Test func spaceIsTheHandWhileItIsDown() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.beginHealSpotEditing()
        #expect(!store.routeShortcut("space", editingText: true) && !store.isHandHeld, "typing keeps its spaces")
        #expect(store.routeShortcut("space") && store.isHandHeld)
        #expect(store.routeShortcut("space", repeating: true) && store.spatialEditingMode == .healSpots)
        #expect(store.routeShortcutRelease("space") && !store.isHandHeld)
        #expect(!store.routeShortcutRelease("space"))
    }

    @Test func upAndDownMoveByRowsOfTheContactSheet() async throws {
        let library = try await DarkroomLibrary((1...8).map { "\($0).png" })
        defer { library.close() }
        let store = library.store
        store.contactColumns = 3
        let photos = store.filteredAssets.map(\.id)
        func select(_ index: Int) async { await store.selectAsset(photos[index]) }
        await select(1)
        await store.selectAdjacentRow(down: true)
        #expect(store.selectedAssetID == photos[4])
        await select(5)
        await store.selectAdjacentRow(down: true)
        #expect(store.selectedAssetID == photos[7], "the short last row ends at its last photo")
        await store.selectAdjacentRow(down: true)
        #expect(store.selectedAssetID == photos[7])
        await select(2)
        await store.selectAdjacentRow(down: false)
        #expect(store.selectedAssetID == photos[2], "the first row stays")
        await store.selectAdjacentRow(down: true, extendingSelection: true)
        #expect(store.selectedAssetIDs == Set(photos[2...5]))
        #expect(!store.routeShortcut("up", adjustable: true), "a focused slider keeps its keys")
        try await library.settle()
    }

    // MARK: Culling

    @Test func aRejectedPhotoHandsOverToItsNeighbour() async throws {
        let library = try await DarkroomLibrary((1...5).map { "\($0).png" })
        defer { library.close() }
        let store = library.store
        let photos = store.filteredAssets.map(\.id)
        await store.selectAsset(photos[2])
        #expect(store.routeShortcut("delete"))
        #expect(store.selectedAssetID == photos[3])
        await store.selectAsset(photos[4])
        store.routeShortcut("delete")
        #expect(store.selectedAssetID == photos[3], "at the end it steps back")
        library.history.undo()
        #expect(store.selectedAssetID == photos[4], "undo returns to the restored photo")
        try await library.settle()
    }

    /// Pressing 3 to make sure must not remove the stars; a colour is on or off.
    @Test func aRatingKeyIsSafeToRepeatAndAColourKeyIsASwitch() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(store.filteredAssets[1].id)
        store.routeShortcut("3")
        #expect(store.selectedAsset?.rating == 3)
        store.routeShortcut("3")
        #expect(store.selectedAsset?.rating == 3)
        store.routeShortcut("0")
        #expect(store.selectedAsset?.rating == 0)
        store.routeShortcut("6")
        #expect(store.selectedAsset?.colorLabel == FilmColorLabel.red.rawValue)
        store.routeShortcut("6")
        #expect(store.selectedAsset?.colorLabel == FilmColorLabel.none.rawValue)
    }

    @Test func aPhotoThatLeavesItsFilterHandsOverToItsNeighbour() async throws {
        let library = try await DarkroomLibrary((1...4).map { "\($0).png" }) { for index in $0.indices { $0[index].rating = 3 } }
        defer { library.close() }
        let store = library.store
        store.libraryFilter.minimumRating = 3
        let photos = store.filteredAssets.map(\.id)
        await store.selectAsset(photos[1])
        store.routeShortcut("1")
        #expect(!store.filteredAssets.contains { $0.id == photos[1] })
        #expect(store.selectedAssetID == photos[2] || store.selectedAssetID == photos[1])
        try await library.settle()
    }

    // MARK: Zoom

    @Test func doubleClickShowsThePixelsUnderThePointer() {
        let fitted = CGSize(width: 900, height: 600)
        let zoom = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: CGSize(width: 7200, height: 4800))
        var viewport = PreviewViewport(fittedSize: fitted, containerSize: CGSize(width: 1000, height: 700))
        let anchor = CGSize(width: 200, height: -120), pointer = CGPoint(x: 650, y: 180)
        let before = viewport.photoPoint(pointer)
        viewport.toggleZoom(zoom, at: anchor)
        #expect(viewport.isActualPixels && viewport.zoomScale == 4)
        let after = viewport.photoPoint(pointer)
        #expect(close(before.x, after.x) && close(before.y, after.y), "\(before) \(after)")
        viewport.toggleZoom(zoom, at: anchor)
        #expect(viewport.isFit && viewport.panOffset.width == 0 && viewport.panOffset.height == 0)
        // A small scan that already shows every pixel doubles.
        let small = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: CGSize(width: 1800, height: 1200))
        viewport.toggleZoom(small)
        #expect(viewport.zoomScale == 2 && !viewport.isActualPixels)
    }

    @Test func theWheelZoomsAroundThePointerAndThePhotoCannotGetLost() {
        let fitted = CGSize(width: 900, height: 600)
        var viewport = PreviewViewport(fittedSize: fitted, containerSize: fitted)
        let pointer = CGPoint(x: 700, y: 400), anchor = CGSize(width: 250, height: 100)
        let spot = viewport.photoPoint(pointer)
        for scale in [1.3, 1.8, 2.6, 2.1, 3.4] {
            viewport.zoom(to: scale, within: 1...8, at: anchor)
            let now = viewport.photoPoint(pointer)
            #expect(close(spot.x, now.x) && close(spot.y, now.y), "\(scale)")
        }
        viewport.panOffset = viewport.clampedPan(CGSize(width: 1e5, height: -1e5))
        #expect(viewport.visibleRect.studioMinX == 0 && close(viewport.visibleRect.studioMaxY, 1))
    }

    // MARK: Marks and filters

    @Test func aMarkThatHidesThePhotoGoesOnWithItsNeighbour() async throws {
        let library = try await DarkroomLibrary((1...5).map { "\($0).png" }) { for index in $0.indices { $0[index].rating = 4 } }
        defer { library.close() }
        let store = library.store
        store.libraryFilter.minimumRating = 3
        let all = store.filteredAssets.map(\.id)
        try #require(all.count >= 3)
        await store.selectAsset(all[1])
        store.setRating(1)
        #expect(!store.filteredAssets.contains { $0.id == all[1] })
        #expect(store.selectedAssetID == all[2] && store.selectedAssetIDs == [all[2]], "the next photo takes its place")
        try await library.settle()
        // The last one goes back, not to the start.
        await store.selectAsset(try #require(all.last))
        let before = store.filteredAssets.dropLast().last?.id
        store.setRating(1)
        #expect(store.selectedAssetID == before)
        // Nothing moves while the photo stays visible.
        store.setRating(5)
        #expect(store.selectedAssetID == before)
        try await library.settle()
    }

    // MARK: After an export

    @Test func theNoticeOfAnExportCountsThisRunAndLeadsToItsFiles() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, folder = library.root.appendingPathComponent("exports")
        func export() async throws -> StudioMessage {
            store.exportSelection()
            store.exportRecipe.embedsMetadata = false
            store.exportDestinationFolder = folder
            store.enqueueExportDraft()
            for _ in 0..<1000 where store.exportNotice == nil || store.pendingExportCount > 0 { try await Task.sleep(for: .milliseconds(5)) }
            return store.statusNotice
        }
        #expect(store.exportNotice == nil)
        #expect(try await export().parts.first?.arguments == ["1"])
        store.statusNotice = .empty
        // The first photo is still listed, and is not counted again.
        #expect(try await export().parts.first?.arguments == ["1"] && store.exportJobs.count == 2)
        store.clearFinishedExports()
        store.followExportNotice()
        #expect(store.exportNotice == .reveal)
        // The test engine writes no file, so its folder opens instead.
        #expect((library.platform.revealed ?? library.platform.opened)?.path.hasPrefix(folder.path) == true)
        store.statusNotice = StudioMessage("studio.failed", "导出队列完成，%@ 项失败", 1)
        store.followExportNotice()
        #expect(store.isShowingExportQueue)
    }

    // MARK: Exact values

    @Test func theAnalysisStaysInPlaceWhileItIsMeasuredAgain() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        var last = FilmAnalysis.fallback
        last.confidence = 0.8
        store.mutateAsset(library.asset.id) { $0.isConverted = true; $0.filmAnalysis = last }
        store.filmAnalysis = nil
        #expect(store.shownFilmAnalysis == last)
        var next = last
        next.confidence = 0.9
        store.filmAnalysis = next
        #expect(store.shownFilmAnalysis == next)
        // A scan that is no picture yet has nothing to show.
        store.mutateAsset(library.asset.id) { $0.isConverted = false }
        store.filmAnalysis = nil
        #expect(store.shownFilmAnalysis == nil)
    }

    @Test func aTypedNumberMeansWhatTheLabelShows() async throws {
        let library = try await DarkroomLibrary { _ in }
        defer { library.close() }
        let store = library.store
        for (id, value, typed) in [(AdjustmentControlSpec.ID.contrast, -0.23, "-23"), (.exposure, 0.35, "0.35"), (.temperature, -450, "-450"),
                                   (.straighten, 1.4, "1.4"), (.insetLeft, 0.012, "1.2"), (.skinProtection, 0.6, "60")] {
            let control = store.control(id)
            #expect(control.format.entry(value) == typed, "\(id)")
            #expect(close(control.format.value(typed: typed) ?? .nan, value), "\(id)")
            // What the label itself shows can be typed or pasted back.
            #expect(close(control.format.value(typed: control.format.display(value)) ?? .nan, value), "\(id)")
        }
        let tone = store.control(.contrast)
        #expect(close(tone.format.value(typed: "＋１２") ?? .nan, 0.12), "Chinese input method")
        #expect(close(store.control(.exposure).format.value(typed: "0,5 EV") ?? .nan, 0.5))
        #expect(tone.format.value(typed: "abc") == nil && tone.format.entry(0) == "0")
        let brush = store.control(.brushRadius)
        #expect(close(exp(brush.format.value(typed: "40", shortSide: 4_000) ?? .nan), 0.01))
        #expect(brush.format.entry(log(0.01), shortSide: 4_000) == "40" && brush.format.value(typed: "0") == nil)
    }

    @Test func theUpKeyMovesAValueByItsLastDigit() async throws {
        let library = try await DarkroomLibrary { _ in }
        defer { library.close() }
        let store = library.store
        #expect(close(store.control(.contrast).stepped(0.1, by: 1), 0.11))
        #expect(close(store.control(.contrast).stepped(0.1, by: -10), 0))
        #expect(close(store.control(.contrast).stepped(0.499, by: 10), 0.5), "stays in range")
        #expect(close(store.control(.temperature).stepped(0, by: 1), 10) && close(store.control(.straighten).stepped(0, by: 1), 0.1))
        // The typed value goes the way of the slider: one undo step, undoable.
        let old = try #require(store.selectedAsset).adjustments.contrast
        store.control(.contrast).set(0.2, in: store)
        #expect(store.selectedAsset?.adjustments.contrast == 0.2)
        store.undoManager?.undo()
        #expect(store.undoManager == nil || store.selectedAsset?.adjustments.contrast == old)
    }

    // MARK: Tilted scans

    /// A photo that has been turned upright, with the frame drawn by hand.
    private func tilted(_ degrees: Double = 5, frame: NormalizedRect = .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
                        prepare: @escaping (inout FilmAsset) -> Void = { _ in },
                        _ body: (LibraryStore, DarkroomLibrary) async throws -> Void) async throws {
        let library = try await DarkroomLibrary { assets in
            assets[0].setManualAperture(frame)
            assets[0].adjustments.preserveSprockets = false
            prepare(&assets[0])
        }
        defer { library.close() }
        library.store.frameSearchDelay = .milliseconds(1)
        if degrees != 0 { library.store.setStraighten(degrees) }
        try await library.settle()
        try await body(library.store, library)
    }

    @Test func theFrameToolShowsTheUprightScan() async throws {
        try await tilted { store, library in
            store.beginManualApertureEditing()
            try await library.settle()
            #expect(store.renderedPreviewGeometry.order == .wholeScan && store.renderedFraming?.window == .wholeFrame)
            // The whole canvas around the turned scan, with a level frame on it.
            let canvas = try #require(store.renderedFraming?.canvas)
            #expect(close(canvas.level.degrees, 5))
            let guide = try #require(store.analysisGuideRect)
            #expect(close(guide.width * canvas.scaleX, 0.6, 1e-4) && close(guide.height * canvas.scaleY, 0.6, 1e-4))
            #expect(store.scanOutline?.count == 4)
            // Its left side follows the pointer; the other three stay.
            store.dragAperture(.left, from: guide, translation: CGSize(width: 30, height: 12), canvas: self.canvas)
            let moved = try #require(store.analysisGuideRect)
            #expect(close(moved.x - guide.x, 0.05) && close(moved.x + moved.width, guide.x + guide.width))
            #expect(close(moved.y, guide.y) && close(moved.height, guide.height))
            #expect(store.selectedAsset?.adjustments.straightenDegrees == 5, "the angle is not touched")
            // Far outside it stops at the edge of the scan.
            store.dragAperture(.topLeft, from: guide, translation: CGSize(width: -600, height: -400), canvas: self.canvas)
            let limit = try #require(store.selectedFraming)
            #expect(limit.canvas?.contains(limit.aperture) == true && limit.aperture.width > 0.6)
            store.finishManualApertureEditing()
            try await library.settle()
            #expect(store.renderedPreviewGeometry.order == .scanFirst && store.scanOutline == nil)
        }
    }

    @Test func turningBackGivesBackWhatTheTurnTook() async throws {
        let crop = FrameCrop(aspect: .free, orientation: .landscape, rect: rect(0.02, 0.05, 0.9, 0.9))
        try await tilted(0, frame: rect(0.02, 0.02, 0.96, 0.96), prepare: { $0.adjustments.crop = crop }) { store, library in
            let before = store.cropFramePixelSize
            for angle in stride(from: 1.0, through: 12, by: 1) { store.setStraighten(angle) }
            #expect(try #require(store.selectedAsset?.adjustments.crop) != crop)
            #expect(try #require(store.cropFramePixelSize?.width) < (try #require(before?.width)))
            for angle in stride(from: 11.0, through: 0, by: -1) { store.setStraighten(angle) }
            let back = try #require(store.selectedAsset?.adjustments.crop?.rect)
            #expect(close(back.x, crop.rect.x) && close(back.width, crop.rect.width) && close(back.height, crop.rect.height), "\(back)")
            #expect(store.selectedFraming?.aperture == store.filmAnalysis?.manualAperture)
            try await library.settle()
        }
    }

    @Test func theFrameIsFoundAgainOnTheUprightScan() async throws {
        let library = try await DarkroomLibrary { assets in
            assets[0].adjustments.preserveSprockets = false
            assets[0].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: rect(0.3, 0.3, 0.4, 0.4))
        }
        defer { library.close() }
        let store = library.store
        store.frameSearchDelay = .milliseconds(1)
        let found = rect(0.12, 0.14, 0.75, 0.7)
        await library.engine.record(uprightFrame: found)
        let before = try #require(store.selectedFraming)
        let shown = store.currentCrop.rect
        store.setStraighten(4)
        for _ in 0..<400 where store.filmAnalysis?.aperture != found || store.isRendering { try await Task.sleep(for: .milliseconds(5)) }
        try await library.settle()
        let after = try #require(store.selectedFraming)
        #expect(after.aperture == found && store.selectedAsset?.filmAnalysis?.apertureLevel?.degrees == 4)
        // The crop still shows the same part, at the same size.
        let crop = try #require(store.selectedAsset?.adjustments.crop?.rect)
        #expect(close(crop.width * after.size(of: found, width: 1, height: 1).width,
                      shown.width * before.size(of: before.aperture, width: 1, height: 1).width, 1e-3))
        // One undo takes back the turn with everything that followed from it.
        library.undo()
        try await library.settle()
        #expect(store.selectedAsset?.adjustments.straightenDegrees == nil && store.currentCrop.rect == shown)
        #expect(store.selectedAsset?.filmAnalysis?.apertureLevel == nil)
    }

    @Test func aPhotoStraightenedInAnOlderVersionLooksTheSameUntilItIsEdited() async throws {
        let frame = rect(0.1, 0.15, 0.7, 0.6)
        try await tilted(0, frame: frame, prepare: {
            $0.adjustments.straightenDegrees = 6
            $0.adjustments.rotationQuarterTurns = 1
            $0.adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: self.rect(0.1, 0.2, 0.5, 0.6))
        }) { store, library in
            let old = try #require(store.selectedAsset)
            #expect(old.adjustments.geometryOrder == nil)
            // Looking at it in the frame tool changes nothing.
            store.beginManualApertureEditing()
            try await library.settle()
            #expect(store.scanOutline != nil)
            store.finishManualApertureEditing()
            try await library.settle()
            #expect(store.selectedAsset?.adjustments == old.adjustments && store.selectedAsset?.filmAnalysis?.manualApertureLevel == nil)
            // Taken over, every corner still shows the same place of the scan.
            var new = old
            new.adoptScanFirst(aspect: 1.5)
            #expect(new.adjustments.geometryOrder == .scanFirst && new.adjustments.crop == old.adjustments.crop)
            let a = old.displayMapper(aspect: 1.5), b = new.displayMapper(aspect: 1.5)
            for point in [(0.0, 0.0), (1, 0), (1, 1), (0, 1), (0.4, 0.7)].map({ NormalizedPoint(x: $0.0, y: $0.1) }) {
                let x = a.unclampedSourcePoint(forDisplayPoint: point), y = b.unclampedSourcePoint(forDisplayPoint: point)
                #expect(close(x.x, y.x, 1e-6) && close(x.y, y.y, 1e-6), "\(x) \(y)")
            }
        }
    }

    /// One click finds the frame, sets it upright and cuts along it.
    @Test(arguments: [false, true])
    func fittingTheFrameTurnsAndCutsInOneStep(mirrored: Bool) async throws {
        let film = rect(0.2, 0.18, 0.6, 0.6)
        let library = try await DarkroomLibrary { assets in
            assets[0].adjustments.preserveSprockets = false
            assets[0].adjustments.rotationQuarterTurns = mirrored ? 1 : 0
            assets[0].adjustments.isHorizontallyFlipped = mirrored ? true : nil
        }
        defer { library.close() }
        let store = library.store
        await library.engine.film(film, tilt: 3, forFile: "A.png")
        let before = library.asset
        #expect(store.canPerform(.fitFrame))
        await store.fitFrame()?.value
        try await library.settle()
        #expect(close(abs(library.asset.adjustments.resolvedStraightenDegrees), 3, 0.06))
        let framing = try #require(store.selectedFraming), canvas = try #require(framing.canvas)
        #expect(close(canvas.level.degrees, -3, 0.06), "a mirrored photo is turned the other way, the scan is not")
        // The cut runs a hair inside the frame, all around.
        for (corner, x, y) in [(NormalizedPoint(x: framing.aperture.x, y: framing.aperture.maxY), film.x, 1 - film.maxY),
                               (.init(x: framing.aperture.maxX, y: framing.aperture.y), film.maxX, 1 - film.y)] {
            let at = canvas.scanPoint(for: corner), angle = 3 * Double.pi / 180
            let dx = (x - 0.5) * 1.5, dy = y - 0.5
            #expect(close(at.x, 0.5 + (dx * cos(angle) - dy * sin(angle)) / 1.5, 0.006), "\(at)")
            #expect(close(1 - at.y, 0.5 + dx * sin(angle) + dy * cos(angle), 0.006), "\(at)")
        }
        #expect(store.statusMessage.hasPrefix("已框到画格"))
        // Again: nothing left to turn.
        let fitted = library.asset.adjustments.straightenDegrees
        await store.fitFrame()?.value
        #expect(library.asset.adjustments.straightenDegrees == fitted && store.statusMessage == "已框到画格")
        library.undo()
        library.undo()
        try await library.settle()
        #expect(library.asset.adjustments == before.adjustments && library.asset.filmAnalysis?.manualAperture == nil)
    }

    @Test func fittingSeveralPhotosLeavesTheUnclearOnesAlone() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        await library.engine.film(rect(0.2, 0.2, 0.6, 0.6), tilt: -2, forFile: "A.png")
        await library.engine.film(rect(0.15, 0.2, 0.6, 0.6), tilt: 1, forFile: "B.png")
        await library.engine.tilt(nil, forFile: "C.png")
        store.selectAllVisible()
        await store.fitFrame()?.value
        let photos = store.rolls[0].assets
        #expect(photos.map { ($0.adjustments.resolvedStraightenDegrees * 10).rounded() / 10 } == [2, -1, 0])
        #expect(photos[2].filmAnalysis?.manualAperture == nil && !photos[2].isEdited)
        #expect(store.statusMessage == "已把 2 张框到画格，1 张没有找到清楚的边缘")
        library.undo()
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.straightenDegrees == nil && $0.filmAnalysis?.manualAperture == nil })
    }

    @Test func theCropGuideChangesWithOneKeyAndIsRemembered() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        #expect(store.cropGuide == .thirds)
        store.beginCropEditing()
        try await library.settle()
        var seen = [store.cropGuide]
        for _ in 1..<CropGuide.allCases.count {
            #expect(store.perform(.cropGuide(nil)))
            seen.append(store.cropGuide)
        }
        #expect(Set(seen).count == CropGuide.allCases.count && store.cropGuideLines.isEmpty == (store.cropGuide == .none))
        #expect(store.perform(.cropGuide(.golden)))
        #expect(store.cropGuideLines.count == 4 && store.isOn(.cropGuide(.golden)) == true)
        #expect(library.platform.defaults.string(forKey: LibraryStore.cropGuideDefaultsKey) == "golden")
        #expect(!store.canPerform(.undo), "a guide is not part of the photo")
    }

    @Test func aQuarterTurnOrMirrorNeverTiltsTheScan() {
        var adjustments = FilmAdjustments(straightenDegrees: 4, keystoneVertical: 0.3, keystoneHorizontal: -0.1, geometryOrder: .scanFirst)
        let level = adjustments.scanLevel(aspect: 1.5)
        for change in [FrameOrientation(turns: 1), .init(flipped: true), .init(turns: 1), .init(turns: 2, flipped: true), .init(turns: 3)] {
            adjustments.applyOrientation(change)
            #expect(adjustments.scanLevel(aspect: 1.5) == level)
        }
    }
}

extension HabitTests {
    @Test func navigatorCentresAndClamps() {
        var view = PreviewViewport(fittedSize: canvas, containerSize: CGSize(width: 660, height: 460))
        view.zoom(to: 4, within: 1...6)
        view.navigate(to: CGPoint(x: 0.3, y: 0.6))
        let rect = view.visibleRect
        #expect(close(rect.origin.x + rect.size.width / 2, 0.3))
        #expect(close(rect.origin.y + rect.size.height / 2, 0.6))
        view.navigate(to: CGPoint(x: -1, y: 2))
        #expect(view.visibleRect.origin.x == 0)
        #expect(close(view.visibleRect.origin.y + view.visibleRect.size.height, 1))
    }
}
