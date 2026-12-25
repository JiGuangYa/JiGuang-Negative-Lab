import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct LinkedZoomTests {
    private let a = UUID(), b = UUID()
    private func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) < 1e-9 }
    private func center(_ zoom: SurveyZoom, _ id: UUID, fitted: CGSize) -> CGPoint {
        let rect = zoom.pane(id).visibleRect(fitted: fitted, container: CGSize(width: 300, height: 200))
        return CGPoint(x: rect.origin.x + rect.size.width / 2, y: rect.origin.y + rect.size.height / 2)
    }

    @Test func picturesOfDifferentSizeShowTheSamePlace() {
        var zoom = SurveyZoom()
        // What is under the pointer stays there, in every cell.
        zoom.zoom(to: 4, actual: 5, at: CGSize(width: 0.2, height: -0.1), in: a)
        #expect(near(zoom.shared.offset.width, -0.6) && near(zoom.shared.offset.height, 0.3))
        let wide = center(zoom, a, fitted: CGSize(width: 300, height: 200)), tall = center(zoom, b, fitted: CGSize(width: 150, height: 200))
        #expect(near(wide.x, tall.x) && near(wide.y, tall.y) && near(wide.x, 0.65) && near(wide.y, 0.425))
    }

    @Test func zoomAndPanStayWithinTheirLimits() {
        var zoom = SurveyZoom()
        zoom.move(a, to: CGSize(width: 1, height: 1), alone: false)
        #expect(zoom == SurveyZoom())
        zoom.zoom(to: 100, actual: 2, in: a)
        #expect(zoom.shared.scale == 6)
        zoom.zoom(to: 100, actual: 5, in: a)
        #expect(zoom.shared.scale == 10)
        zoom.move(a, to: CGSize(width: 99, height: -99), alone: false)
        #expect(zoom.shared.offset.width == 4.5 && zoom.shared.offset.height == -4.5)
        zoom.zoom(to: 0.1, actual: 5, in: a)
        #expect(zoom.isFit && zoom.shared.offset.width == 0)
        // Fit and 100 %, or twice for a photo that is small already.
        zoom.toggle(actual: 3, in: a)
        #expect(zoom.shared.scale == 3)
        zoom.toggle(actual: 3, in: a)
        #expect(zoom.isFit)
        zoom.toggle(actual: 0.7, in: a)
        #expect(zoom.shared.scale == 2)
    }

    @Test func aPhotoMovedAloneKeepsItsDistanceUntilRealigned() {
        var zoom = SurveyZoom()
        zoom.move(a, to: CGSize(width: 1, height: 0), alone: true)
        #expect(zoom.isAligned)
        zoom.zoom(to: 4, actual: 4, in: a)
        zoom.move(b, to: CGSize(width: 0.4, height: 0), alone: true)
        #expect(!zoom.isAligned && zoom.pane(a).offset.width == 0 && near(zoom.pane(b).offset.width, 0.4))
        // A tenth of the picture, also after zooming and moving either one.
        zoom.zoom(to: 8, actual: 4, at: CGSize(width: 0.1, height: 0.1), in: a)
        #expect(near(zoom.pane(b).offset.width - zoom.pane(a).offset.width, 0.8))
        zoom.move(b, to: CGSize(width: 1, height: 0), alone: false)
        #expect(near(zoom.pane(b).offset.width, 1) && near(zoom.pane(a).offset.width, 0.2))
        zoom.toggle(actual: 4, in: a)
        #expect(zoom.isFit && !zoom.isAligned && zoom.pane(b).offset.width == 0)
        zoom.toggle(actual: 4, in: a)
        #expect(near(zoom.pane(b).offset.width - zoom.pane(a).offset.width, 0.4))
        zoom.realign()
        #expect(zoom.isAligned && zoom.pane(a) == zoom.pane(b))
    }

    @Test func theSelectedPhotoGetsItsDetailFirstAndTwoAtMostAreRendered() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "E.png"])
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        #expect(store.perform(.survey))
        let ids = store.lightboxPhotos
        store.selectSurveyPhoto(ids[3])
        await library.engine.holdDetails(true)
        func detail(_ id: UUID) -> Task<Void, any Error> {
            let render = store.comparisonRender(nil, for: store.asset(id: id)!)!
            return Task { _ = try await store.surveyDetail(render, targetLongEdge: 4000, rect: studioRect(x: 0, y: 0, width: 0.5, height: 0.5)) }
        }
        let tasks = ids.map(detail)
        for _ in 0..<400 where await library.engine.details.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(60))
        // The selected one came fourth in line. Of two that start together
        // either may reach the engine first.
        #expect(await library.engine.details.count == 2)
        #expect(Set(await library.engine.details) == ["D.png", "A.png"])
        // One that is no longer wanted leaves the line.
        tasks[1].cancel()
        await #expect(throws: CancellationError.self) { try await tasks[1].value }
        store.selectSurveyPhoto(ids[4])
        await library.engine.holdDetails(false)
        for index in [0, 2, 3, 4] { try await tasks[index].value }
        let details = await library.engine.details
        #expect(details.count == 4 && Set(details.suffix(2)) == ["E.png", "C.png"])
    }

    @Test func theLoupeKeyZoomsTheSurveyAndNothingBehindIt() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        #expect(store.perform(.survey))
        let scale = store.lightboxSettings.loupeScale, before = store.zoomToggleRequest
        #expect(store.routeShortcut("z"))
        #expect(store.surveyZoomRequest.number == 1 && !store.surveyZoomRequest.toActualPixels)
        #expect(store.perform(.actualPixels) && store.surveyZoomRequest.toActualPixels)
        #expect(store.zoomToggleRequest == before && store.lightboxSettings.loupeScale == scale && !store.canPerform(.loupeScale))
        #expect(store.lightbox?.isSurvey == true)
        store.closeLightbox()
        #expect(store.canPerform(.zoom) == (store.previewImage != nil))
        store.perform(.zoom)
        #expect(store.surveyZoomRequest.number == 2 && store.zoomToggleRequest == before + (store.previewImage == nil ? 0 : 1))
        await store.awaitPreview()
        let toggles = store.zoomToggleRequest
        #expect(store.perform(.zoom) && store.zoomToggleRequest == toggles + 1)
        #expect(store.perform(.lightbox) && store.routeShortcut("z"))
        #expect(store.surveyZoomRequest.number == 2 && store.lightboxSettings.loupeScale != scale)
    }
}
