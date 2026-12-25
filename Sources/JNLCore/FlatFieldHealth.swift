import Foundation

/// Read-only measurements. A map is bottom-up in the library and the
/// small display raster below is top-down. Neither affects render gains.
public struct FlatFieldHealth: Codable, Sendable {
    public let cornersEV: Double
    public let edgesEV: Double
    public let redGreenPercent: Double
    public let blueGreenPercent: Double
    public let bandingPercent: Double?
    public let center: RGBValue
    public let clippedPercent: Double
    public let columns: Int
    public let pixels: [Int]

    public init?(_ profile: FlatFieldProfile) {
        guard let map = profile.decodedLog2Gains() else { return nil }
        let width = profile.gridWidth, height = profile.gridHeight
        let mid = map[(height / 2) * width + width / 2]
        func level(_ p: RGBValue) -> Double { (p.red + 2 * p.green + p.blue) / 4 }
        var corners = 0.0, edges = 0.0, rg = 0.0, bg = 0.0
        var raster = [Double]()
        for y in (0..<height).reversed() {
            for x in 0..<width {
                let cell = map[y * width + x]
                let ev = level(cell) - level(mid)
                raster.append(-ev)
                let u = abs((Double(x) + 0.5) / Double(width) - 0.5)
                let v = abs((Double(y) + 0.5) / Double(height) - 0.5)
                if u > 0.4 && v > 0.4 { corners = max(corners, abs(ev)) }
                if max(u, v) > 0.4 && min(u, v) < 0.1 { edges = max(edges, abs(ev)) }
                rg = max(rg, abs(exp2(cell.green - cell.red - (mid.green - mid.red)) - 1))
                bg = max(bg, abs(exp2(cell.green - cell.blue - (mid.green - mid.blue)) - 1))
            }
        }
        cornersEV = corners
        edgesEV = edges
        redGreenPercent = rg * 100
        blueGreenPercent = bg * 100
        center = profile.diagnostics.centerReference
        clippedPercent = profile.diagnostics.clippedPixelFraction * 100
        bandingPercent = profile.diagnostics.bandingPercent.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let low = raster.min() ?? 0, range = max(0.02, (raster.max() ?? 0) - low)
        columns = width
        pixels = raster.map { 28 + Int((($0 - low) / range * 205).rounded()) }
    }

    /// Compare like-for-like linear exposures. This includes shutter speed,
    /// ISO and aperture, so the UI asks the user to keep them fixed.
    public func changes(from old: FlatFieldHealth) -> [Double] {
        [log2(center.red / old.center.red), log2(center.green / old.center.green), log2(center.blue / old.center.blue)]
    }

    /// The largest sinusoidal amplitude in either set of line means,
    /// in percent of the local signal. Taking logs removes exposure. A
    /// Hann window suppresses leakage from smooth lens fall-off. Ignore
    /// fewer than five cycles across the image (indistinct from shading).
    static func bands(_ rgba: [Float], width: Int, height: Int) -> Double {
        var rows = [Double](repeating: 0, count: height)
        var cols = [Double](repeating: 0, count: width)
        var rowCounts = [Int](repeating: 0, count: height)
        var colCounts = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width {
                let i = 4 * (y * width + x)
                let value = Double(rgba[i]) + 2 * Double(rgba[i + 1]) + Double(rgba[i + 2])
                guard value.isFinite, value > 0 else { continue }
                rows[y] += value
                cols[x] += value
                rowCounts[y] += 1
                colCounts[x] += 1
            }
        }
        func amplitude(_ sums: [Double], _ counts: [Int]) -> Double {
            let n = sums.count
            guard n >= 16 else { return 0 }
            let logs = zip(sums, counts).map { log(max(1e-6, $0 / Double(max(1, $1)))) }
            let mean = logs.reduce(0, +) / Double(n)
            let step = 2 * Double.pi / Double(n)
            let samples = logs.enumerated().map { (i, value) in
                (value - mean) * (1 - cos(step * Double(i)))
            }
            var peak = 0.0
            for bin in 10...n {
                let omega = step * Double(bin) / 2
                let coefficient = 2 * cos(omega)
                var last = 0.0, previous = 0.0
                for sample in samples {
                    let next = sample + coefficient * last - previous
                    previous = last
                    last = next
                }
                let power = last * last + previous * previous - coefficient * last * previous
                peak = max(peak, sqrt(max(0, power)) * (bin == n ? 1 : 2))
            }
            return peak * 100 / Double(n)
        }
        return max(amplitude(rows, rowCounts), amplitude(cols, colCounts))
    }
}
