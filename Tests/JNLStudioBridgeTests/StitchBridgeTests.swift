import Foundation
import JNLCore
@testable import JNLStudio
import JNLRender
import Testing
@testable import JNLStudioBridge

@MainActor
struct StitchBridgeTests {
    /// `part-<n>.png` is the same film, seen `n` pixels further to the right.
    nonisolated static func part(_ url: URL) throws -> DecodedScan {
        let name = url.deletingPathExtension().lastPathComponent
        let shift = Int(name.dropFirst(5).prefix { $0.isNumber }) ?? 0
        if name.contains("拼接") || name.contains("stitched") {
            let grey = [SIMD4<Float>](repeating: SIMD4(0.3, 0.2, 0.1, 1), count: 390 * 160)
            return DecodedScan(try LinearImage(width: 390, height: 160, pixels: grey),
                               metadata: .init(pixelWidth: 390, pixelHeight: 160))
        }
        func hash(_ i: Int, _ j: Int) -> Float {
            var h = UInt64(bitPattern: Int64(i &* 73_856_093 ^ j &* 19_349_663)) &* 0x9E37_79B9_7F4A_7C15
            h ^= h >> 29
            return Float(h & 0xffff) / 65535
        }
        func relief(_ px: Int, _ y: Int, _ size: Int) -> Float {
            let i = px / size, j = y / size
            let a = Float(px % size) / Float(size), b = Float(y % size) / Float(size)
            let top = hash(i, j) * (1 - a) + hash(i + 1, j) * a
            let bottom = hash(i, j + 1) * (1 - a) + hash(i + 1, j + 1) * a
            return top * (1 - b) + bottom * b
        }
        var pixels = [SIMD4<Float>]()
        for y in 0..<160 {
            for x in 0..<240 {
                let light = 0.1 + 0.4 * relief(x + shift, y, 9) + 0.3 * relief(x + shift, y, 31)
                pixels.append(SIMD4(light, light * 0.6, light * 0.35, 1))
            }
        }
        return DecodedScan(try LinearImage(width: 240, height: 160, pixels: pixels),
                           metadata: .init(pixelWidth: 240, pixelHeight: 160))
    }

    /// The whole way through the portable engine: command, progress, file, roll.
    @Test func theHostJoinsTheSelectedShots() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let files = ["part-0.png", "part-150.png"].map { session.root.appendingPathComponent($0) }
        for file in files { try Data([1]).write(to: file) }
        try await session.send("command", ["type": "import", "paths": files.map(\.path)])
        let store = session.bridge.store
        let parts = try #require(store.rolls.first).assets.map(\.id)
        #expect(parts.count == 2)
        store.selectedAssetID = parts[0]
        store.selectedAssetIDs = Set(parts)

        try await session.send("command", ["type": "stitch"])
        #expect(session.bridge.snapshot().sharing?.stitching == 2)
        for _ in 0..<6000 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.shareTask == nil && session.bridge.snapshot().sharing == nil)
        #expect(store.alert == nil, "\(store.alert?.text ?? "")")
        let picture = try #require(store.rolls.first?.assets.first(where: { $0.isStitched }))
        #expect(picture.stitchedFrom == parts && FileManager.default.fileExists(atPath: picture.url.path))

        // The second shot adds the 150 pixels it moved, six bytes each.
        let data = try Data(contentsOf: picture.url)
        #expect(data.prefix(4) == Data([73, 73, 42, 0]))
        #expect(data.count > 380 * 154 * 6 && data.count < 392 * 161 * 6 + 4096, "\(data.count)")
    }
}
