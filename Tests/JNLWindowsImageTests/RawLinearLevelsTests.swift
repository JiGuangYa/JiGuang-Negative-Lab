import Foundation
import JNLWindowsImage
import Testing

struct RawLinearLevelsTests {
    enum Sensor: CaseIterable, Sendable { case bayer, weighted, mixedRed, monochrome, linearRGB }

    // Keep the existing test camera, active crop, orientation and strip layout.
    // Give it four constant patches so a wrong black subtraction, WB normalization
    // or display clamp is visible independently of interpolation and film analysis.
    private func chart(_ sensor: Sensor, ev: Int?) throws -> Data {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/turned.dng")
        var data = try Data(contentsOf: source)
        func read(_ offset: Int, _ size: Int = 4) -> Int {
            (0..<size).reduce(0) { $0 | (Int(data[offset + $1]) << (8 * $1)) }
        }
        func set(_ offset: Int, _ value: Int, _ size: Int = 4) {
            for i in 0..<size { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        let directory = read(4)
        let entries = (0..<read(directory, 2)).map { directory + 2 + 12 * $0 }
        func field(_ tag: Int) throws -> Int { try #require(entries.first { read($0, 2) == tag }) + 8 }
        var strip = read(try field(273))
        let width = read(try field(256)), height = read(try field(257))
        try #require(width == 128 && height == 96 && data.count == strip + width * height * 2)
        let black = 4096, span = 57344
        let offset = read(try field(50714))
        set(offset, black)
        set(offset + 4, 1)
        set(try field(50717), black + span)
        if let ev {
            let baseline = read(try field(50730))
            set(baseline, ev)
            set(baseline + 4, 1)
        }
        if sensor == .weighted {
            // AsShotNeutral = (1/2, 1, 1/4), with the same attenuation in the mosaic.
            let neutral = read(try field(50728))
            set(neutral, read(neutral + 4) / 2)
            set(neutral + 16, read(neutral + 20) / 4)
        }
        if sensor == .mixedRed {
            // ColorMatrix1 maps XYZ to camera space. For this chart, the camera
            // red channel measures three parts linear red and one part green.
            let matrix = read(try field(50721))
            for i in stride(from: matrix, to: matrix + 24, by: 8) {
                try #require(read(i + 4) == read(i + 28))
                set(i, 3 * read(i) + read(i + 24))
                set(i + 4, 4 * read(i + 4))
            }
        }
        let samples = sensor == .linearRGB ? 3 : 1
        if sensor == .monochrome || sensor == .linearRGB {
            set(try field(262), 34892, 2) // LinearRaw
            if sensor == .linearRGB {
                // Insert three BitsPerSample values before the interleaved strip.
                let bits = try field(258)
                set(bits - 4, 3)
                set(bits, strip)
                set(try field(277), 3, 2)
                set(try field(279), width * height * 6)
                data.replaceSubrange(strip..., with: [16, 0, 16, 0, 16, 0] as [UInt8])
                data.append(Data(count: width * height * 6))
                strip += 6
                set(try field(273), strip)
            }
            var omit: Set<Int> = [33421, 33422, 50710, 50711]
            if sensor == .monochrome { omit.formUnion([50721, 50728, 50778]) }
            if ev == nil { omit.insert(50730) }
            let keep = entries.filter { !omit.contains(read($0, 2)) }
            set(directory, keep.count, 2)
            for (target, source) in zip(entries, keep) {
                data.replaceSubrange(target..<(target + 12), with: data[source..<(source + 12)])
            }
            set(directory + 2 + keep.count * 12, 0)
        }
        for y in 0..<height {
            for x in 0..<width {
                let bar = max(0, min(3, (x - 4) / 28))
                // Reverse the bottom row so both crop axes are observable.
                let patch = y < 6 + 40 ? bar : 3 - bar
                for i in 0..<samples {
                    let channel = samples == 3 ? i : (x & 1) + (y & 1)
                    let color = sensor == .monochrome ? span / 2 : span >> (channel + 1)
                    let signal = [0, span / 8, color, span][patch]
                    let divisor = sensor == .weighted ? [2, 1, 4][channel] : 1
                    set(strip + 2 * ((y * width + x) * samples + i), black + signal / divisor, 2)
                }
            }
        }
        return data
    }

    @Test(arguments: Sensor.allCases)
    func linearLevelsAndSensorClipping(_ sensor: Sensor) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: file) }
        let color: [Float] = switch sensor {
        case .monochrome: [0.5, 0.5, 0.5]
        case .mixedRed: [7.0 / 12, 0.25, 0.125]
        default: [0.5, 0.25, 0.125]
        }
        let expected: [[Float]] = [[0, 0, 0], [0.125, 0.125, 0.125], color, [1, 1, 1]]
        let saturated: UInt8 = sensor == .monochrome ? 1 : sensor == .weighted ? 2 : 7
        let exposures: [Int?] = sensor == .monochrome ? [nil, -1, 0, 1] : [-1, 0, 1]
        for ev in exposures {
            try chart(sensor, ev: ev).write(to: file)
            let gain = exp2(Float(ev ?? 0))
            for limit in [nil, 56] {
                let (image, tags) = try WindowsImageDecoder.decode(url: file, maxDimension: limit)
                let clipping = try #require(image.clippingMask)
                #expect(tags.pixelWidth == 112 && tags.pixelHeight == 80 && tags.sourceOrientation == 6)
                #expect(image.width == (limit ?? 112))
                for bar in 0..<8 {
                    let patch = bar < 4 ? bar : 7 - bar
                    let rgb = expected[patch]
                    let y = image.height * (bar < 4 ? 1 : 3) / 4
                    let index = y * image.width + (2 * (bar % 4) + 1) * image.width / 8
                    let p = image.pixels[index]
                    for c in 0..<3 {
                        #expect(abs(p[c] - gain * rgb[c]) < 0.002)
                    }
                    #expect(clipping[index] == (patch == 3 ? saturated : 0))
                }
            }
        }
    }

    @Test(arguments: [Sensor.monochrome, .linearRGB])
    func savedDNGKeepsTheOldWindowOnlyInReducedPreviews(_ sensor: Sensor) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: file) }
        try chart(sensor, ev: 0).write(to: file)
        let (old, tags) = try WindowsImageDecoder.decode(url: file, maxDimension: 56, legacyDNGPreview: true)
        // The old 56 × 40 preview sampled the top left quarter of a full raster.
        #expect(abs(old.pixels[30 * 56 + 49].y - 0.125) < 0.002)
        let (turned, _) = try WindowsImageDecoder.decode(
            url: file, maxDimension: 56, rawSourceOrientation: nil, legacyDNGPreview: true)
        #expect(turned.pixels.elementsEqual(old.pixels.reversed()))
        for limit in [nil, 80] {
            let (current, header) = try WindowsImageDecoder.decode(url: file, maxDimension: limit)
            let (saved, _) = try WindowsImageDecoder.decode(url: file, maxDimension: limit, legacyDNGPreview: true)
            #expect(header == tags)
            #expect(current.pixels == saved.pixels)
            #expect(current.clippingMask == saved.clippingMask)
        }
    }
}
