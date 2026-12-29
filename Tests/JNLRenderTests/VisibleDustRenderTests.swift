import JNLCore
import JNLRender
import Testing

struct VisibleDustRenderTests {
    @Test func onlyAcceptedSpecksChangeExports() throws {
        let w = 200, h = 140
        var rgba = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let first = (x - 48) * (x - 48) + (y - 48) * (y - 48) <= 4
                let second = (x - 144) * (x - 144) + (y - 90) * (y - 90) <= 4
                let value: Float = first ? 0.4 : second ? 0.92 : 1
                let i = (y * w + x) * 4
                rgba[i] = 0.6 * value
                rgba[i + 1] = 0.38 * value
                rgba[i + 2] = 0.22 * value
            }
        }
        let source = try LinearImage(width: w, height: h, rgba: rgba, rowOrder: .bottomToTop)
        let manual = HealSpot(points: [.init(x: 48.5 / 200, y: 48.5 / 140)], radius: 0.032,
                              source: .init(x: 0.36, y: 0.3), isSourceManual: true)
        var request = RenderRequest(source: source, adjustments: .neutral, isConverted: false, target: .export(.standardJPEG))
        request.adjustments.healSpots = [manual]
        request.adjustments.rotationQuarterTurns = 1
        let before = try Renderer.render(request).image.data
        let detection = try Renderer.detectDust(request, sensitivity: 0, existing: [manual])
        #expect(detection.channel == .visible && detection.spots.count == 1)
        var spot = try #require(detection.spots.first)
        #expect(spot.needsReview && !spot.isEnabled && spot.origin == .automatic && spot.source != spot.anchor)
        #expect(abs(spot.anchor.x * 200 - 144.5) < 1 && abs(spot.anchor.y * 140 - 90.5) < 1)
        request.adjustments.healSpots = [manual, spot]
        #expect(try Renderer.render(request).image.data == before)
        let again = try Renderer.detectDust(request, sensitivity: 0, existing: [manual, spot])
        #expect(again.spots.isEmpty)
        spot.isPendingReview = false
        spot.isEnabled = true
        request.adjustments.healSpots = [manual, spot]
        #expect(try Renderer.render(request).image.data != before)
    }
}
