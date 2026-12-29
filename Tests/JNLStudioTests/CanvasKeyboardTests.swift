import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct CanvasKeyboardTests {
    @Test func maskAndGradientMoveOnTheDisplayedAxes() async throws {
        let library = try await DarkroomLibrary { photos in
            photos[0].adjustments.rotationQuarterTurns = 1
        }
        defer { library.close() }
        let store = library.store
        store.addRadialLocalAdjustment()
        try await library.settle()
        let map = store.previewCoordinateMapper
        let start = try #require(store.selectedPart)
        let center = map.displayPoint(forSourcePoint: start.shape.center)
        store.focusedCanvasHandle = .mask
        #expect(store.routeShortcut("right", modifiers: .shift))
        let after = try #require(store.selectedPart)
        #expect(abs(map.displayPoint(forSourcePoint: after.shape.center).x - center.x - 0.025) < 1e-6)
        store.focusedCanvasHandle = .radius
        #expect(store.routeShortcut("up"))
        let smaller = try #require(store.selectedPart)
        #expect(smaller.shape.radiusX < start.shape.radiusX)
        #expect(abs(smaller.shape.radiusY - start.shape.radiusY) < 1e-6)
        store.addMaskPart(kind: .linear, subtract: false)
        let original = try #require(store.selectedPart)
        store.focusedCanvasHandle = .gradient(1)
        #expect(store.routeShortcut("right"))
        let moved = try #require(store.selectedPart)
        #expect(moved.end != original.end && moved.shape.center != original.shape.center)
        store.focusedCanvasHandle = .gradient(0)
        #expect(store.routeShortcut("down"))
        #expect(store.selectedPart?.end == moved.end)
        #expect(store.selectedPart?.shape.center != moved.shape.center)
        store.focusedCanvasHandle = .gradient(2)
        #expect(store.routeShortcut("left"))
        #expect(store.selectedPart?.end != moved.end)
        store.finishSpatialEditing()
        #expect(store.focusedCanvasHandle == nil)
    }

    @Test func wheelKeysSelectTheirRangeAndDoNotMoveThePhoto() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, photo = store.selectedAssetID
        store.focusedColorWheel = .shadows
        #expect(!store.routeShortcut("up", editingText: true))
        #expect(!store.routeShortcut("up", sheet: true))
        #expect(store.routeShortcut("up"))
        #expect(store.routeShortcut("left"))
        let grading = library.asset.adjustments.resolvedColorGrading
        #expect(store.activeColorGradeRange == .shadows)
        #expect(grading.shadows.amount == 0.01 && grading.shadows.hueDegrees == 359)
        #expect(grading.midtones == .neutral && grading.highlights == .neutral)
        #expect(store.selectedAssetID == photo)
        library.undo()
        #expect(library.asset.adjustments.resolvedColorGrading.isNeutral)
    }

    @Test func focusedGripResizesAndMoveRestoresArrowNavigation() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, original = library.asset.adjustments
        #expect(store.routeShortcut("r"))
        try await library.settle()
        store.focusedCanvasHandle = .resize(.left)
        #expect(store.routeShortcut("right", modifiers: .shift))
        let rect = store.currentCrop.rect
        #expect(abs(rect.x - 0.025) < 1e-6 && abs(rect.maxX - 1) < 1e-6)
        #expect(CanvasHandle.resize(.left).value(at: .init(x: rect.x, y: 0)) == "2.5%")
        store.focusedCanvasHandle = .move
        #expect(store.routeShortcut("left"))
        #expect(abs(store.currentCrop.rect.x - 0.0225) < 1e-6)
        #expect(store.routeShortcut("return"))
        #expect(store.focusedCanvasHandle == nil)
        library.undo()
        #expect(library.asset.adjustments == original)
    }

    @Test func chartAndPerspectiveKeepTheSelectedCornerAndItsCoordinates() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, photo = store.selectedAssetID
        store.beginColorCheckerCalibration()
        let chart = store.colorCheckerCorners
        try #require(chart.count == 4)
        for i in chart.indices {
            let handle = CanvasHandle.chart(i)
            store.focusedCanvasHandle = handle
            #expect(store.routeShortcut("down"))
            #expect(abs(store.colorCheckerCorners[i].y - chart[i].y - 0.0025) < 1e-6)
            #expect(handle.title.hasSuffix(String(CanvasHandle.patches[i])))
        }
        store.finishSpatialEditing()
        #expect(store.selectedAssetID == photo && store.focusedCanvasHandle == nil)
        store.beginCropEditing()
        try await library.settle()
        store.togglePerspective()
        store.focusedCanvasHandle = .perspective(1)
        #expect(store.routeShortcut("left", modifiers: .shift))
        let corners = try #require(store.perspectiveCorners)
        #expect(CanvasHandle.perspective(1).value(at: corners[1]) == "X 85.5%, Y 12%")
        #expect(corners[0].x == 0.12)
        store.nudgeCanvas(.perspective(1), dx: 400, dy: -400)
        #expect(store.perspectiveCorners?[1] == NormalizedPoint(x: 1, y: 0))
        #expect(store.routeShortcut("escape"))
        #expect(store.focusedCanvasHandle == nil)
    }

    @Test func handlesCannotEditAfterLockingOrLeavingTheTool() async throws {
        let library = try await DarkroomLibrary { $0[0].isLocked = true }
        defer { library.close() }
        let store = library.store, original = library.asset.adjustments
        store.beginCropEditing()
        #expect(store.spatialEditingMode == .none)
        store.nudgeCanvas(.resize(.left), dx: 10, dy: 0)
        store.beginColorCheckerCalibration()
        #expect(store.spatialEditingMode == .none)
        #expect(library.asset.adjustments == original)
    }

    @Test func arrowsInPerspectiveMoveTheVisibleCornerWithoutEditingTheHiddenCrop() async throws {
        let library = try await DarkroomLibrary { photos in
            photos[0].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape,
                rect: .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        }
        defer { library.close() }
        let store = library.store
        #expect(store.routeShortcut("r"))
        try await library.settle()
        let before = library.asset.adjustments
        store.togglePerspective()
        let start = try #require(store.perspectiveCorners?.first)
        #expect(!store.routeShortcut("right", editingText: true))
        #expect(!store.routeShortcut("right", sheet: true))
        #expect(!store.routeShortcut("right", adjustable: true))
        #expect(store.perspectiveCorners?.first == start)
        #expect(store.routeShortcut("right"))
        #expect(store.routeShortcut("down", modifiers: .shift))
        let moved = try #require(store.perspectiveCorners?.first)
        #expect(abs(moved.x - start.x - 0.0025) < 1e-6)
        #expect(abs(moved.y - start.y - 0.025) < 1e-6)
        #expect(library.asset.adjustments.crop == before.crop)
        #expect(!library.history.canUndo)
        #expect(store.routeShortcut("escape"))
        #expect(store.spatialEditingMode == .none && store.perspectiveCorners == nil)
        #expect(library.asset.adjustments == before)
        #expect(!library.history.canUndo)
    }
}
