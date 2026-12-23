import Foundation
import JNLCore

/// Core Image re-opens the P3 RGBA8 preview for the histogram and companion
/// thumbnail. Its first bilinear fetch interpolates the encoded, associated
/// bytes. Subsequent pyramid levels interpolate linear light. All rows here
/// run top to bottom, including the unused fraction of the first output row.
struct Display: Sendable {
    let width, height: Int
    let bytes: [UInt8]

    init(_ image: RenderedPixels) {
        width = image.width
        height = image.height
        bytes = Array(image.data)
    }

    func sample(_ x: Int, _ y: Int) -> Pixel {
        guard x >= 0, x < width, y >= 0, y < height else { return .zero }
        let i = (y * width + x) * 4
        return Pixel(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2]), Float(bytes[i + 3])) / 255
    }

    func resized(width w: Int, height h: Int, scale: Double? = nil) throws -> RenderedPixels {
        let sx = scale.map { 1 / $0 } ?? Double(width) / Double(w)
        let sy = scale.map { 1 / $0 } ?? Double(height) / Double(h)
        let origin = Double(height) - Double(h) * sy
        let dx = samplingFactor(sx)
        let dy = samplingFactor(sy)
        @Sendable func fetch(_ x: Int, _ y: Int) -> Pixel {
            if dx == 1 && dy == 1 { return sample(x, y) }
            let u = x * dx
            let v = y * dy
            let a = min(dx, 2)
            let b = min(dy, 2)
            var sum = Pixel.zero
            for j in stride(from: v, to: v + dy, by: b) {
                for i in stride(from: u, to: u + dx, by: a) {
                    var p = sample(i, j)
                    if a == 2 { p += sample(i + 1, j) }
                    if b == 2 { p += sample(i, j + 1) }
                    if a == 2 && b == 2 { p += sample(i + 1, j + 1) }
                    if p.w > 0 {
                        let linear = Curve.decode(RGB(p.x, p.y, p.z) / p.w)
                        sum += Pixel(linear, 1) * p.w
                    }
                }
            }
            return sum / Float(dx * dy)
        }
        let pixels = try parallelRows(w, h) { x, y -> SIMD4<UInt8> in
            let u = (Double(x) + 0.5) * sx / Double(dx) - 0.5
            let v = ((Double(y) + 0.5) * sy + origin) / Double(dy) - 0.5
            var p = bilinear(u, v, fetch)
            if (dx > 1 || dy > 1) && p.w > 0 {
                p = Pixel(Curve.encode(RGB(p.x, p.y, p.z) / p.w), 1) * p.w
            }
            let v8 = (p.clamped(lowerBound: .zero, upperBound: .one) * 255).rounded(.toNearestOrEven)
            return SIMD4(UInt8(v8.x), UInt8(v8.y), UInt8(v8.z), UInt8(v8.w))
        }
        return RenderedPixels(
            width: w, height: h, colorSpace: .displayP3, bitDepth: .eight,
            data: pixels.withUnsafeBytes { Data($0) })
    }

    func histogram() throws -> RenderHistogram {
        let pixels = try resized(width: 256, height: 160)
        var counts = [Int](repeating: 0, count: 192)
        pixels.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in stride(from: 0, to: bytes.count, by: 4) {
                for j in 0..<3 { counts[j * 64 + Int(bytes[i + j]) / 4] += 1 }
            }
        }
        let maximum = Double(counts.max()!)
        func channel(_ start: Int) -> [Double] { counts[start..<start + 64].map { sqrt(Double($0) / maximum) } }
        let clipping = bytes.withUnsafeBytes {
            ClippingAnalysis.summary(rgba: $0, width: width, height: height, rowBytes: width * 4)
        }
        return RenderHistogram(red: channel(0), green: channel(64), blue: channel(128), clipping: clipping)
    }
}
