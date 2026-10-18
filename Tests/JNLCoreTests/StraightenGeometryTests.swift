import Foundation
import JNLCore
import Testing

@Suite("JNLCore straightening")
struct StraightenGeometryTests {
    private func close(_ lhs: Double, _ rhs: Double, _ tolerance: Double = 1e-9) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    @Test("Crop scale is 1 when level and shrinks symmetrically with the angle")
    func cropScale() {
        #expect(StraightenGeometry.cropScale(aspect: 1.5, degrees: 0) == 1)
        let three = StraightenGeometry.cropScale(aspect: 1.5, degrees: 3)
        #expect(close(three, StraightenGeometry.cropScale(aspect: 1.5, degrees: -3)))
        #expect(three < 1 && three > StraightenGeometry.cropScale(aspect: 1.5, degrees: 10))
        // Landscape 3:2 at 3°: the height constraint binds.
        let radians = 3.0 * .pi / 180
        #expect(close(three, 1 / (1.5 * sin(radians) + cos(radians))))
        // Portrait images are limited by the mirrored constraint.
        #expect(close(
            StraightenGeometry.cropScale(aspect: 1 / 1.5, degrees: 3),
            three
        ))
    }

    @Test("Angles are clamped and non-finite values ignored")
    func clamping() {
        #expect(StraightenGeometry.clampedDegrees(nil) == 0)
        #expect(StraightenGeometry.clampedDegrees(.nan) == 0)
        #expect(StraightenGeometry.clampedDegrees(90) == StraightenGeometry.maximumDegrees)
        #expect(FilmAdjustments(straightenDegrees: -120).resolvedStraightenDegrees == -StraightenGeometry.maximumDegrees)
    }

    @Test("Mapper round-trips display points and rotates clockwise for positive angles")
    func mapperRoundTrip() {
        let mapper = PreviewCoordinateMapper(
            quarterTurns: 1,
            horizontallyFlipped: true,
            straightenDegrees: 4.5,
            displayAspect: 1.5
        )
        for x in stride(from: 0.1, through: 0.9, by: 0.2) {
            for y in stride(from: 0.1, through: 0.9, by: 0.2) {
                let display = NormalizedPoint(x: x, y: y)
                let back = mapper.displayPoint(forSourcePoint: mapper.sourcePoint(forDisplayPoint: display))
                #expect(close(back.x, x, 1e-9) && close(back.y, y, 1e-9))
            }
        }
        let center = mapper.displayPoint(forOrientedPoint: NormalizedPoint(x: 0.5, y: 0.5))
        #expect(close(center.x, 0.5) && close(center.y, 0.5))

        // A point right of center moves down on screen when rotating clockwise.
        let level = PreviewCoordinateMapper(straightenDegrees: 5, displayAspect: 1.5)
        let right = level.displayPoint(forOrientedPoint: NormalizedPoint(x: 0.8, y: 0.5))
        #expect(right.y > 0.5)
        // Corners of the oriented image fall outside the cropped display.
        let corner = level.displayPoint(forOrientedPoint: NormalizedPoint(x: 0, y: 0))
        #expect(corner.x < 0 || corner.y < 0)
    }

    @Test("Mask radii scale with the straighten crop")
    func radiiScale() {
        let level = PreviewCoordinateMapper(displayAspect: 1.5)
        let tilted = PreviewCoordinateMapper(straightenDegrees: 6, displayAspect: 1.5)
        let radii = NormalizedPoint(x: 0.2, y: 0.1)
        let plain = level.displayRadii(forSourceRadii: radii)
        let rotated = tilted.displayRadii(forSourceRadii: radii)
        #expect(close(rotated.x, plain.x / tilted.straightenScale))
        let back = tilted.sourceRadii(forDisplayRadii: rotated)
        #expect(close(back.x, radii.x) && close(back.y, radii.y))
    }

    @Test("Level line correction for near-horizontal and near-vertical lines")
    func levelingLine() {
        // A horizon dropping 5° to the right needs a 5° counter-clockwise turn.
        let dy = tan(5 * Double.pi / 180)
        let horizontal = StraightenGeometry.levelingDegrees(currentDegrees: 0, dx: 1, dy: dy)
        #expect(horizontal.map { close($0, -5, 1e-9) } == true)
        // Drawing right-to-left describes the same line.
        let reversed = StraightenGeometry.levelingDegrees(currentDegrees: 0, dx: -1, dy: -dy)
        #expect(reversed.map { close($0, -5, 1e-9) } == true)
        // A vertical edge leaning right at the bottom needs a clockwise turn.
        let vertical = StraightenGeometry.levelingDegrees(currentDegrees: 1, dx: dy, dy: 1)
        #expect(vertical.map { close($0, 6, 1e-9) } == true)
        #expect(StraightenGeometry.levelingDegrees(currentDegrees: 0, dx: 0, dy: 0) == nil)
    }

    @Test("Straightening is per-frame geometry for presets and opt-in for sync")
    func presetAndSyncSemantics() throws {
        let tilted = FilmAdjustments(exposure: 0.4, straightenDegrees: 2.5)
        #expect(tilted.reusablePresetAdjustments.straightenDegrees == nil)
        let applied = tilted.applyingPreset(FilmAdjustments(exposure: -0.3))
        #expect(applied.straightenDegrees == 2.5)
        #expect(applied.exposure == -0.3)

        let target = FilmAdjustments()
        #expect(target.pasting(tilted, groups: .standard).straightenDegrees == nil)
        #expect(target.pasting(tilted, groups: .orientation).straightenDegrees == 2.5)

        let legacy = try JSONEncoder().encode(FilmAdjustments())
        let json = String(decoding: legacy, as: UTF8.self)
        #expect(!json.contains("straightenDegrees"))
        let decoded = try JSONDecoder().decode(FilmAdjustments.self, from: legacy)
        #expect(decoded.straightenDegrees == nil)
        #expect(decoded.resolvedStraightenDegrees == 0)
    }
}
