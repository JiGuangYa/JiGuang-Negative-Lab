import Foundation

/// An opaque sRGB picture, rows from the top, four bytes per pixel.
public struct PrintRaster: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public private(set) var rgba: [UInt8]

    public init?(width: Int, height: Int, rgba: [UInt8]) {
        guard width > 0, height > 0, width <= Int.max / height / 4 else { return nil }
        guard rgba.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.rgba = rgba
        for i in stride(from: 3, to: rgba.count, by: 4) where rgba[i] != 255 { self.rgba[i] = 255 }
    }

    public init(width: Int, height: Int, color: RGBValue) {
        self.width = max(1, width)
        self.height = max(1, height)
        let word = Self.word(color)
        let count = self.width * self.height
        rgba = [UInt8](unsafeUninitializedCapacity: count * 4) { buffer, length in
            UnsafeMutableRawPointer(buffer.baseAddress!).initializeMemory(as: UInt32.self, repeating: word, count: count)
            length = count * 4
        }
    }

    public func color(_ x: Int, _ y: Int) -> RGBValue {
        let i = (y * width + x) * 4
        return RGBValue(red: Double(rgba[i]) / 255, green: Double(rgba[i + 1]) / 255, blue: Double(rgba[i + 2]) / 255)
    }

    private static func bytes(_ color: RGBValue) -> (UInt8, UInt8, UInt8) {
        func byte(_ value: Double) -> UInt8 { UInt8((min(1, max(0, value)) * 255).rounded()) }
        return (byte(color.red), byte(color.green), byte(color.blue))
    }

    /// The four bytes of a pixel in memory order.
    private static func word(_ color: RGBValue) -> UInt32 {
        let pixel = bytes(color)
        return UInt32(littleEndian: UInt32(pixel.0) | UInt32(pixel.1) << 8 | UInt32(pixel.2) << 16 | 0xff00_0000)
    }

    // MARK: Drawing

    public mutating func fill(_ rect: PrintRect, _ color: RGBValue, radius: Double = 0, opacity: Double = 1) {
        let left = max(0, Int(rect.x.rounded(.down)))
        let right = min(width, Int((rect.x + rect.width).rounded(.up)))
        let top = max(0, Int(rect.y.rounded(.down)))
        let bottom = min(height, Int((rect.y + rect.height).rounded(.up)))
        guard left < right, top < bottom else { return }
        let pixel = Self.bytes(color)
        let ink = [Double(pixel.0), Double(pixel.1), Double(pixel.2)]
        let halfWidth = rect.width / 2, halfHeight = rect.height / 2
        let corner = min(radius, halfWidth, halfHeight)
        let columns = width
        // Whole pixels away from the outline need no blending.
        let margin = corner + 1
        let start = max(left, Int((rect.x + margin).rounded(.up)))
        let inner = start..<max(start, min(right, Int((rect.x + rect.width - margin).rounded(.down))))
        let word = Self.word(color)
        rgba.withUnsafeMutableBufferPointer { bytes in
            for y in top..<bottom {
                let dy = abs(Double(y) + 0.5 - rect.y - halfHeight) - (halfHeight - corner)
                let solid = opacity >= 1 && !inner.isEmpty && Double(y) >= rect.y && Double(y + 1) <= rect.y + rect.height
                if solid {
                    UnsafeMutableRawPointer(bytes.baseAddress! + (y * columns + inner.lowerBound) * 4)
                        .storeBytes(repeating: word, count: inner.count)
                }
                for x in left..<right where !solid || !inner.contains(x) {
                    let dx = abs(Double(x) + 0.5 - rect.x - halfWidth) - (halfWidth - corner)
                    // Distance to the rounded outline gives the coverage of a pixel.
                    let outside = dx > 0 && dy > 0 ? (dx * dx + dy * dy).squareRoot() : max(dx, dy)
                    let amount = min(1, max(0, corner - outside + 0.5)) * opacity
                    guard amount > 0 else { continue }
                    let i = (y * columns + x) * 4
                    for channel in 0..<3 {
                        let old = Double(bytes[i + channel])
                        bytes[i + channel] = UInt8((old + (ink[channel] - old) * amount).rounded())
                    }
                }
            }
        }
    }

    /// `x` and `y` name the top left corner. Whatever hangs over is cut off.
    public mutating func draw(_ picture: PrintRaster, x: Int, y: Int) {
        let left = max(0, x), right = min(width, x + picture.width)
        guard left < right else { return }
        let columns = width
        picture.rgba.withUnsafeBufferPointer { source in
            rgba.withUnsafeMutableBufferPointer { target in
                for row in max(0, y)..<max(max(0, y), min(height, y + picture.height)) {
                    let from = source.baseAddress! + ((row - y) * picture.width + left - x) * 4
                    (target.baseAddress! + (row * columns + left) * 4).update(from: from, count: (right - left) * 4)
                }
            }
        }
    }

    /// `x` is the left edge of the line and `baseline` its baseline.
    public mutating func draw(_ text: TextMask, x: Int, baseline: Int, ink: RGBValue) {
        let pixel = Self.bytes(ink)
        let tone = [Double(pixel.0), Double(pixel.1), Double(pixel.2)]
        let top = baseline - text.ascent
        for row in 0..<text.height where (0..<height).contains(top + row) {
            for column in 0..<text.width where (0..<width).contains(x + column) {
                let coverage = text.coverage[row * text.width + column]
                guard coverage > 0 else { continue }
                let i = ((top + row) * width + x + column) * 4
                for channel in 0..<3 {
                    let old = Double(rgba[i + channel])
                    rgba[i + channel] = UInt8((old + (tone[channel] - old) * Double(coverage) / 255).rounded())
                }
            }
        }
    }

    /// A straight line with round ends.
    mutating func stroke(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), width line: Double, _ color: RGBValue) {
        let reach = line / 2 + 1, dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
        let left = max(0, Int(min(a.x, b.x) - reach)), right = min(width - 1, Int(max(a.x, b.x) + reach))
        let top = max(0, Int(min(a.y, b.y) - reach)), bottom = min(height - 1, Int(max(a.y, b.y) + reach))
        guard left <= right, top <= bottom else { return }
        for y in top...bottom {
            for x in left...right {
                let px = Double(x) + 0.5 - a.x, py = Double(y) + 0.5 - a.y
                let t = square > 0 ? min(1, max(0, (px * dx + py * dy) / square)) : 0
                let ex = px - t * dx, ey = py - t * dy
                blend(x, y, color, line / 2 - (ex * ex + ey * ey).squareRoot() + 0.5)
            }
        }
    }

    mutating func blend(_ x: Int, _ y: Int, _ color: RGBValue, _ amount: Double) {
        guard amount > 0 else { return }
        let pixel = Self.bytes(color), share = min(1, amount), i = (y * width + x) * 4
        func mix(_ old: UInt8, _ new: UInt8) -> UInt8 { UInt8((Double(old) + (Double(new) - Double(old)) * share).rounded()) }
        rgba[i] = mix(rgba[i], pixel.0)
        rgba[i + 1] = mix(rgba[i + 1], pixel.1)
        rgba[i + 2] = mix(rgba[i + 2], pixel.2)
    }

    /// Only the outlines and light areas remain, so that notes stay readable.
    func paled() -> PrintRaster {
        var bytes = rgba
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let luma = 0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])
            let value = UInt8((148 + luma * 0.4).rounded())
            bytes[i] = value
            bytes[i + 1] = value
            bytes[i + 2] = value
        }
        return PrintRaster(width: width, height: height, rgba: bytes)!
    }

    // MARK: Scaling

    /// A smooth picture of exactly this size. Reduction averages every source
    /// pixel, so grain does not turn into noise.
    public func scaled(to newWidth: Int, _ newHeight: Int) -> PrintRaster {
        let columns = max(1, newWidth), rows = max(1, newHeight)
        if columns == width, rows == height { return self }
        let across = Self.weights(from: width, to: columns)
        let down = Self.weights(from: height, to: rows)
        var middle = [Float](repeating: 0, count: columns * height * 3)
        rgba.withUnsafeBufferPointer { source in
            middle.withUnsafeMutableBufferPointer { target in
                for y in 0..<height {
                    for x in 0..<columns {
                        var sum = SIMD3<Float>.zero
                        for (offset, weight) in across[x].weights.enumerated() {
                            let i = (y * width + across[x].first + offset) * 4
                            sum += SIMD3(Float(source[i]), Float(source[i + 1]), Float(source[i + 2])) * weight
                        }
                        let i = (y * columns + x) * 3
                        target[i] = sum.x
                        target[i + 1] = sum.y
                        target[i + 2] = sum.z
                    }
                }
            }
        }
        let bytes = [UInt8](unsafeUninitializedCapacity: columns * rows * 4) { target, count in
            middle.withUnsafeBufferPointer { source in
                for y in 0..<rows {
                    for x in 0..<columns {
                        var sum = SIMD3<Float>.zero
                        for (offset, weight) in down[y].weights.enumerated() {
                            let i = ((down[y].first + offset) * columns + x) * 3
                            sum += SIMD3(source[i], source[i + 1], source[i + 2]) * weight
                        }
                        let i = (y * columns + x) * 4
                        target[i] = UInt8(min(255, max(0, sum.x)).rounded())
                        target[i + 1] = UInt8(min(255, max(0, sum.y)).rounded())
                        target[i + 2] = UInt8(min(255, max(0, sum.z)).rounded())
                        target[i + 3] = 255
                    }
                }
            }
            count = columns * rows * 4
        }
        return PrintRaster(width: columns, height: rows, rgba: bytes)!
    }

    /// Triangle filter, widened while reducing.
    private static func weights(from input: Int, to output: Int) -> [(first: Int, weights: [Float])] {
        let ratio = Double(input) / Double(output)
        let reach = max(1, ratio)
        return (0..<output).map { index in
            let center = (Double(index) + 0.5) * ratio - 0.5
            let first = max(0, Int((center - reach).rounded(.up)))
            let last = min(input - 1, Int((center + reach).rounded(.down)))
            guard first <= last else { return (min(input - 1, max(0, Int(center.rounded()))), [1]) }
            let raw = (first...last).map { max(0, 1 - abs(Double($0) - center) / reach) }
            let total = raw.reduce(0, +)
            guard total > 0 else { return (min(input - 1, max(0, Int(center.rounded()))), [1]) }
            return (first, raw.map { Float($0 / total) })
        }
    }
}

public struct PrintRect: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The largest rectangle of this shape inside, centred.
    public func fitting(_ width: Double, _ height: Double) -> PrintRect {
        guard width > 0, height > 0 else { return self }
        let scale = min(self.width / width, self.height / height)
        let size = (width * scale, height * scale)
        return PrintRect(x: x + (self.width - size.0) / 2, y: y + (self.height - size.1) / 2,
                         width: size.0, height: size.1)
    }

    public func scaled(by factor: Double) -> PrintRect {
        PrintRect(x: x * factor, y: y * factor, width: width * factor, height: height * factor)
    }
}

private extension UnsafeMutableRawPointer {
    func storeBytes(repeating word: UInt32, count: Int) {
        withMemoryRebound(to: UInt32.self, capacity: count) { $0.update(repeating: word, count: count) }
    }
}
