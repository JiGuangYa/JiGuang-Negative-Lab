import Foundation
import JNLCore
import Testing

@testable import JNLRender

@Suite struct ColorTests {
    @Test func eightColourMixer() {
        var a = FilmAdjustments.neutral
        a.colorMixer = [MixerBand(hue: 0.6, saturation: 0.4, luminance: 0.2)]
        let mixer = ColorMixer(a.mixerBands)
        for grey: Float in [-0.4, 0, 0.35, 1, 2] {
            let c = RGB(repeating: grey)
            #expect(mixer.apply(c) == c)
        }
        #expect(mixer.apply(RGB(0, 1, 0)) == RGB(0, 1, 0))
        #expect(mixer.apply(RGB(1, 0, 0)) != RGB(1, 0, 0))
        let v = mixer.apply(RGB(1.5, -0.1, 0.05))
        #expect(v.max() > 1 && v.min() < 0)
        let all = ColorMixer(Array(repeating: MixerBand(hue: 0.5), count: 8))
        for angle in 0...360 { #expect(all.adjustment(Float(angle)).x == 0.5) }
        #expect(abs(mixer.adjustment(0).x - mixer.adjustment(360).x) < 1e-6)
        a.pausedSections = [.mixer]
        #expect(a.rendered.activeMixer == nil && a.activeMixer != nil)
        #expect(FilmAdjustments.neutral.applyingPreset(a, amount: 200).mixerBands[0].hue == 1)
    }

    @Test func primariesAndTransfer() {
        #expect(abs(RGBColor.decode(0.5) - 0.21404114) < 1e-6)
        #expect(abs(RGBColor.decode(0.5, space: .adobeRGB1998) - 0.2177555) < 1e-6)
        let red = RGBColor.fromLinearSRGB(RGB(1, 0, 0), to: .displayP3)
        #expect(abs(red.x - 0.822462) < 1e-5 && abs(red.z - 0.017083) < 1e-5)
        for space in ExportColorSpace.allCases {
            let input = RGB(1.4, -0.07, 0.1)
            let restored = RGBColor.linearSRGB(RGBColor.fromLinearSRGB(input, to: space), from: space)
            #expect(((input - restored) * (input - restored)).sum() < 1e-9)
            for v: Float in [-0.04, 0, 0.0031308, 0.5, 1, 1.4] {
                #expect(abs(RGBColor.decode(RGBColor.encode(v, space: space), space: space) - v) < 1e-5)
            }
        }
    }

    @Test func profiles() {
        for space in ExportColorSpace.allCases {
            let bytes = ICCProfile.data(for: space)
            func read(_ i: Int) -> Int { bytes[i..<i + 4].reduce(0) { $0 * 256 + Int($1) } }
            #expect(read(0) == bytes.count)
            #expect(read(8) == 0x0240_0000)
            #expect(String(decoding: bytes[36..<40], as: UTF8.self) == "acsp")
            #expect(read(128) == 9)
            var tags = [String: Int]()
            for i in stride(from: 132, to: 132 + 12 * 9, by: 12) {
                let offset = read(i + 4)
                #expect(offset % 4 == 0 && offset + read(i + 8) <= bytes.count)
                tags[String(decoding: bytes[i..<i + 4], as: UTF8.self)] = offset
            }
            let colorant = Double(read(tags["rXYZ"]! + 8)) / 65536
            let expected = space == .sRGB ? 0.43607 : space == .displayP3 ? 0.51512 : 0.60976
            #expect(abs(colorant - expected) < 0.0001)
            let curve = tags["rTRC"]!
            #expect(curve == tags["gTRC"] && curve == tags["bTRC"])
            if space == .adobeRGB1998 {
                #expect(read(curve + 8) == 1)
                #expect(read(curve + 12) >> 16 == 563)
            } else {
                #expect(read(curve + 8) == 4096)
                #expect(abs(Double(read(curve + 12 + 4096) >> 16) / 65535 - 0.21415) < 0.0001)
            }
        }
    }

    @Test func floatAndPortablePixmaps() throws {
        var pf = Data("PF\n1 2\n-0.5\n".utf8)
        for n: Float in [2, 0, 0, 0, 4, 0] {
            var bits = n.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { pf.append(contentsOf: $0) }
        }
        let pixels = try LinearImage.readPixmap(pf)
        #expect(pixels.pixels == [Pixel(0, 2, 0, 1), Pixel(1, 0, 0, 1)])
        let ppm = try LinearImage.readPixmap(Data("P6\n1 1\n255\n".utf8) + Data([255, 0, 0]))
        #expect(ppm.pixels == [Pixel(1, 0, 0, 1)])
        #expect(throws: RenderError.invalidFile) { try LinearImage.readPixmap(pf.dropLast()) }
    }

    @Test func composedPagesConvertPreviewsToSRGB() throws {
        let colors: [SIMD4<Float>] = [[0.5, 0.5, 0.5, 1], [0.8, 0.1, 0.05, 1], [0.02, 0.3, 0.6, 1], [0, 0, 0, 1], [1, 1, 1, 1]]
        let source = try LinearImage(width: 5, height: 1, pixels: colors)
        var adjustments = FilmAdjustments.neutral
        adjustments.preserveSprockets = true
        func render(_ space: ExportColorSpace) throws -> [UInt8] {
            let recipe = ExportRecipe(format: .tiff, bitDepth: .eight, colorSpace: space)
            let request = RenderRequest(source: source, adjustments: adjustments, isConverted: false, target: .export(recipe))
            return try Renderer.render(request).image.raster().rgba
        }
        let wide = try render(.displayP3), standard = try render(.sRGB)
        #expect(zip(wide, standard).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(wide) \(standard)")
    }
}
