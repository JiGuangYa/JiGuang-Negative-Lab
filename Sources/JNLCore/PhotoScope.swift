import Foundation

public enum PhotoScope: String, Codable, CaseIterable, Sendable {
    case histogram, waveform, parade, vectorscope

    public static let width = 288
    public static let height = 96

    /// Encoded Rec. 709 luma versus horizontal position, the three channels
    /// side by side, or Cb versus Cr. Sample at most 384 × 256 points.
    public func plot(rgba: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int) -> [UInt8] {
        guard self != .histogram, width > 0, height > 0, rowBytes > 0,
              width <= rowBytes / 4, height <= rgba.count / rowBytes else { return [] }
        let w = Self.width, h = Self.height
        var hits = [Int](repeating: 0, count: w * h)
        func row(_ level: Double) -> Int { h - 1 - Int((level * Double(h - 1) / 255).rounded()) }
        for y in stride(from: 0, to: height, by: (height + 255) / 256) {
            for x in stride(from: 0, to: width, by: (width + 383) / 384) {
                let i = y * rowBytes + x * 4
                guard rgba[i + 3] == 255 else { continue }
                if self == .parade {
                    for c in 0..<3 {
                        hits[row(Double(rgba[i + c])) * w + c * h + x * h / width] += 1
                    }
                } else {
                    let r = Double(rgba[i]), g = Double(rgba[i + 1]), b = Double(rgba[i + 2])
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if self == .waveform {
                        hits[row(luma) * w + x * w / width] += 1
                    } else {
                        let cb = (b - luma) / (255 * 1.8556)
                        let cr = (r - luma) / (255 * 1.5748)
                        hits[(h / 2 - Int((cr * 88).rounded())) * w + w / 2 + Int((cb * 88).rounded())] += 1
                    }
                }
            }
        }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in hits.indices {
            let x = i % w, y = i / w, dx = x - w / 2, dy = y - h / 2
            let guide = self == .vectorscope
                ? (abs(dx * dx + dy * dy - 44 * 44) < 44 || (dx == 0 && abs(dy) < 44) || (dy == 0 && abs(dx) < 44))
                : (y % 24 == 0 || y == h - 1 || (self == .parade && x % h == 0))
            let value = min(255, Int(76 * sqrt(Double(hits[i]))))
            for c in 0..<3 {
                let v = self == .parade && x / h != c ? value / 3 : value
                pixels[i * 4 + c] = UInt8(max(guide ? 52 : 16, v))
            }
            pixels[i * 4 + 3] = 255
        }
        return pixels
    }
}
