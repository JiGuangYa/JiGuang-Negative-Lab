import Foundation

/// Positions in the aperture, top row first. Collect evidence in scan space,
/// then name the places as seen on the reference photo, before the final crop.
public enum ScanLocation: String, CaseIterable, Sendable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight

    public func oriented(turns: Int, flipped: Bool) -> Self {
        let i = Self.allCases.firstIndex(of: self)!
        let cell = i < 4 ? i : i + 1
        let p = NormalizedPoint(x: Double(cell % 3) / 2, y: Double(cell / 3) / 2)
            .oriented(quarterTurns: turns, horizontallyFlipped: flipped)
        let index = Int(2 * p.y) * 3 + Int(2 * p.x)
        return Self.allCases[index < 4 ? index : index - 1]
    }
}

/// A small square on the original linear scan. A level or keystone correction
/// changes where to look, never resamples detail. Check all four corners of
/// the footprint, including the support of the difference filters.
private struct ScanPatches {
    let scan: ScanMap
    let framing: ScanFraming

    func point(_ u: Double, _ v: Double) -> NormalizedPoint {
        let a = framing.aperture
        let p = NormalizedPoint(x: a.x + u * a.width, y: a.maxY - v * a.height)
        return framing.canvas?.scanPoint(for: p) ?? p
    }

    func patch(_ u: Double, _ v: Double, radius: Int) -> [Float]? {
        let p = point(u, v), width = scan.width, height = scan.height
        guard (0...1).contains(p.x), (0...1).contains(p.y), !Task.isCancelled else { return nil }
        let x = Int(p.x * Double(width)), y = Int((1 - p.y) * Double(height))
        guard x >= radius, x + radius <= width, y >= radius, y + radius <= height else { return nil }
        for col in [x - radius, x + radius] {
            for row in [y - radius, y + radius] {
                guard framing.showsPoint(.init(x: Double(col) / Double(width), y: 1 - Double(row) / Double(height))) else { return nil }
            }
        }
        var values = [Float]()
        values.reserveCapacity(4 * radius * radius)
        scan.withPixels { pixels in
            for row in (y - radius)..<(y + radius) {
                for col in (x - radius)..<(x + radius) {
                    let i = row * width + col, j = i * 4
                    let r = pixels[j], g = pixels[j + 1], b = pixels[j + 2]
                    let light = (r + 2 * g + b) * 0.25
                    // Be conservative even for RAWs with no sensor clip mask.
                    guard light.isFinite, light > 0.012, min(r, g, b) > 0,
                          max(r, g, b) < 0.98, scan.clippingMask?[i] ?? 0 == 0 else { return }
                    values.append(log2(light))
                }
            }
        }
        return values.count == 4 * radius * radius ? values : nil
    }
}

/// A relative detail measurement, never a verdict about an individual photo.
/// No pixels are retained. Only a sharp centre AND a sharp opposite corner
/// give a reference. All-round softness (e.g. a portrait) is ambiguous.
public struct CopyFocus: Sendable {
    private static let corners: [ScanLocation] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
    private let weak: [ScanLocation]
    private let width: Int
    private let height: Int
    private let positions: [NormalizedPoint]
    private let signature: [Float]

    public init?(_ scan: ScanMap, framing: ScanFraming) {
        let patches = ScanPatches(scan: scan, framing: framing)
        let area = framing.levelArea
        guard min(area.width * Double(scan.width), area.height * Double(scan.height)) >= 400 else { return nil }
        var fingerprint = [Float]()
        func detail(_ u: Double, _ v: Double) -> Float? {
            var scores = [Float]()
            for dy in -1...1 {
                for dx in -1...1 {
                    guard let tile = patches.patch(u + Double(dx) * 0.075, v + Double(dy) * 0.075, radius: 20) else {
                        fingerprint.append(0)
                        continue
                    }
                    fingerprint.append(tile.reduce(0, +) / Float(tile.count))
                    if let value = Self.detail(tile) { scores.append(value) }
                }
            }
            guard scores.count >= 6 else { return nil }
            return scores.sorted()[scores.count * 2 / 3]
        }
        guard let center = detail(0.5, 0.5), center > 0.22 else { return nil }
        let places = [(0.19, 0.19), (0.81, 0.19), (0.19, 0.81), (0.81, 0.81)]
        let ratios = places.compactMap { x, y in detail(x, y).map { $0 / center } }
        guard ratios.count == 4 else { return nil }
        let low = ratios.indices.filter { ratios[$0] < 0.58 }
        guard low.allSatisfy({ ratios[3 - $0] > 0.80 }) else { return nil }
        weak = low.map { Self.corners[$0] }
        width = scan.width
        height = scan.height
        positions = places.map { patches.point($0.0, $0.1) }
        let mean = fingerprint.reduce(0, +) / Float(fingerprint.count)
        signature = fingerprint.map { $0 - mean }
    }

    /// Fine versus coarse curvature in log light removes exposure and linear
    /// shading. Weak structure and near-white noise give no useful ratio.
    private static func detail(_ d: [Float]) -> Float? {
        var fine: Float = 0, coarse: Float = 0
        for y in 5..<35 {
            for x in 5..<35 {
                let i = y * 40 + x, twice = 2 * d[i]
                let a = d[i - 1] + d[i + 1] - twice, b = d[i - 40] + d[i + 40] - twice
                let c = d[i - 5] + d[i + 5] - twice, e = d[i - 200] + d[i + 200] - twice
                fine += a * a + b * b
                coarse += c * c + e * e
            }
        }
        guard coarse > 900 * 0.015, fine < 0.62 * coarse else { return nil }
        return sqrt(fine / coarse)
    }

    private func comparable(to reference: Self) -> Bool {
        width == reference.width && height == reference.height &&
            zip(positions, reference.positions).allSatisfy { abs($0.x - $1.x) < 0.04 && abs($0.y - $1.y) < 0.04 }
    }

    // Also catch repeated pixel content imported under a different filename.
    private func repeats(_ other: Self) -> Bool {
        var aa: Float = 0, bb: Float = 0, ab: Float = 0
        for (a, b) in zip(signature, other.signature) {
            aa += a * a
            bb += b * b
            ab += a * b
        }
        return signature == other.signature || ab > 0.985 * sqrt(aa * bb)
    }

    /// nil means insufficient evidence. Require the same pattern in at least
    /// three distinct frames and four fifths of all comparable measurements.
    public static func report(_ scans: [Self]) -> (count: Int, corners: [ScanLocation]?) {
        guard let first = scans.first else { return (0, nil) }
        var distinct = [Self]()
        for scan in scans where scan.comparable(to: first) {
            guard !Task.isCancelled else { return (0, nil) }
            if !distinct.contains(where: scan.repeats) { distinct.append(scan) }
        }
        let groups = Dictionary(grouping: distinct, by: \.weak)
        let winner = groups.first { $0.value.count >= 3 && $0.value.count * 5 >= distinct.count * 4 }
        return (distinct.count, winner?.key)
    }
}

/// Only for a user-identified empty gate. Opposite pairs at equal radii
/// cancel symmetric vignetting. The EV span covers 75% of the aperture.
public struct BlankLight: Sendable {
    public let darkSide: ScanLocation?
    public let differenceEV: Double

    public init?(_ scan: ScanMap, framing: ScanFraming) {
        let patches = ScanPatches(scan: scan, framing: framing)
        var levels = [Double]()
        for y in 1...7 {
            for x in 1...7 {
                guard let tile = patches.patch(Double(x) / 8, Double(y) / 8, radius: 6) else { return nil }
                let mean = tile.reduce(0, +) / Float(tile.count)
                let variance = tile.reduce(Float.zero) { $0 + ($1 - mean) * ($1 - mean) } / Float(tile.count)
                guard variance < 0.0036, mean > -4.3 else { return nil }
                levels.append(Double(mean))
            }
        }
        func at(_ x: Int, _ y: Int) -> Double { levels[y * 7 + x] }
        let dx = (0...6).map { at(6, $0) - at(0, $0) }.sorted()[3]
        let dy = (0...6).map { at($0, 6) - at($0, 0) }.sorted()[3]
        for y in 0...6 {
            for x in 0...6 {
                // Reject scene edges, shadows or inconsistent pairs. Smooth
                // lens falloff can coexist with a directional light gradient.
                let value = at(x, y)
                guard abs(at(6 - x, y) - value - dx * Double(3 - x) / 3) < 0.08,
                      abs(at(x, 6 - y) - value - dy * Double(3 - y) / 3) < 0.08 else { return nil }
                if x > 0, x < 6, abs(at(x - 1, y) + at(x + 1, y) - 2 * value) > 0.12 { return nil }
                if y > 0, y < 6, abs(at(x, y - 1) + at(x, y + 1) - 2 * value) > 0.12 { return nil }
            }
        }
        differenceEV = max(abs(dx), abs(dy))
        if differenceEV < 0.30 { darkSide = nil }
        else if abs(dx) >= abs(dy) { darkSide = dx > 0 ? .left : .right }
        else { darkSide = dy > 0 ? .top : .bottom }
    }
}
