import Foundation
import JNLCore
import JNLRender
#if os(macOS)
import Darwin

func peakBytes() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return usage.ru_maxrss
}
#endif

func benchmark() throws {
    let width = 6000, height = 4000
    let pixels = [SIMD4<Float>](unsafeUninitializedCapacity: width * height) { buffer, count in
        for y in 0..<height {
            for x in 0..<width {
                let a = Float(x) / Float(width), b = Float(y) / Float(height)
                let noise = Float((x * 331 + y * 541) % 63) * 0.0002
                let signal = SIMD3<Float>(0.8, 0.55, 0.35) / (1 + 9 * SIMD3(a,b,a*b)) + noise
                buffer[y * width + x] = SIMD4(signal, 1)
            }
        }
        count = buffer.count
    }
    let source = try LinearImage(width: width, height: height, pixels: pixels)
    var request = RenderRequest(source: source)
    request.analysis = try Renderer.analyze(request)
    print("6000×4000 linear sRGB, stored analysis, default JNL edits, \(ProcessInfo.processInfo.activeProcessorCount) CPUs")
    #if os(macOS)
    let baseline = peakBytes()
    #endif
    let cases: [(String, RenderTarget)] = [
        ("Preview 1600", .preview(longEdge: 1600)),
        ("Detail 2560×1440", .detail(longEdge: 6000, rect: RenderRect(x: 0.25, y: 0.25, width: 2560.0/6000, height: 0.36))),
        ("Thumbnail 240", .thumbnail()),
        ("TIFF 16 P3", .export(.archivalTIFF))
    ]
    for (name,target) in cases {
        request.target = target
        var results = [Double]()
        var bytes = 0
        for _ in 0..<5 {
            let start = DispatchTime.now()
            bytes = 0
            if case .export = target {
                _ = try Renderer.streamExport(request) { _, tile in bytes += tile.data.count }
            } else {
                let result = try Renderer.render(request)
                bytes = result.image.data.count
            }
            results.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
        }
        print(name, bytes, "bytes, median", String(format: "%.2f ms", results.sorted()[2]),
              "samples", results.map { Int($0.rounded()) })
    }
    #if os(macOS)
    print("Peak RSS growth above resident source", peakBytes() - baseline, "bytes")
    #endif
}

try benchmark()
