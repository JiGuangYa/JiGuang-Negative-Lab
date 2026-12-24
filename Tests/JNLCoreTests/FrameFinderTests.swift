import Foundation
import Testing
@testable import JNLCore

/// Film as a camera sees it: `frame` in pixels of an upright scan, clear film
/// around it, holes beyond, neighbours beside it.
private struct Strip {
    var width = 720, height = 480
    var frame = (x0: 150.0, y0: 100.0, x1: 570.0, y1: 380.0)
    var tilt = 0.0
    var base = 0.35
    /// What lies beside the film.
    var beyond = 3.0
    var filmTop = 45.0, filmBottom = 435.0
    var hasHoles = true
    var grain = 0.03
    var picture: (Double, Double) -> Double = { u, v in
        // Sky, ground, a house and a tree.
        if u > 0.2, u < 0.5, v > 0.35, v < 0.75 { return 0.75 }
        if hypot(u - 0.75, (v - 0.4) * 0.67) < 0.1 { return 0.55 }
        return v < 0.62 ? 1.5 - 0.4 * v : 0.62 + 0.2 * v
    }

    func density(_ px: Double, _ py: Double) -> Double {
        let angle = tilt * .pi / 180, cx = Double(width) / 2, cy = Double(height) / 2
        // `tilt` is how far the film leans clockwise.
        let x = cx + (px - cx) * cos(angle) + (py - cy) * sin(angle), y = cy - (px - cx) * sin(angle) + (py - cy) * cos(angle)
        guard y > filmTop, y < filmBottom else { return beyond }
        let pitch = (frame.x1 - frame.x0) * 38 / 36
        let k = ((x - frame.x0) / pitch).rounded(.down)
        let u = (x - frame.x0 - k * pitch) / (frame.x1 - frame.x0), v = (y - frame.y0) / (frame.y1 - frame.y0)
        if u < 1, v > 0, v < 1 { return base + (abs(k) < 1 ? picture(u, v) : picture(1 - u, v)) }
        if hasHoles, (y - filmTop > 12 && y - filmTop < 38) || (filmBottom - y > 12 && filmBottom - y < 38),
           (x / 53).truncatingRemainder(dividingBy: 1) < 0.42 { return 0 }
        return base
    }

    func scan() -> ScanMap {
        var rgba = [Float]()
        rgba.reserveCapacity(width * height * 4)
        var seed: UInt32 = 7
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0.0
                for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] { sum += density(Double(x) + dx, Double(y) + dy) }
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let light = Float(0.8 * pow(10, -(sum / 4 + (Double(seed >> 16) / 65_535 - 0.5) * grain)))
                rgba += [light, light * 0.6, light * 0.35, 1]
            }
        }
        return ScanMap(width: width, height: height, rgba: rgba)!
    }

    /// The largest distance of a side from where it is, in pixels.
    func error(_ found: FrameFinder.Result) -> Double {
        let canvas = ScanCanvas(found.level), f = found.frame
        let w = Double(width), h = Double(height), angle = tilt * .pi / 180
        return [(f.x, f.maxY, frame.x0, frame.y0), (f.maxX, f.maxY, frame.x1, frame.y0),
                (f.maxX, f.y, frame.x1, frame.y1), (f.x, f.y, frame.x0, frame.y1)].map { x, y, tx, ty in
            let p = canvas.scanPoint(for: NormalizedPoint(x: x, y: y))
            let dx = tx - w / 2, dy = ty - h / 2
            return hypot(p.x * w - (w / 2 + dx * cos(angle) - dy * sin(angle)), (1 - p.y) * h - (h / 2 + dx * sin(angle) + dy * cos(angle)))
        }.max()!
    }
}

@Suite struct FrameFinderTests {
    @Test(arguments: [-7.5, -3.1, -0.4, 0, 1.3, 4, 8.8])
    func aTiltedFrameIsFoundUpright(_ tilt: Double) throws {
        var strip = Strip()
        strip.tilt = tilt
        let found = try #require(FrameFinder.find(in: strip.scan()))
        #expect(abs(found.level.degrees + tilt) < 0.06, "\(found.level.degrees)")
        #expect(strip.error(found) < 1.6, "\(found)")
        #expect(found.sides == 4)
    }

    /// The light table beside the film, a dark holder, film without holes and
    /// a square frame.
    @Test func whatLiesBesideTheFilmDoesNotMatter() throws {
        for (beyond, base, hasHoles) in [(0.0, 0.35, true), (3.0, 0.2, true), (0, 0.25, false), (3, 0.5, false)] {
            var strip = Strip()
            strip.beyond = beyond
            strip.base = base
            strip.hasHoles = hasHoles
            strip.tilt = 2.2
            let found = try #require(FrameFinder.find(in: strip.scan()), "\(beyond) \(base) \(hasHoles)")
            #expect(strip.error(found) < 1.6, "\(beyond) \(base) \(hasHoles) \(found)")
        }
        var square = Strip()
        square.frame = (200, 80, 520, 400)
        square.hasHoles = false
        square.tilt = -1.7
        let found = try #require(FrameFinder.find(in: square.scan()))
        #expect(square.error(found) < 1.6, "\(found)")
    }

    /// Unexposed shadows are as clear as the film around them.
    @Test func aNightPictureWithClearCornersKeepsItsFrame() throws {
        var strip = Strip()
        strip.tilt = 1.5
        strip.picture = { u, v in
            // A lit street under a black sky.
            v < 0.3 ? (u > 0.55 ? 0.3 : 0) : u > 0.35 && u < 0.5 && v < 0.6 ? 1.6 : 0.25 + 0.4 * v
        }
        let found = try #require(FrameFinder.find(in: strip.scan()))
        #expect(strip.error(found) < 2.5, "\(found)")
    }

    /// The film fills the scan and one side lies beyond it.
    @Test func aSideBeyondTheScanFollowsFromTheOthers() throws {
        var strip = Strip()
        strip.frame = (-6, 20, 624, 440)
        strip.filmTop = -60
        strip.filmBottom = 540
        let found = try #require(FrameFinder.find(in: strip.scan()))
        #expect(found.sides == 3 && found.frame.x < 0.005)
        #expect(abs(found.frame.maxX * 720 - 624) < 1.5 && abs((1 - found.frame.maxY) * 480 - 20) < 1.5, "\(found)")
    }

    @Test func aMaskThatCoversTheClearFilmIsTheFrame() throws {
        var strip = Strip()
        strip.filmTop = 100
        strip.filmBottom = 380
        strip.tilt = -2
        let inner = strip
        // Dark on all four sides.
        let scan = Strip.masked(inner)
        let found = try #require(FrameFinder.find(in: scan))
        #expect(strip.error(found) < 1.6, "\(found)")
    }

    @Test func aPictureWithoutFilmAroundItHasNoFrame() {
        var strip = Strip()
        strip.frame = (-40, -30, 760, 510)
        strip.filmTop = -100
        strip.filmBottom = 700
        #expect(FrameFinder.find(in: strip.scan()) == nil)
    }
}

private extension Strip {
    /// The same frame behind a black mask.
    static func masked(_ strip: Strip) -> ScanMap {
        var masked = strip
        let picture = strip.picture, base = strip.base
        masked.filmTop = -1000
        masked.filmBottom = 2000
        masked.hasHoles = false
        // Clear film turns into the mask, the picture keeps its density.
        masked.base = 3
        masked.picture = { u, v in base + picture(u, v) - 3 }
        return masked.scan()
    }
}
