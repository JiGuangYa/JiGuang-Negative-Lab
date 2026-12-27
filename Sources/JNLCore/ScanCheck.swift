import Foundation

/// What went wrong while a negative was photographed, as far as the file can
/// tell. Hints only: nothing is changed or held back because of them.
public enum ScanWarning: String, CaseIterable, Codable, Hashable, Sendable {
    /// Part of the film is as bright as the sensor can hold.
    case clipped
    /// Even clear film left the sensor nearly dark.
    case underexposed
    /// Fine detail is much weaker than in the rest of the roll.
    case soft
    /// The newest tethered frame was exposed differently from earlier frames.
    case exposureChanged
}

/// One scan, measured before any correction.
///
/// Clear film is the brightest film there is, so it clips first. Holes, gaps
/// and bare light are brighter still and may clip as much as they like: they
/// are white in all three colours, while the mask of a colour negative clips
/// in red alone. Where all three clip, only a film base that was measured
/// beside the frame proves that it is film.
public struct ScanCheck: Hashable, Sendable {
    /// Share of the film inside the frame that clips.
    public let clipped: Double
    public let isUnderexposed: Bool
    /// How much of the detail at about a five hundredth of the picture is
    /// still there at the smallest scale. nil if the picture is too smooth or
    /// too small to tell.
    public let sharpness: Double?

    /// The scan is measured this large, and not at all if it is much smaller.
    public static let longEdge = 1_600
    private static let smallestEdge = 1_100
    /// Display-referred clipping is measured just below the nominal 1.0 ceiling.
    private static let displayFull: Float = 0.985

    /// - Parameters:
    ///   - frame: the picture on the film, its origin at the bottom left.
    ///   - base: clear film measured beside the frame, nil if there is none.
    ///   - isPositive: on a slide the light itself may be white.
    public init(_ scan: ScanMap, frame: NormalizedRect, base: RGBValue?, isPositive: Bool = false) {
        let area = frame.clamped()
        // The edge of the gate is no part of the picture.
        let inset = 0.04 * min(area.width, area.height)
        let left = Int(((area.x + inset) * Double(scan.width)).rounded(.up))
        let right = Int((area.maxX - inset) * Double(scan.width))
        let top = Int(((1 - area.maxY + inset) * Double(scan.height)).rounded(.up))
        let bottom = Int((1 - area.y - inset) * Double(scan.height))
        guard right - left > 16, bottom - top > 16 else {
            clipped = 0
            isUnderexposed = false
            sharpness = nil
            return
        }
        clipped = isPositive ? 0 : Self.clipping(scan, left..<right, top..<bottom, base: base)
        // More than three and a half stops below what the sensor can hold.
        isUnderexposed = !isPositive && base.map { max($0.red, $0.green, $0.blue) < 0.08 } == true
        sharpness = max(scan.width, scan.height) >= Self.smallestEdge ? Self.sharpness(scan, left..<right, top..<bottom) : nil
    }

    private static func clipping(_ scan: ScanMap, _ columns: Range<Int>, _ rows: Range<Int>, base: RGBValue?) -> Double {
        let limits: RGBValue
        switch scan.clippingMode {
        case .display:
            limits = RGBValue(red: Double(displayFull), green: Double(displayFull), blue: Double(displayFull))
        case .sensor:
            if let supplied = scan.clippingLimits, supplied.red.isFinite, supplied.green.isFinite, supplied.blue.isFinite,
               supplied.red > 0, supplied.green > 0, supplied.blue > 0 {
                limits = supplied
            } else if scan.clippingMask != nil {
                limits = RGBValue(red: 1, green: 1, blue: 1)
            } else {
                return 0
            }
        case .unavailable:
            return 0
        }
        var some = 0, all = 0
        scan.withPixels { pixels in
            for y in rows {
                for x in columns {
                    let pixelIndex = y * scan.width + x
                    let i = pixelIndex * 4
                    let count: Int
                    if let mask = scan.clippingMask {
                        let bits = mask[pixelIndex]
                        let usable = bits & 0b110
                        count = bits == 0b111 ? 3 : (usable == 0 ? 0 : (usable & 2 == 0 ? 1 : (usable & 4 == 0 ? 1 : 2)))
                    } else {
                        count = (Double(pixels[i]) >= limits.red ? 1 : 0)
                            + (Double(pixels[i + 1]) >= limits.green ? 1 : 0)
                            + (Double(pixels[i + 2]) >= limits.blue ? 1 : 0)
                    }
                    if count == 3 { all += 1 } else if count > 0 { some += 1 }
                }
            }
        }
        let total = rows.count * columns.count
        if let base, min(base.red, base.green, base.blue) >= 0.97 { return Double(some + all) / Double(total) }
        // A frame that is mostly bare light shows no film to judge.
        return all * 2 > total ? 0 : Double(some) / Double(total - all)
    }

    /// Blur takes the finest detail first: compares second differences between
    /// neighbours with those four pixels apart, tile by tile. The sharpest tiles count, since a photo may well
    /// have a soft background.
    private static func sharpness(_ scan: ScanMap, _ columns: Range<Int>, _ rows: Range<Int>) -> Double? {
        let density = scan.density, width = scan.width, side = 48
        var ratios: [Double] = []
        for top in stride(from: rows.lowerBound + 4, to: rows.upperBound - side - 4, by: side) {
            for left in stride(from: columns.lowerBound + 4, to: columns.upperBound - side - 4, by: side) {
                var fine: Float = 0, coarse: Float = 0
                density.withUnsafeBufferPointer { d in
                    for y in top..<(top + side) {
                        for x in left..<(left + side) {
                            let i = y * width + x
                            // Second differences leave gradients out.
                            let h = d[i - 1] - 2 * d[i] + d[i + 1], v = d[i - width] - 2 * d[i] + d[i + width]
                            let far = d[i - 4] - 2 * d[i] + d[i + 4], down = d[i - 4 * width] - 2 * d[i] + d[i + 4 * width]
                            fine += h * h + v * v
                            coarse += far * far + down * down
                        }
                    }
                }
                // Grain and noise alone say nothing about the lens.
                guard coarse > 0.0016 * Float(side * side) else { continue }
                ratios.append(Double((fine / coarse).squareRoot()))
            }
        }
        guard ratios.count >= 8 else { return nil }
        ratios.sort()
        return ratios[ratios.count * 3 / 4]
    }
}

public extension ScanCheck {
    /// Fewer photos do not show how sharp this film can be.
    static let leastPhotos = 6

    /// The warnings of the photos of one roll.
    static func warnings<ID: Hashable>(_ checks: [ID: ScanCheck]) -> [ID: [ScanWarning]] {
        let known = checks.values.compactMap(\.sharpness).sorted()
        let usual = known.count >= leastPhotos ? known[known.count / 2] : nil
        return checks.compactMapValues { check in
            var found: [ScanWarning] = []
            if check.clipped > 0.01 { found.append(.clipped) }
            if check.isUnderexposed { found.append(.underexposed) }
            if let usual, let sharpness = check.sharpness, sharpness < 0.6 * usual { found.append(.soft) }
            return found.isEmpty ? nil : found
        }
    }
}
