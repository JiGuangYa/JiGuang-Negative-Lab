import Foundation
import Testing
@testable import JNLCore

/// A scan drawn from a function of the density at a point (pixels, y down).
private func scan(width: Int = 600, height: Int = 400, _ density: (Double, Double) -> Double) -> ScanMap {
    var rgba = [Float]()
    rgba.reserveCapacity(width * height * 4)
    // The same grain in every run.
    var seed: UInt32 = 7
    for y in 0..<height {
        for x in 0..<width {
            var sum = 0.0
            for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                sum += density(Double(x) + dx, Double(y) + dy)
            }
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let grain = (Double(seed >> 16) / 65_535 - 0.5) * 0.02
            let light = Float(0.5 * pow(10, -(sum / 4 + grain)))
            rgba += [light, light * 0.6, light * 0.4, 1]
        }
    }
    return ScanMap(width: width, height: height, rgba: rgba)!
}

/// Turns the point back, as if the picture had been turned clockwise.
private func upright(_ x: Double, _ y: Double, _ degrees: Double, _ width: Double = 600, _ height: Double = 400) -> (x: Double, y: Double) {
    let angle = -degrees * .pi / 180
    let dx = x - width / 2, dy = y - height / 2
    return (width / 2 + dx * cos(angle) - dy * sin(angle), height / 2 + dx * sin(angle) + dy * cos(angle))
}

private let whole = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
private let landscape = PreviewCoordinateMapper(displayAspect: 1.5)

private func horizon(_ degrees: Double) -> ScanMap {
    scan { x, y in upright(x, y, degrees).y < 170 ? 1.1 : 0.4 }
}

@Suite struct AutoLevelTests {
    @Test(arguments: [-6.3, -1.2, 0, 0.4, 2.5, 7.8])
    func aHorizonIsMadeLevel(_ tilt: Double) throws {
        let reading = try #require(LevelFinder.readings(of: horizon(tilt), aperture: whole, mapper: landscape).picture)
        #expect(abs(reading.degrees + tilt) < 0.1)
        #expect(reading.reference == .picture)
        #expect(!reading.lines.isEmpty)
    }

    @Test func aTurnedOrMirroredPhotoIsLevelledAsItIsSeen() throws {
        // The horizon of an upright photo lies on its side on the scan.
        let scan = scan { x, y in upright(x, y, 2).x < 250 ? 1.1 : 0.4 }
        for (turns, flipped, degrees) in [(1, false, -2.0), (3, false, -2), (1, true, 2), (0, false, -2)] {
            let mapper = PreviewCoordinateMapper(
                quarterTurns: turns, horizontallyFlipped: flipped, displayAspect: turns % 2 == 0 ? 1.5 : 1 / 1.5
            )
            let reading = try #require(LevelFinder.readings(of: scan, aperture: whole, mapper: mapper).picture)
            #expect(abs(reading.degrees - degrees) < 0.12, "\(turns) turns, flipped: \(flipped)")
        }
    }

    @Test func wallsThatLeanTowardsEachOtherCountInTheMiddle() throws {
        // Six walls under a camera that looked up: each leans by its place.
        let scan = scan { x, y in
            let p = upright(x, y, 1.5)
            let spread = 1 + 0.0003 * (p.y - 200)
            let place = (p.x - 300) / spread + 300
            return Int(place / 50) % 2 == 0 ? 1.0 : 0.45
        }
        let reading = try #require(LevelFinder.readings(of: scan, aperture: whole, mapper: landscape).picture)
        #expect(abs(reading.degrees + 1.5) < 0.25)
    }

    @Test(arguments: [-2.0, 3.5, -6])
    func aPhotoThatWasTurnedIsJudgedAsBefore(_ tilt: Double) throws {
        // The film lies straight on the scan, the horizon on it does not.
        let scan = scan { x, y in
            guard x > 60, x < 540, y > 45, y < 355 else { return 0.05 }
            return upright(x, y, tilt).y < 190 ? 1.1 : 0.4
        }
        var photo = FilmAdjustments.neutral
        photo.geometryOrder = .scanFirst
        photo.straightenDegrees = -tilt
        var analysis = FilmAnalysis.fallback
        let level = ScanLevel(aspect: 1.5, degrees: -tilt), canvas = ScanCanvas(level)
        // The frame that is found once the scan is turned: as large, but upright.
        let width = 0.8 / canvas.scaleX, height = 0.775 / canvas.scaleY
        analysis.setManualAperture(.init(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height), on: level)
        let area = ScanFraming(photo, analysis: analysis, aspect: 1.5).levelArea
        #expect(abs(area.x - 0.1) < 0.002 && abs(area.width - 0.8) < 0.002)
        #expect(abs(area.y - 0.1125) < 0.002 && abs(area.height - 0.775) < 0.002)
        let readings = LevelFinder.readings(of: scan, aperture: area, mapper: landscape)
        #expect(abs(try #require(readings.picture).degrees + tilt) < 0.15)
        #expect(abs(try #require(readings.frame).degrees) < 0.15)
    }

    @Test func theEdgesOfTheFrameAreUsedWithoutLinesInThePicture() throws {
        let scan = scan { x, y in
            let p = upright(x, y, -1.8)
            guard p.x > 60, p.x < 540, p.y > 45, p.y < 355 else { return 0.05 }
            // Nothing but a soft round shape.
            return 0.6 + 0.4 * exp(-(pow(p.x - 280, 2) + pow(p.y - 210, 2)) / 9_000)
        }
        let aperture = NormalizedRect(x: 0.1, y: 0.11, width: 0.8, height: 0.78)
        let readings = LevelFinder.readings(of: scan, aperture: aperture, mapper: landscape)
        #expect(readings.picture == nil)
        let frame = try #require(readings[.automatic])
        #expect(frame.reference == .frame)
        #expect(abs(frame.degrees - 1.8) < 0.1)
        #expect(readings[.picture] == nil)

        // Also when nothing but the frame is displayed.
        let cut = PreviewCoordinateMapper(sourceViewport: aperture, displayAspect: 1.5 * 0.8 / 0.78)
        let alone = try #require(LevelFinder.readings(of: scan, aperture: aperture, mapper: cut).frame)
        #expect(abs(alone.degrees - 1.8) < 0.1)
    }

    @Test func grainAndRoundShapesSayNothing() {
        let plain = scan { _, _ in 0.7 }
        let round = scan { x, y in hypot(x - 300, y - 200) < 120 ? 1.1 : 0.5 }
        for scan in [plain, round] {
            let readings = LevelFinder.readings(of: scan, aperture: whole, mapper: landscape)
            #expect(readings[.automatic] == nil)
        }
    }

    @Test func aTiltThatWasMeantStays() {
        #expect(LevelFinder.readings(of: horizon(13), aperture: whole, mapper: landscape).picture == nil)
    }

    @Test func screenPointsFollowTheDisplayedPicture() {
        let aperture = NormalizedRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        let mapper = PreviewCoordinateMapper(sourceViewport: aperture, quarterTurns: 1, displayAspect: 1)
        // The top left of the aperture is the top right after a turn.
        let corner = mapper.screenPoint(NormalizedPoint(x: 0.1, y: 0.3))
        #expect(abs(corner.x - 1) < 1e-9 && abs(corner.y) < 1e-9)
        // Outside the aperture nothing is pulled in.
        #expect(mapper.screenPoint(NormalizedPoint(x: 0, y: 0.3)).y < 0)
    }
}
