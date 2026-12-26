import Foundation

extension DustDetector {
    /// A fibre blocks light, a scratch may let more through. Keep their
    /// polarities separate even where a bright line touches a dark one.
    static func visibleStrokes(_ plane: [Float], width: Int, bounds: PixelRect,
                               sensitivity: Double, noise: Double, rgb: HealRaster?,
                               polarity: DustDetectionPolarity = .dark) -> [DustDefect] {
        guard bounds.width >= 32, bounds.height >= 32 else { return [] }
        let strong = Float(max(0.12 - 0.08 * sensitivity, (8 - 3 * sensitivity) * noise))
        let weak = max(0.45 * strong, Float(2.5 * noise))
        var ridges = [Int8](repeating: 0, count: plane.count)

        // At two radii, the line must stand out on BOTH sides. A step
        // (e.g. a roof against sky) has almost no response on one side.
        @inline(__always) func response(_ i: Int, _ offset: Int) -> Float {
            let c = plane[i], a = plane[i - offset], b = plane[i + offset]
            let left = a - c, right = b - c
            guard left * right > 0 else { return 0 }
            let contrast = min(abs(left), abs(right))
            guard contrast > weak * max(0.01, (a + b) / 2), abs(a - b) < 0.8 * contrast else { return 0 }
            return (left > 0 ? contrast : -contrast) / max(0.01, (a + b) / 2)
        }
        for y in (bounds.minY + 5)..<(bounds.maxY - 5) {
            if Task.isCancelled { return [] }
            for x in (bounds.minX + 5)..<(bounds.maxX - 5) {
                let i = y * width + x
                var best = response(i, 2)
                let a = response(i, width * 2), b = response(i, 4), c = response(i, width * 4)
                if abs(a) > abs(best) { best = a }
                if abs(b) > abs(best) { best = b }
                if abs(c) > abs(best) { best = c }
                if best != 0 { ridges[i] = (best > 0 ? 1 : -1) * (abs(best) >= strong ? 2 : 1) }
            }
        }

        // Hysteresis: only a strong seed may claim a chain of weaker pixels.
        let minimum = max(24, min(52, min(bounds.width, bounds.height) / 32))
        var result: [DustDefect] = [], members: [Int] = []
        for y in (bounds.minY + 5)..<(bounds.maxY - 5) {
            if Task.isCancelled { return [] }
            for x in (bounds.minX + 5)..<(bounds.maxX - 5) {
                let seed = y * width + x
                let sign = ridges[seed]
                guard abs(sign) == 2 else { continue }
                members.removeAll(keepingCapacity: true)
                members.append(seed)
                var strongCount = 1, head = 0
                ridges[seed] = 0
                while head < members.count {
                    let i = members[head]
                    head += 1
                    for row in stride(from: i - width, through: i + width, by: width) {
                        for j in (row - 1)...(row + 1) where sign * ridges[j] > 0 {
                            if abs(ridges[j]) == 2 { strongCount += 1 }
                            ridges[j] = 0
                            members.append(j)
                        }
                    }
                }
                guard members.count >= minimum, strongCount * 4 >= members.count,
                      members.count <= 5 * max(bounds.width, bounds.height) else { continue }
                let dark = sign > 0
                guard (polarity == .dark) == dark else { continue }
                if let line = visibleStroke(members, plane: plane, width: width, bounds: bounds, minimum: minimum,
                                            dark: dark, noise: noise, rgb: rgb) {
                    result.append(line)
                }
            }
        }
        return result
    }

    private static func visibleStroke(_ members: [Int], plane: [Float], width: Int, bounds: PixelRect,
                                      minimum: Int, dark: Bool, noise: Double, rgb: HealRaster?) -> DustDefect? {
        var x0 = bounds.maxX, y0 = bounds.maxY, x1 = 0, y1 = 0
        for i in members {
            x0 = min(x0, i % width)
            x1 = max(x1, i % width)
            y0 = min(y0, i / width)
            y1 = max(y1, i / width)
        }
        let across = x1 - x0 >= y1 - y0
        let start = across ? x0 : y0, end = across ? x1 : y1
        let length = end - start + 1
        guard length >= minimum, members.count <= 4 * length else { return nil }
        // A single, narrow cross-section throughout. Forked branches,
        // joined lettering and sudden changes of thickness fail here.
        var low = [Int](repeating: Int.max, count: length), high = [Int](repeating: 0, count: length)
        for i in members {
            let k = (across ? i % width : i / width) - start, v = across ? i / width : i % width
            low[k] = min(low[k], v)
            high[k] = max(high[k], v)
            if high[k] - low[k] > 4 { return nil }
        }
        let centers = low.indices.map { Double(low[$0] + high[$0]) / 2 }
        let slope = (centers[length - 1] - centers[0]) / Double(length - 1)
        var bend = 0.0, depth = 0.0, supported = 0
        let normal = across ? width : 1
        for k in centers.indices {
            let v = centers[k]
            bend = max(bend, abs(v - (centers[0] + Double(k) * slope)))
            if k >= 5, k + 5 < length, abs(2 * v - centers[k - 5] - centers[k + 5]) > 3.5 { return nil }
            let mid = Int(v.rounded())
            let i = across ? mid * width + start + k : (start + k) * width + mid
            let a = i - 4 * normal, b = i + 4 * normal
            let flank = max(0.01, Double(plane[a] + plane[b]) / 2)
            let contrast = Double(dark ? min(plane[a], plane[b]) - plane[i] : plane[i] - max(plane[a], plane[b]))
            // Noise right beside the stroke matters more than the average
            // grain of the frame. Reject texture and one-colour detail.
            let grain = Double(abs(plane[a] - plane[a - normal]) + abs(plane[b] - plane[b + normal])) / 2
            guard contrast > max(2.5 * noise * flank, 2.5 * grain), Double(abs(plane[a] - plane[b])) < contrast else { continue }
            if let rgb {
                let center = rgb.pixel(x: i % width, y: i / width)
                let sides = (rgb.pixel(x: a % width, y: a / width) + rgb.pixel(x: b % width, y: b / width)) / 2
                let delta = (dark ? sides - center : center - sides) / (sides + 0.001)
                guard delta.min() >= 0.4 * delta.max(), delta.min() > 0 else { continue }
            }
            supported += 1
            depth += contrast / flank
        }
        guard supported * 4 >= length * 3 else { return nil }
        let span = across ? bounds.width : bounds.height
        // A film-transport scratch runs straight along a scan axis. For a
        // hair require a smooth bend and a free end, not a taut cable or
        // a sagging wire that crosses the whole photograph.
        let scratch = abs(slope) < 0.025 && bend <= 1.5 && length * 3 >= span
        let fibre = bend >= 1.6 && bend < Double(length) * 0.3 &&
            (start > (across ? bounds.minX : bounds.minY) + 9 || end < (across ? bounds.maxX : bounds.maxY) - 10)
        guard scratch || fibre else { return nil }
        let thickness = Double(members.count) / Double(length)
        let radius = 1.3 + thickness / 2
        // Leave the tone-matching ring enough room at the ends of the
        // search area, including on scratches that run off the film.
        let first = max(0, (across ? bounds.minX : bounds.minY) + 10 - start)
        let last = min(length - 1, (across ? bounds.maxX : bounds.maxY) - 11 - start)
        guard last > first else { return nil }
        let segments = min(HealSpot.maximumPathPoints - 1, max(1, (last - first) / 3))
        let path = (0...segments).map { j -> PixelPoint in
            let k = first + (last - first) * j / segments
            let u = Double(start + k) + 0.5, v = centers[k] + 0.5
            return across ? PixelPoint(x: u, y: v) : PixelPoint(x: v, y: u)
        }
        return DustDefect(path: path, radius: radius, depth: depth / Double(supported), area: members.count)
    }
}
