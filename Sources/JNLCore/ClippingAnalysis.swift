import Foundation

/// Which end of the encoded range a displayed pixel has run out of.
public enum ClippingZone: UInt8, Sendable {
    case none
    /// At least one channel is at white; the others still hold detail.
    case highlightChannel
    /// Every channel is at white: the picture prints as bare paper.
    case highlight
    case shadowChannel
    /// Every channel is at black.
    case shadow
}

/// The share of the visible picture that has clipped, 0...1. Transparent
/// pixels (a crop surround, an empty film edge) do not count.
public struct ClippingSummary: Codable, Hashable, Sendable {
    /// Pixels with any channel at white, including the fully white ones.
    public var highlights: Double
    public var blownHighlights: Double
    public var shadows: Double
    public var blockedShadows: Double

    public static let none = Self(highlights: 0, blownHighlights: 0, shadows: 0, blockedShadows: 0)

    public init(highlights: Double, blownHighlights: Double, shadows: Double, blockedShadows: Double) {
        self.highlights = highlights
        self.blownHighlights = blownHighlights
        self.shadows = shadows
        self.blockedShadows = blockedShadows
    }
}

/// Reads the encoded bytes the preview shows, the same domain the histogram
/// counts, so a warning always sits over the last bins of the histogram.
public enum ClippingAnalysis {
    public static let highlightThreshold: UInt8 = 254
    public static let shadowThreshold: UInt8 = 1
    /// Straight RGB of the two warnings, and the strength of a single clipped
    /// channel compared with a pixel that lost all three.
    public static let highlightColor: [UInt8] = [255, 45, 60]
    public static let shadowColor: [UInt8] = [45, 110, 255]
    public static let channelOpacity: UInt8 = 118
    public static let fullOpacity: UInt8 = 230

    /// A pixel that has a white and a black channel is a saturated colour at
    /// the gamut edge; it is reported as a highlight.
    @inline(__always)
    public static func zone(red: UInt8, green: UInt8, blue: UInt8) -> ClippingZone {
        let high = max(red, green, blue), low = min(red, green, blue)
        if high >= highlightThreshold { return low >= highlightThreshold ? .highlight : .highlightChannel }
        if low <= shadowThreshold { return high <= shadowThreshold ? .shadow : .shadowChannel }
        return .none
    }

    public static func summary(rgba: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int) -> ClippingSummary {
        var counts = Counts()
        visit(rgba, width: width, height: height, rowBytes: rowBytes) { _, zone in counts.add(zone) }
        return counts.summary
    }

    /// An associated-alpha RGBA8 image to composite over the picture.
    public static func overlay(
        rgba: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int
    ) -> (pixels: [UInt8], summary: ClippingSummary) {
        guard width > 0, height > 0, width <= Int.max / 4 else { return ([], .none) }
        let minimumRowBytes = width * 4
        guard height <= Int.max / minimumRowBytes, rowBytes >= minimumRowBytes,
              height == 1 || rowBytes <= (Int.max - minimumRowBytes) / (height - 1) else { return ([], .none) }
        let required = rowBytes * (height - 1) + minimumRowBytes
        guard rgba.count >= required else { return ([], .none) }
        var counts = Counts()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colors = [ClippingZone.highlightChannel, .highlight, .shadowChannel, .shadow].map(associated)
        pixels.withUnsafeMutableBufferPointer { output in
            visit(rgba, width: width, height: height, rowBytes: rowBytes) { index, zone in
                counts.add(zone)
                guard zone != .none else { return }
                let color = colors[Int(zone.rawValue) - 1]
                for channel in 0..<4 { output[index * 4 + channel] = color[channel] }
            }
        }
        return (pixels, counts.summary)
    }

    private static func associated(_ zone: ClippingZone) -> [UInt8] {
        let full = zone == .highlight || zone == .shadow
        let alpha = Int(full ? fullOpacity : channelOpacity)
        let color = zone == .highlight || zone == .highlightChannel ? highlightColor : shadowColor
        return color.map { UInt8((Int($0) * alpha + 127) / 255) } + [UInt8(alpha)]
    }

    private struct Counts {
        var pixels = 0
        var zones = [Int](repeating: 0, count: 5)
        mutating func add(_ zone: ClippingZone) {
            pixels += 1
            zones[Int(zone.rawValue)] += 1
        }
        var summary: ClippingSummary {
            guard pixels > 0 else { return .none }
            let total = Double(pixels)
            return ClippingSummary(
                highlights: Double(zones[1] + zones[2]) / total, blownHighlights: Double(zones[2]) / total,
                shadows: Double(zones[3] + zones[4]) / total, blockedShadows: Double(zones[4]) / total
            )
        }
    }

    @inline(__always)
    private static func visit(
        _ rgba: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int, _ body: (Int, ClippingZone) -> Void
    ) {
        guard width > 0, height > 0, width <= Int.max / 4 else { return }
        let minimumRowBytes = width * 4
        guard height <= Int.max / minimumRowBytes, rowBytes >= minimumRowBytes,
              height == 1 || rowBytes <= (Int.max - minimumRowBytes) / (height - 1) else { return }
        let required = rowBytes * (height - 1) + minimumRowBytes
        guard rgba.count >= required else { return }
        for y in 0..<height {
            var offset = y * rowBytes
            for x in 0..<width {
                // Partly transparent pixels carry associated colour, which
                // says nothing about the picture's own range.
                if rgba[offset + 3] == 255 {
                    body(y * width + x, zone(red: rgba[offset], green: rgba[offset + 1], blue: rgba[offset + 2]))
                }
                offset += 4
            }
        }
    }
}

public extension ClippingSummary {
    /// "0%" for nothing, "<0.1%" for a trace, otherwise at most one decimal.
    static func percentage(_ fraction: Double) -> String {
        guard fraction > 0 else { return "0%" }
        let percent = fraction * 100
        if percent < 0.1 { return "<0.1%" }
        return percent < 10 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent)
    }
}
