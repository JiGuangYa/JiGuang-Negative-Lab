import Foundation

/// A translation of a few percent, a half turn or turning the film over
/// should not change the picture. Work in density so a change of exposure
/// adds a constant. Never use the holder, sprockets or the developed look.
public enum RetakeFinder {
    private static let side = 96

    public struct Sample: Sendable {
        fileprivate let density: [Double]
        fileprivate let detail: [Double]
        fileprivate let coarse: [Double]
        fileprivate let energy: [Double]
        fileprivate let inside: [Bool]

        public init?(_ scan: ScanMap, frame: NormalizedRect = .wholeFrame) {
            let n = RetakeFinder.side
            // Border detection can vary between captures. Keep the sensor
            // scale for a full-size gate and mask out everything outside it.
            // A small gate needs the extra detail of a closer view.
            let aperture = frame.clamped()
            let box = aperture.width >= 0.6 && aperture.height >= 0.6 ? NormalizedRect.wholeFrame : aperture
            let w = Double(scan.width) * box.width, h = Double(scan.height) * box.height
            guard w >= Double(n) * 1.25, h >= Double(n) * 1.25 else { return nil }
            let left = Double(scan.width) * box.x + 0.1 * w
            let top = Double(scan.height) * (1 - box.maxY) + 0.1 * h
            let raw = scan.density
            var values = [Double](), focus = [Double]()
            var small = [Double](repeating: 0, count: 16 * 16)
            for y in 0..<n {
                let y0 = Int(top + 0.8 * h * Double(y) / Double(n))
                let y1 = Int(top + 0.8 * h * Double(y + 1) / Double(n))
                for x in 0..<n {
                    let x0 = Int(left + 0.8 * w * Double(x) / Double(n))
                    let x1 = Int(left + 0.8 * w * Double(x + 1) / Double(n))
                    var total = 0.0, gradient = 0.0
                    for row in y0..<y1 {
                        for column in x0..<x1 {
                            let i = row * scan.width + column
                            total += Double(raw[i])
                            let dx = Double(raw[i+1] - raw[i-1]), dy = Double(raw[i+scan.width] - raw[i-scan.width])
                            gradient += dx * dx + dy * dy
                        }
                    }
                    let count = Double((x1 - x0) * (y1 - y0))
                    guard count > 0 else { return nil }
                    values.append(total / count)
                    focus.append(gradient / count)
                    small[y / 6 * 16 + x / 6] += total / count / 36
                }
            }
            let x0 = (aperture.x * Double(scan.width) - left) / (0.8 * w) * Double(n)
            let y0 = ((1 - aperture.maxY) * Double(scan.height) - top) / (0.8 * h) * Double(n)
            let x1 = x0 + aperture.width / box.width * Double(n) / 0.8
            let y1 = y0 + aperture.height / box.height * Double(n) / 0.8
            inside = values.indices.map {
                let x = Double($0 % n), y = Double($0 / n)
                return x >= x0 + 3 && x + 4 <= x1 && y >= y0 + 3 && y + 4 <= y1
            }
            var high = values
            var texture = 0.0
            for y in 3..<(n - 3) {
                for x in 3..<(n - 3) {
                    let i = y * n + x
                    high[i] -= (values[i-3] + values[i+3] + values[i-3*n] + values[i+3*n]) / 4
                    texture += high[i] * high[i]
                }
            }
            // An empty frame or a smooth gradient cannot identify a negative.
            guard texture > 0.000025 * Double(n * n) else { return nil }
            density = values
            energy = focus
            detail = high
            coarse = small
        }
    }

    public struct Match: Sendable {
        /// RMS density gradient on the common interior, in milli-D.
        public let first: Double
        public let second: Double
    }

    private struct Stats {
        var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0, count = 0.0
        mutating func add(_ a: Double, _ b: Double) {
            x += a; y += b; xx += a * a; yy += b * b; xy += a * b; count += 1
        }
        var correlation: Double {
            let a = count * xx - x * x, b = count * yy - y * y
            return a > 1e-8 && b > 1e-8 ? (count * xy - x * y) / sqrt(a * b) : 0
        }
    }

    private struct Offset {
        var dx: Int, dy: Int
        let flipX: Bool, flipY: Bool
        func index(_ x: Int, _ y: Int, _ n: Int) -> Int {
            let u = x + dx, v = y + dy
            return (flipY ? n - 1 - v : v) * n + (flipX ? n - 1 - u : u)
        }

        func correlation(_ a: [Double], _ b: [Double], side n: Int, inset: Int, step: Int) -> Double {
            var stats = Stats()
            for y in stride(from: inset, to: n - inset, by: step) {
                for x in stride(from: inset, to: n - inset, by: step) {
                    stats.add(a[y*n+x], b[index(x, y, n)])
                }
            }
            return stats.correlation
        }
    }

    public static func match(_ a: Sample, _ b: Sample) -> Match? {
        var peak = 0.0, best = Offset(dx: 0, dy: 0, flipX: false, flipY: false)
        for fx in [false, true] {
            for fy in [false, true] {
                for dx in -1...1 {
                    for dy in -1...1 {
                        let pose = Offset(dx: dx, dy: dy, flipX: fx, flipY: fy)
                        let score = pose.correlation(a.coarse, b.coarse, side: 16, inset: 1, step: 1)
                        if score > peak { peak = score; best = pose }
                    }
                }
            }
        }
        guard peak > 0.78 else { return nil }
        let n = side, cx = best.dx * 6, cy = best.dy * 6
        peak = 0
        for dx in max(-6, cx-4)...min(6, cx+4) {
            for dy in max(-6, cy-4)...min(6, cy+4) {
                let pose = Offset(dx: dx, dy: dy, flipX: best.flipX, flipY: best.flipY)
                let score = pose.correlation(a.density, b.density, side: n, inset: 10, step: 3)
                if score > peak { peak = score; best = pose }
            }
        }
        guard peak > 0.958 else { return nil }

        // Similar compositions often agree at low frequency. Require fine
        // structure in several places and reject a changed area even when
        // the rest is still (for example one moving subject in a burst).
        var levels = Stats(), edges = Stats(), textured = 0
        var first = 0.0, second = 0.0
        for row in 0..<4 {
            for col in 0..<4 {
                var tile = Stats()
                for y in (10 + row*19)..<(29 + row*19) {
                    for x in (10 + col*19)..<(29 + col*19) {
                        let i = y*n+x, j = best.index(x, y, n)
                        guard a.inside[i], b.inside[j] else { continue }
                        levels.add(a.density[i], b.density[j])
                        edges.add(a.detail[i], b.detail[j])
                        tile.add(a.detail[i], b.detail[j])
                        first += a.energy[i]
                        second += b.energy[j]
                    }
                }
                if tile.count >= 120, max(tile.xx, tile.yy) > tile.count * 0.0001 {
                    guard tile.correlation > 0.64 else { return nil }
                    textured += 1
                }
            }
        }
        guard levels.count >= 3000, textured >= 5, levels.correlation > 0.990, edges.correlation > 0.92 else { return nil }
        return Match(first: 1000 * sqrt(first / levels.count), second: 1000 * sqrt(second / levels.count))
    }
}
