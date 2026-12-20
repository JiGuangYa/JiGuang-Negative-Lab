import JNLCore
import JNLRender

/// Identical decoder input and edit snapshot for the timing and parity runs.
func benchmarkFixture() throws -> RenderRequest {
    let width = 6000
    let height = 4000
    let pixels = [SIMD4<Float>](unsafeUninitializedCapacity: width * height) { buffer, count in
        for y in 0..<height {
            for x in 0..<width {
                let a = Float(x) / Float(width)
                let b = Float(y) / Float(height)
                let noise = Float((x * 331 + y * 541) % 63) * 0.0002
                let signal = SIMD3<Float>(0.8, 0.55, 0.35) / (1 + 9 * SIMD3(a, b, a * b)) + noise
                buffer[y * width + x] = SIMD4(signal, 1)
            }
        }
        count = buffer.count
    }
    let source = try LinearImage(width: width, height: height, pixels: pixels)
    var request = RenderRequest(source: source)
    request.analysis = try Renderer.analyze(request)
    return request
}
