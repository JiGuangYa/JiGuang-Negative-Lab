import Foundation
import Testing
import JNLCore

struct CompositeMaskTests {
    let gray = RGBValue(red: 0.5, green: 0.5, blue: 0.5)

    @Test func legacyEllipseHasNoNewFields() throws {
        let old = RadialLocalAdjustment()
        let encoded = try JSONEncoder().encode(old)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["components"] == nil && json["amount"] == nil && json["inverted"] == nil)
        let decoded = try JSONDecoder().decode(RadialLocalAdjustment.self, from: encoded)
        #expect(decoded.usesSingleEllipse)
        for x in stride(from: 0.0, through: 1, by: 0.01) {
            let p = NormalizedPoint(x: x, y: 0.41)
            #expect(decoded.weight(at: p, color: gray) == old.mask.weight(at: p))
        }
    }

    @Test func rangeUnionSubtractionAndAmount() throws {
        let red = RGBValue(red: 1, green: 0, blue: 0)
        let color = MaskComponent(kind: .color, sample: red, tolerance: 0.1)
        let light = MaskComponent(kind: .luminance, sample: gray, tolerance: 0.1)
        let hole = MaskComponent(subtract: true)
        var entry = RadialLocalAdjustment(components: [color, light, hole], amount: 0.4)
        let outside = NormalizedPoint(x: 0.1, y: 0.2)
        #expect(entry.weight(at: outside, color: red) == 0.4)
        #expect(entry.weight(at: outside, color: gray) == 0.4)
        #expect(entry.weight(at: .center, color: gray) == 0)
        entry.inverted = true
        #expect(entry.weight(at: .center, color: gray) == 0.4)
        let decoded = try JSONDecoder().decode(RadialLocalAdjustment.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        entry.amount = 2
        #expect(entry.clamped.amount == 1)
    }

    @Test func uprightGradientMapsBothEnds() throws {
        var a = FilmAdjustments.neutral
        let part = MaskComponent(kind: .linear, end: .init(x: 0.8, y: 0.25))
        a.localAdjustments = [RadialLocalAdjustment(components: [part])]
        let canvas = ScanCanvas(ScanLevel(aspect: 1.5, degrees: 12, vertical: 0.3))
        let moved = try #require(a.localAdjustments(on: canvas).first)
        let start = canvas.point(forScanPoint: part.shape.center), end = canvas.point(forScanPoint: part.end)
        let middle = NormalizedPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        #expect(moved.weight(at: start, color: gray, aspect: canvas.aspect) == 1)
        #expect(moved.weight(at: end, color: gray, aspect: canvas.aspect) < 1e-8)
        #expect(abs(moved.weight(at: middle, color: gray, aspect: canvas.aspect) - 0.5) < 1e-8)
    }
}

extension CompositeMaskTests {
    @Test func maskOverlayTracksAnInsetTurnedFrame() {
        let mapper = PreviewCoordinateMapper(
            sourceViewport: .init(x: 0.19, y: 0.18, width: 0.63, height: 0.51),
            quarterTurns: 1, horizontallyFlipped: true, displayAspect: 0.6,
            crop: .init(x: 0.11, y: 0.24, width: 0.77, height: 0.57),
            level: .init(aspect: 1.5, degrees: 6, vertical: 0.23, horizontal: -0.31))
        let matrices = mapper.matrices
        func transform(_ p: NormalizedPoint, by m: [Double]) -> NormalizedPoint {
            let w = m[6] * p.x + m[7] * p.y + m[8]
            return .init(x: (m[0] * p.x + m[1] * p.y + m[2]) / w, y: (m[3] * p.x + m[4] * p.y + m[5]) / w)
        }
        for point in [NormalizedPoint.center, .init(x: 0.1, y: 0.7), .init(x: 0.9, y: 0.2)] {
            let scan = mapper.sourcePoint(forDisplayPoint: point)
            let overlay = transform(point, by: matrices.toScan)
            let handle = transform(scan, by: matrices.toPicture)
            #expect(hypot(overlay.x - scan.x, overlay.y - scan.y) < 1e-8)
            #expect(hypot(handle.x - point.x, handle.y - point.y) < 1e-8)
        }
    }
}
