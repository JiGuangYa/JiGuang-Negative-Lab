import Foundation
import Testing
@testable import JNLCore

/// Each trial is a new roll of three negatives, or one intentionally empty gate.
/// Labels come only from the operator applied here. The second set changes both
/// the image generator and the optics, not just the random seed.
@Suite(.serialized)
struct CopyScanTests {
    private enum Scene: String, CaseIterable {
        case sharp, soft, portrait, blank, grain, mixed, directional, corner, dark, clipped
    }
    private let gate = NormalizedRect(x: 0.10, y: 0.10, width: 0.80, height: 0.80)
    private func frame(_ rect: NormalizedRect? = nil) -> ScanFraming {
        var a = FilmAnalysis.fallback
        a.manualAperture = rect ?? gate
        return ScanFraming(FilmAdjustments(), analysis: a, aspect: 1.5)
    }

    // Running box convolution, two passes per axis. Per-axis variance of the
    // kernel = 2r(r+1)/3. Spread is specified in scan pixels, before grain.
    private func blur(_ image: inout [Float], _ width: Int, _ height: Int, _ r: Int) {
        for _ in 0..<2 {
            for (step, rows, length) in [(1, height, width), (width, width, height)] {
                let before = image
                for line in 0..<rows {
                    let start = step == 1 ? line * width : line
                    var sum: Float = 0
                    for i in 0..<length {
                        sum += before[start + step * i]
                        if i > r * 2 { sum -= before[start + step * (i - 2 * r - 1)] }
                        if i >= r * 2 { image[start + step * (i - r)] = sum / Float(2 * r + 1) }
                    }
                }
            }
        }
    }

    private func scan(_ scene: Scene, seed: Int, held: Bool = false, dx: Double = 0, dy: Double = 0,
                      falloff: Double = 0, compact: Bool = false) throws -> ScanMap {
        let w = compact ? 360 : 840, h = w * 2 / 3
        var bits = UInt32(seed)
        func noise() -> Float {
            bits = 1664525 &* bits &+ 1013904223
            return Float(bits >> 8) / 16_777_216 - 0.5
        }
        var image = [Float](repeating: 0.31, count: w * h)
        if ![.blank, .grain].contains(scene) {
            let grid = (0..<16384).map { _ in noise() }
            for y in 0..<h {
                for x in 0..<w {
                    let col = held ? (x + y / 3) / 13 : x / (9 + seed % 5)
                    let row = held ? (y + (w - x) / 5) / 9 : y / (12 + seed % 3)
                    image[y * w + x] += grid[row * 128 + col] * (held ? 0.29 : 0.39)
                }
            }
        }
        if scene == .portrait {
            // Synthetic head-and-shoulders portrait in front of the textured
            // background. Keep the eye plane in focus. Move it in the holdout.
            for y in 0..<h {
                let dy = Double(y) / Double(h) - 0.44
                for x in 0..<w {
                    let dx = Double(x) / Double(w) - (held ? 0.55 : 0.5)
                    let face = dx * dx / 0.0144 + dy * dy / 0.0529
                    if face < 1 {
                        let eye = abs(abs(dx) - 0.046) < 0.023 && abs(dy + 0.035) < 0.012
                        let mouth = abs(dx) < 0.045 && abs(dy - 0.10 + dx * dx * 4) < 0.008
                        let hair = dy < -0.13 || (dy < 0 && face > 0.80)
                        image[y * w + x] = eye || mouth || hair ? 0.17 : 0.42 + 0.05 * noise()
                    } else if dy > 0.19 + 3 * dx * dx {
                        image[y * w + x] = 0.22 + 0.12 * image[y * w + x]
                    }
                }
            }
        }
        var spread = image
        if [.soft, .portrait, .mixed, .directional, .corner].contains(scene) {
            blur(&spread, w, h, held ? 3 : 2)
        }
        var rgba = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            let v = (Double(y) / Double(h) - 0.1) / 0.8
            for x in 0..<w {
                let u = (Double(x) / Double(w) - 0.1) / 0.8, i = y * w + x
                guard (0...1).contains(u), (0...1).contains(v) else {
                    // High-contrast carrier and clear sprockets outside the aperture.
                    let hole: Float = (x / 14 + y / 21).isMultiple(of: 2) ? 1.2 : 0
                    for c in 0...2 { rgba[i * 4 + c] = hole }
                    continue
                }
                let xx = u - 0.5, yy = v - 0.5
                let mix: Double
                switch scene {
                case .soft: mix = 1
                case .portrait:
                    // A sharp oval with background well out of focus.
                    mix = min(1, max(0, (xx * xx * 2.4 + yy * yy - 0.056) * 45))
                case .corner: mix = min(1, max(0, (0.71 - u - v) * 6))
                case .directional: mix = min(1, max(0, (u - 0.54) * 5))
                case .mixed: mix = seed % 3 == 0 && v < 0.38 ? 1 : 0
                default: mix = 0
                }
                let level = image[i] + Float(mix) * (spread[i] - image[i])
                let factor = Float(exp2(dx * xx + dy * yy - falloff * (xx * xx + yy * yy)))
                let amplitude: Float = scene == .grain ? 0.18 : (held ? 0.028 : 0.012)
                let signal = level * factor * (1 + noise() * amplitude)
                let value = scene == .dark ? signal * 0.01 : scene == .clipped ? 0.84 + signal * 0.5 : signal
                rgba[i * 4] = value * 1.25
                rgba[i * 4 + 1] = value
                rgba[i * 4 + 2] = value * 0.72
            }
        }
        return try #require(ScanMap(width: w, height: h, rgba: rgba))
    }

    private func evaluate(held: Bool) throws {
        let group = held ? "holdout" : "test", n = held ? 3 : 2
        for scene in Scene.allCases {
            let expected: Set<ScanLocation> = scene == .directional ? [.topRight, .bottomRight] : scene == .corner ? [.topLeft] : []
            var hits = 0, falseAlarms = 0, abstained = 0
            for trial in 0..<n {
                let scans = try (0..<3).compactMap { (i: Int) -> CopyFocus? in
                    let seed = (held ? 701 : 11) + trial * 3 + i
                    let map = try scan(scene, seed: seed, held: held, dx: 0.16 * Double(i - 1), falloff: held ? 1.2 : 0.6)
                    return CopyFocus(map, framing: frame())
                }
                let report = CopyFocus.report(scans)
                guard let corners = report.corners else { abstained += 1; continue }
                if !corners.isEmpty {
                    if Set(corners) == expected { hits += 1 } else { falseAlarms += 1 }
                }
            }
            print("copy \(group) focus \(scene.rawValue) n=\(n) detected=\(hits) false=\(falseAlarms) abstained=\(abstained)")
            #expect(falseAlarms == 0)
            if !expected.isEmpty { #expect(hits == n) }
            if scene == .sharp { #expect(abstained == 0) }
            if [.blank, .grain, .dark, .clipped, .soft, .portrait].contains(scene) { #expect(abstained == n) }
        }
        for (scene, dx, dy, expected) in [
            (Scene.blank, 0.0, 0.0, nil as ScanLocation?), (.blank, 0.62, 0, .left),
            (.blank, 0, -0.71, .bottom), (.sharp, 0.7, 0, nil), (.dark, 0, 0, nil),
            (.clipped, 0, 0, nil), (.grain, 0, 0, nil)
        ] {
            var hits = 0, falseAlarms = 0, abstained = 0
            for trial in 0..<n {
                let map = try scan(scene, seed: (held ? 1200 : 20) + trial, held: held, dx: dx, dy: dy,
                                   falloff: held ? 1.35 : 0.8, compact: true)
                guard let light = BlankLight(map, framing: frame()) else { abstained += 1; continue }
                if let side = light.darkSide {
                    if side == expected { hits += 1 } else { falseAlarms += 1 }
                    #expect(abs(light.differenceEV - 0.75 * max(abs(dx), abs(dy))) < 0.04)
                }
            }
            print("copy \(group) light \(scene.rawValue) dx=\(dx) dy=\(dy) n=\(n) detected=\(hits) false=\(falseAlarms) abstained=\(abstained)")
            #expect(falseAlarms == 0)
            if expected != nil { #expect(hits == n) }
            if scene == .blank { #expect(abstained == 0) }
            if [.sharp, .dark, .clipped].contains(scene) { #expect(abstained == n) }
        }
    }

    @Test func testSet() throws { try evaluate(held: false) }
    @Test func heldOutSet() throws { try evaluate(held: true) }

    @Test func tiltedGateAndInvalidMeasurements() throws {
        var a = FilmAnalysis.fallback, settings = FilmAdjustments()
        settings.geometryOrder = .scanFirst
        settings.straightenDegrees = 8
        settings.keystoneHorizontal = 0.04
        a.manualAperture = .init(x: 0.20, y: 0.28, width: 0.56, height: 0.54)
        a.manualApertureLevel = settings.scanLevel(aspect: 1.5)
        let f = ScanFraming(settings, analysis: a, aspect: 1.5)
        let w = 540, h = 360
        var pixels = [Float]()
        for y in 0..<h {
            for x in 0..<w {
                let p = NormalizedPoint(x: Double(x) / Double(w), y: 1 - Double(y) / Double(h))
                let u = f.canvas!.point(forScanPoint: p)
                let level = f.showsPoint(p) ? Float(0.4 * exp2(0.84 - 1.5 * u.y)) : Float.nan
                pixels += [level, level, level, 1]
            }
        }
        let m = try #require(ScanMap(width: w, height: h, rgba: pixels))
        let light = try #require(BlankLight(m, framing: f))
        #expect(light.darkSide == .top && abs(light.differenceEV - 0.6075) < 0.01)
        let mask = [UInt8](repeating: 2, count: w * h)
        let clipped = try #require(ScanMap(width: w, height: h, rgba: pixels, clippingMode: .sensor, clippingMask: mask))
        #expect(BlankLight(clipped, framing: f) == nil)
        #expect(BlankLight(m, framing: frame(.wholeFrame)) == nil)
    }

    @Test func sameScanAndIncompatibleFramingDoNotMakeARoll() throws {
        let m = try scan(.corner, seed: 1)
        let a = try #require(CopyFocus(m, framing: frame()))
        let b = try #require(CopyFocus(try scan(.corner, seed: 2), framing: frame()))
        let c = CopyFocus(try scan(.corner, seed: 3), framing: frame(.init(x: 0.22, y: 0.18, width: 0.65, height: 0.7)))
        #expect(CopyFocus.report([a]).corners == nil)
        let duplicate = CopyFocus.report([a, a, b] + [c].compactMap { $0 })
        #expect(duplicate.count == 2 && duplicate.corners == nil)
        #expect(ScanLocation.topLeft.oriented(turns: 1, flipped: false) == .topRight)
        #expect(ScanLocation.topLeft.oriented(turns: 1, flipped: true) == .topLeft)
        #expect(ScanLocation.left.oriented(turns: 3, flipped: false) == .bottom)
    }
}
