import Foundation
import JNLWindowsImage
import Testing

@Suite(.serialized)
struct ClippingMaskTests {
    private func writeBayerDNG(in folder: URL, clipping: UInt8) throws -> URL {
        let url = folder.appendingPathComponent("mask-\(clipping).dng")
        let width = 64, height = 64
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var entries = [(tag: Int, type: Int, count: Int, data: Data)]()
        func short(_ tag: Int, _ value: Int) { entries.append((tag, 3, 1, bytes(UInt16(value)))) }
        func long(_ tag: Int, _ value: Int) { entries.append((tag, 4, 1, bytes(UInt32(value)))) }
        long(254, 0); long(256, width); long(257, height); short(258, 16)
        short(259, 1); short(262, 32803); long(273, 0); short(274, 1); short(277, 1)
        long(278, height); long(279, width * height * 2); short(284, 1)
        entries.append((33421, 3, 2, Data([2, 0, 2, 0])))
        entries.append((33422, 1, 4, Data([0, 1, 1, 2])))
        entries.append((50706, 1, 4, Data([1, 4, 0, 0])))
        entries.append((50707, 1, 4, Data([1, 1, 0, 0])))
        entries.append((50708, 2, 8, Data("JNL RAW\0".utf8)))
        long(50717, 65_535)
        var matrix = Data()
        for index in 0..<9 {
            matrix += bytes(Int32(index % 4 == 0 ? 1 : 0)) + bytes(Int32(1))
        }
        entries.append((50721, 10, 9, matrix))
        entries.append((50728, 5, 3, (0..<6).reduce(into: Data()) { data, _ in data += bytes(UInt32(1)) }))
        short(50778, 21)

        var data = Data([73, 73, 42, 0, 8, 0, 0, 0]) + bytes(UInt16(entries.count))
        let start = data.count + entries.count * 12 + 4
        let offset = start + entries.filter { $0.data.count > 4 }.reduce(0) { $0 + $1.data.count }
        var extra = Data()
        for (tag, type, count, value) in entries {
            data += bytes(UInt16(tag)) + bytes(UInt16(type)) + bytes(UInt32(count))
            if tag == 273 {
                data += bytes(UInt32(offset))
            } else if value.count > 4 {
                data += bytes(UInt32(start + extra.count))
                extra += value
            } else {
                data += value + Data(repeating: 0, count: 4 - value.count)
            }
        }
        data += bytes(UInt32(0)) + extra
        let pattern: [UInt8] = [0, 1, 1, 2]
        for y in 0..<height {
            for x in 0..<width {
                let channel = pattern[(y & 1) * 2 + (x & 1)]
                let value = clipping & (1 << channel) != 0 ? UInt16.max : 10_000
                data += bytes(value)
            }
        }
        try data.write(to: url)
        return url
    }

    @Test("Bayer RAW clipping is channel-specific at full and half size")
    func channelMasksSurviveResizing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-mask-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, clipping) in [("unclipped", UInt8(0)), ("red", UInt8(1)), ("green", UInt8(2)), ("all", UInt8(7))] {
            let url = try writeBayerDNG(in: folder, clipping: clipping)
            for limit in [Int?](arrayLiteral: nil, 16) {
                let image = try WindowsImageDecoder.decode(url: url, maxDimension: limit).0
                let mask = try #require(image.clippingMask)
                let size = limit.map(String.init) ?? "full"
                if clipping == 0 {
                    #expect(mask.allSatisfy { $0 == 0 }, "\(name) \(size) mask values \(Set(mask))")
                } else {
                    // LibRaw may leave edge samples at a lower-resolution Bayer
                    // neighbourhood. Every reported bit must still belong to the
                    // saturated input channel set, with at least one hit.
                    #expect(mask.allSatisfy { ($0 | clipping) == clipping }, "\(name) \(size) mask values \(Set(mask))")
                    #expect(mask.contains { ($0 & clipping) != 0 }, "\(name) \(size) has no clipped channel")
                }
            }
        }
    }
    private struct RawDigest: Equatable, Sendable {
        let width: Int
        let height: Int
        let pixels: [SIMD4<Float>]
        let mask: [UInt8]
    }

    private func digest(_ url: URL) throws -> RawDigest {
        let image = try WindowsImageDecoder.decode(url: url, maxDimension: nil).0
        return RawDigest(width: image.width, height: image.height, pixels: image.pixels,
                         mask: try #require(image.clippingMask))
    }

    @Test("Eight DNGs decode concurrently without cross-talk", .timeLimit(.minutes(5)))
    func concurrentDNGsMatchSerialDecodes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-mask-stress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try (0..<8).map { index in
            let subfolder = folder.appendingPathComponent("dng-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
            return try writeBayerDNG(in: subfolder, clipping: UInt8(index % 4 == 0 ? 0 : index % 4))
        }
        let expected = try urls.map(digest)
        for _ in 0..<20 {
            let concurrent = try await withThrowingTaskGroup(of: (Int, RawDigest).self) { group in
                for (index, url) in urls.enumerated() {
                    group.addTask { (index, try digest(url)) }
                }
                var results = [(Int, RawDigest)]()
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }.map(\.1)
            }
            #expect(concurrent == expected)
        }
    }

}
