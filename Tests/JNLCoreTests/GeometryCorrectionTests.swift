import Foundation
import JNLCore
import Testing

@Suite("JNLCore keystone and geometry correction")
struct GeometryCorrectionTests {
    private func close(_ lhs: Double, _ rhs: Double, _ tolerance: Double = 1e-9) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    @Test("Without keystone the correction equals plain straightening")
    func matchesStraightening() {
        let correction = GeometryCorrection(aspect: 1.5, straightenDegrees: 4)
        #expect(close(correction.cropScale, StraightenGeometry.cropScale(aspect: 1.5, degrees: 4)))
        #expect(GeometryCorrection(aspect: 1.5).isIdentity)
        let mapper = PreviewCoordinateMapper(straightenDegrees: 4, displayAspect: 1.5)
        let point = correction.displayPoint(forOrientedPoint: (x: 0.7, y: 0.2))
        let mapped = mapper.displayPoint(forOrientedPoint: NormalizedPoint(x: 0.7, y: 0.2))
        #expect(close(point.x, mapped.x) && close(point.y, mapped.y))
    }

    @Test("Keystone maps the frame corners onto the widened and narrowed edges")
    func cornerMapping() {
        let corners = GeometryCorrection.keystoneCorners(aspect: 1.5, vertical: 0.5, horizontal: 0)
        // Positive vertical keystone widens the top edge and narrows the bottom.
        #expect(corners[1].x - corners[0].x > 1.5)
        #expect(corners[2].x - corners[3].x < 1.5)
        let correction = GeometryCorrection(aspect: 1.5, keystoneVertical: 0.5)
        #expect(correction.cropScale < 1 && correction.cropScale > 0.5)
        // The frame center stays centered.
        let center = correction.displayPoint(forOrientedPoint: (x: 0.5, y: 0.5))
        #expect(close(center.x, 0.5, 1e-6))
    }

    @Test("Display and oriented points round-trip under keystone and straighten")
    func roundTrip() {
        let correction = GeometryCorrection(
            aspect: 0.66,
            straightenDegrees: -3.5,
            keystoneVertical: -0.4,
            keystoneHorizontal: 0.3
        )
        for x in stride(from: 0.05, through: 0.95, by: 0.15) {
            for y in stride(from: 0.05, through: 0.95, by: 0.15) {
                let oriented = correction.orientedPoint(forDisplayPoint: (x: x, y: y))
                // Every displayed point comes from inside the original frame.
                #expect(oriented.x >= -1e-9 && oriented.x <= 1 + 1e-9)
                #expect(oriented.y >= -1e-9 && oriented.y <= 1 + 1e-9)
                let back = correction.displayPoint(forOrientedPoint: oriented)
                #expect(close(back.x, x, 1e-9) && close(back.y, y, 1e-9))
            }
        }
    }

    @Test("The crop is the largest centered rectangle without empty areas")
    func cropIsMaximal() {
        let correction = GeometryCorrection(aspect: 1.5, straightenDegrees: 2, keystoneVertical: 0.6)
        func inside(_ scale: Double) -> Bool {
            // Display corners of a crop `scale / cropScale` times the chosen one.
            let factor = scale / correction.cropScale
            return [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)].allSatisfy { corner in
                let display = (x: (corner.0 - 0.5) * factor + 0.5, y: (corner.1 - 0.5) * factor + 0.5)
                let oriented = correction.orientedPoint(forDisplayPoint: display)
                return oriented.x >= -1e-6 && oriented.x <= 1 + 1e-6 && oriented.y >= -1e-6 && oriented.y <= 1 + 1e-6
            }
        }
        #expect(inside(correction.cropScale))
        #expect(!inside(correction.cropScale * 1.01))
    }

    @Test("Mask radii follow the local keystone stretch")
    func localRadii() {
        let mapper = PreviewCoordinateMapper(displayAspect: 1.5, keystoneVertical: 0.8)
        let radii = NormalizedPoint(x: 0.004, y: 0.004)
        for center in [NormalizedPoint(x: 0.5, y: 0.85), NormalizedPoint(x: 0.3, y: 0.2)] {
            let display = mapper.displayRadii(forSourceRadii: radii, at: center)
            let origin = mapper.displayPoint(forSourcePoint: center)
            let right = mapper.displayPoint(forSourcePoint: NormalizedPoint(x: center.x + radii.x, y: center.y))
            let up = mapper.displayPoint(forSourcePoint: NormalizedPoint(x: center.x, y: center.y + radii.y))
            let expectedX = hypot((right.x - origin.x) * 1.5, right.y - origin.y) / 1.5
            let expectedY = hypot((up.x - origin.x) * 1.5, up.y - origin.y)
            #expect(abs(display.x - expectedX) <= expectedX * 0.01)
            #expect(abs(display.y - expectedY) <= expectedY * 0.01)
            let back = mapper.sourceRadii(forDisplayRadii: display, at: center)
            #expect(close(back.x, radii.x) && close(back.y, radii.y))
        }
        // Positive vertical keystone widens the top, so masks there grow.
        let top = mapper.displayRadii(forSourceRadii: radii, at: NormalizedPoint(x: 0.5, y: 0.85))
        let bottom = mapper.displayRadii(forSourceRadii: radii, at: NormalizedPoint(x: 0.5, y: 0.15))
        #expect(top.x > bottom.x * 1.1)
        // Without a center the uniform crop scale applies.
        #expect(close(mapper.displayRadii(forSourceRadii: radii).x, radii.x / mapper.straightenScale))
    }

    @Test("Keystone is per-frame geometry for presets and opt-in for sync")
    func presetAndSync() throws {
        let corrected = FilmAdjustments(keystoneVertical: 0.3, keystoneHorizontal: -0.2)
        #expect(corrected.reusablePresetAdjustments.keystoneVertical == nil)
        #expect(corrected.applyingPreset(FilmAdjustments()).keystoneVertical == 0.3)
        #expect(FilmAdjustments().pasting(corrected, groups: .standard).keystoneHorizontal == nil)
        #expect(FilmAdjustments().pasting(corrected, groups: .orientation).keystoneHorizontal == -0.2)
        #expect(FilmAdjustments(keystoneVertical: 4).resolvedKeystoneVertical == 1)
        let decoded = try JSONDecoder().decode(FilmAdjustments.self, from: JSONEncoder().encode(FilmAdjustments()))
        #expect(decoded.keystoneVertical == nil && !decoded.hasGeometryCorrection)
    }
}
