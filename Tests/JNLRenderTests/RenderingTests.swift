import Foundation
import JNLCore
import Testing

@testable import JNLRender

func testScan(_ w: Int = 96, _ h: Int = 64) throws -> LinearImage {
    var pixels = [Pixel]()
    for y in 0..<h {
        for x in 0..<w {
            let r = 0.12 + Float(x) / Float(w) * 0.66
            let g = 0.08 + Float(y) / Float(h) * 0.41
            pixels.append(Pixel(r, g, 0.17, 1))
        }
    }
    return try LinearImage(width: w, height: h, pixels: pixels)
}

func testAnalysis() -> FilmAnalysis {
    var a = FilmAnalysis.fallback
    a.aperture = NormalizedRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
    a.confidence = 1
    a.densityStatistics = DensityStatistics(
        filmBaseLinear: RGBValue(red: 0.8, green: 0.6, blue: 0.4),
        maximumDensityLinear: RGBValue(red: 0.08, green: 0.06, blue: 0.04), apertureSampleCount: 1024,
        filmBaseSampleCount: 100)
    return a
}

@Suite struct RenderingTests {
    @Test func twoPlacesComeOutGrey() throws {
        let scan = try LinearImage(width: 120, height: 80, pixels: (0..<(120 * 80)).map {
            $0 % 120 < 60 ? Pixel(0.5, 0.36, 0.25, 1) : Pixel(0.2, 0.16, 0.095, 1)
        })
        func picture(_ curve: ToneCurve?) throws -> [TwoPointNeutral.Patch] {
            var a = FilmAdjustments.neutral
            a.toneCurve = curve
            let bytes = [UInt8](try Renderer.render(RenderRequest(source: scan, adjustments: a, analysis: testAnalysis(),
                                                                  target: .export(.init(format: .tiff)))).image.data)
            return [30, 90].map { x in
                let i = (40 * 120 + x) * 4
                return .init(RGBValue(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255, blue: Double(bytes[i + 2]) / 255))
            }
        }
        let before = try picture(nil), after = try picture(TwoPointNeutral(before[0], before[1]).applied(to: ToneCurve()))
        for (then, now) in zip(before, after) {
            #expect(then.chroma > 2 && now.chroma < 1, "\(then) \(now)")
            #expect(abs(then.lightness - now.lightness) < 1)
        }
    }

    @Test func bottomLeftAndOrientation() throws {
        let input = try LinearImage(
            width: 2, height: 2, rgba: [0, 0, 1, 1, 1, 1, 1, 1, 1, 0, 0, 1, 0, 1, 0, 1], rowOrder: .bottomToTop)
        var r = RenderRequest(
            source: input, adjustments: .neutral, isConverted: false, target: .export(.standardJPEG))
        let red = [255, 0, 0, 255]
        let blue = [0, 0, 255, 255]
        let white = [255, 255, 255, 255]
        let green = [0, 255, 0, 255]
        for (i, order) in [
            [red, green, blue, white], [blue, red, white, green], [white, blue, green, red],
            [green, white, red, blue]
        ].enumerated() {
            r.adjustments.rotationQuarterTurns = i
            r.adjustments.isHorizontallyFlipped = false
            #expect(try Renderer.render(r).image.data.map(Int.init) == order.flatMap { $0 })
            r.adjustments.isHorizontallyFlipped = true
            #expect(try Renderer.render(r).image.data.map(Int.init) == [1, 0, 3, 2].flatMap { order[$0] })
        }
    }

    @Test func geometryAndDetail() throws {
        var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        r.adjustments.preserveSprockets = false
        r.adjustments.rotationQuarterTurns = 1
        let rotated = try Renderer.render(r)
        #expect(rotated.image.width == 48 && rotated.image.height == 72)
        r.adjustments.crop = FrameCrop(aspect: .square)
        #expect(try Renderer.render(r).image.height == 48)
        r.adjustments.crop = nil
        r.adjustments.keystoneHorizontal = 0.15
        r.adjustments.straightenDegrees = -4
        let size = r.adjustments.geometryCorrection(aspect: 48.0 / 72).cropScale
        let full = try Renderer.render(r)
        #expect(full.image.width == Int(48 * size) && full.image.height == Int(72 * size))
        r.target = .detail(longEdge: 8000, rect: RenderRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let patch = try Renderer.render(r)
        let x = full.image.width / 4
        let y = full.image.height / 4
        for j in 0..<patch.image.height {
            let start = (j + y) * full.image.rowBytes + x * 4
            #expect(
                full.image.data[start..<start + patch.image.rowBytes]
                    == patch.image.data[j * patch.image.rowBytes..<(j + 1) * patch.image.rowBytes])
        }
        #expect(RenderRect.unit.limitedLongEdge(10000, size: .init(width: 10000, height: 10000)) == 4092)
    }

    /// A slide with neutral settings is the scan, to the last code value, and
    /// every tool still works on it.
    @Test func aSlideIsShownAsScannedAndDeveloped() throws {
        var scan = RenderRequest(source: try testScan(), adjustments: .neutral, isConverted: false)
        let original = try Renderer.render(scan).image
        scan.isSlide = true
        let slide = try Renderer.render(scan)
        #expect(slide.image.width == original.width && slide.image.height == original.height)
        #expect(zip(slide.image.data, original.data).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // The film edge of a negative has no meaning here.
        scan.adjustments.preserveSprockets = false
        #expect(try Renderer.render(scan).image.data == slide.image.data)
        scan.adjustments.exposure = 0.5
        let brighter = try Renderer.render(scan).image.data
        #expect(zip(brighter, slide.image.data).allSatisfy { $0 >= $1 } && brighter != slide.image.data)
        scan.adjustments = .neutral
        scan.adjustments.localAdjustments = [RadialLocalAdjustment(
            name: "A", mask: RadialMask(center: .center, radiusX: 0.2, radiusY: 0.2), tone: LocalToneAdjustment(exposure: 1)
        )]
        let masked = try Renderer.render(scan).image
        let middle = masked.height / 2 * masked.rowBytes + masked.width / 2 * 4
        #expect(masked.data[middle] > slide.image.data[middle] && masked.data[0] == slide.image.data[0])
        scan.adjustments.localAdjustments = nil
        scan.adjustments.monochrome = MonochromeSettings()
        let gray = try Renderer.render(scan).image.data
        #expect(stride(from: 0, to: gray.count, by: 4).allSatisfy { abs(Int(gray[$0]) - Int(gray[$0 + 2])) <= 1 })
    }

    @Test func developmentAndEdges() throws {
        let scan = try testScan()
        var r = RenderRequest(source: scan, adjustments: .neutral, analysis: testAnalysis())
        let developer = Developer(testAnalysis(), r.adjustments, nil, nil)
        let c = developer.apply(RGB(0.4, 0.12, 0.04))
        #expect(abs(c.x - 1 / 9) < 1e-5 && abs(c.y - 4 / 9) < 1e-5 && abs(c.z - 1) < 1e-5)
        r.adjustments.exposure = 2
        r.adjustments.borderTone = .charcoal
        let process = try Pipeline(r).processing
        #expect(process.apply(.one, 0, 0) == RGB(NegativeBorderTone.charcoal.linearPaperColor))
        #expect(process.apply(.zero, 0, 0) == RGB(NegativeBorderTone.charcoal.linearBorderColor))
        r.adjustments.negativeConversionMethod = .adaptiveLegacy
        let legacy = Developer(testAnalysis(), r.adjustments, nil, nil)
        #expect(legacy.apply(.one) == .zero)
        #expect(abs(legacy.apply(.zero).min() - 1) < 1e-5)
        #expect(try Pipeline(r).processing.apply(.one, 0, 0).x > 2)
    }

    @Test func recoveryAndTone() {
        let recovery = Recovery(highlights: -0.2, shadows: 0.15)
        let c = recovery.apply(RGB(0.1, 0.25, 0.5))
        #expect(abs(c.x - 0.088404) < 0.001 && abs(c.y - 0.234107) < 0.001 && abs(c.z - 0.488452) < 0.001)
        var a = FilmAdjustments.neutral
        a.temperature = 200
        #expect(abs(GlobalTone(a).apply(.one).z - 1.028927) < 1e-5)
        a.temperature = 0
        a.saturation = -1
        #expect(abs(GlobalTone(a).apply(RGB(1, 0, 0)).z - 0.2125) < 1e-5)
        a.saturation = 0
        a.whites = 1
        #expect(abs(GlobalTone(a).apply(.one).x - RGBColor.decode(1.2)) < 1e-5)
        a.toneModel = .offsetLegacy
        #expect(abs(GlobalTone(a).apply(.one).x - 1.035) < 1e-5)
    }

    @Test func maskAndCreativeLook() throws {
        let c = RGB(repeating: 0.18)
        var tone = LocalToneAdjustment(exposure: 1)
        let linear = Local(RadialLocalAdjustment(tone: tone))
        #expect(abs(linear.apply(c, at: .init(repeating: 0.5), protection: 1).x - 0.36) < 1e-5)
        #expect(linear.apply(c, at: .zero, protection: 0) == c)
        tone.exposureModel = nil
        let legacy = Local(RadialLocalAdjustment(tone: tone))
        #expect(
            abs(
                legacy.apply(c, at: .init(repeating: 0.5), protection: 0).x
                    - RGBColor.decode(2 * RGBColor.encode(0.18))) < 1e-5)
        var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        r.colorLook = try CubeLUT(
            title: "constant", size: 2, values: Array(repeating: RGBValue(red: 1, green: 0, blue: 0), count: 8))
        let process = try Pipeline(r).processing
        #expect(abs(process.apply(c, 48, 32).x - 1) < 1e-5)
        #expect(process.apply(c, 0, 0) == RGB(NegativeBorderTone.warmWhite.linearBorderColor))
        let grade = Grade(.init(shadows: .init(hueDegrees: 40, amount: 0.7)))!
        #expect(grade.apply(c).x > grade.apply(c).z)
    }

    @Test func blackAndWhiteAndToning() throws {
        var r = RenderRequest(source: try testScan(), adjustments: FilmAdjustments(), analysis: testAnalysis())
        r.adjustments.preserveSprockets = false
        let color = try Renderer.render(r).image.data
        func spread(_ data: Data) -> Int {
            var widest = 0
            for i in stride(from: 0, to: data.count, by: 4) {
                let red = Int(data[i]), green = Int(data[i + 1]), blue = Int(data[i + 2])
                let low = min(red, green, blue), high = max(red, green, blue)
                widest = max(widest, high - low)
            }
            return widest
        }
        #expect(spread(color) > 20)
        r.adjustments.monochrome = MonochromeSettings()
        let plain = try Renderer.render(r).image.data
        #expect(spread(plain) <= 1)
        r.adjustments.monochrome?.filter = .red
        let red = try Renderer.render(r).image.data
        #expect(spread(red) <= 1 && red != plain)
        r.adjustments.monochrome?.toning = .sepia
        let sepia = try Renderer.render(r).image.data
        #expect(spread(sepia) > 8)
        r.adjustments.monochrome?.isEnabled = false
        #expect(try Renderer.render(r).image.data == color)

        // The film around the picture keeps its own colour.
        r.adjustments.preserveSprockets = true
        r.adjustments.monochrome = nil
        let strip = try Renderer.render(r).image
        r.adjustments.monochrome = MonochromeSettings(toning: .cold)
        let toned = try Renderer.render(r).image
        #expect(Array(strip.data[0..<(strip.width * 4)]) == Array(toned.data[0..<(strip.width * 4)]))
    }

    @Test func gallerySheetSurroundsThePicture() throws {
        struct Boxes: TextRasterizer {
            func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
                TextMask(width: 9, height: 3, ascent: 3, coverage: [UInt8](repeating: 255, count: 27))
            }
        }
        var r = RenderRequest(source: try testScan(), analysis: testAnalysis(), target: .export(.standardJPEG))
        r.adjustments.preserveSprockets = false
        let bare = try Renderer.render(r).image
        r.frameLines = [FrameCaptionLine(text: "Portra 400", isTitle: true)]
        r.text = Boxes()
        for depth in ExportBitDepth.allCases {
            let frame = ExportFrame(matte: .warmWhite, shape: .instant, margin: 0.1)
            r.target = .export(ExportRecipe(format: .tiff, bitDepth: depth, frame: frame))
            var bytes = Data(), rows = 0
            let info = try Renderer.streamExport(r, tileRows: 7) { y, tile in
                #expect(y == rows && tile.height <= 7)
                rows += tile.height
                bytes.append(tile.data)
            }
            let whole = try Renderer.render(r).image
            #expect(whole.data == bytes && info.fullSize.width == whole.width && info.fullSize.height == rows)
            guard depth == .eight else { continue }
            let layout = ExportFrameLayout(picture: bare.width, bare.height, frame: frame, lines: 1)
            #expect(whole.width == layout.width && whole.height == layout.height)
            func pixel(_ image: RenderedPixels, _ x: Int, _ y: Int) -> [UInt8] {
                Array(image.data[(y * image.width + x) * 4..<(y * image.width + x) * 4 + 4])
            }
            #expect(pixel(whole, 0, 0) == [247, 242, 233, 255])
            #expect(pixel(whole, whole.width - 1, whole.height - 1) == [247, 242, 233, 255])
            for (x, y) in [(0, 0), (bare.width - 1, bare.height - 1), (bare.width / 2, 5)] {
                #expect(pixel(whole, layout.pictureX + x, layout.pictureY + y) == pixel(bare, x, y))
            }
            let ink = pixel(whole, whole.width / 2, Int(layout.baselines[0].rounded()) - 1)
            #expect(ink[0] < 60 && ink[3] == 255)
        }
    }

    @Test func pausedDustAndLook() throws {
        for target: RenderTarget in [.thumbnail(), .preview(longEdge: 120), .export(.archivalTIFF)] {
            var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis(), target: target)
            let reference = try Renderer.render(r).image.data
            r.adjustments.healSpots = [HealSpot(points: [.center], source: .init(x: 0.2, y: 0.3))]
            r.adjustments.colorLookID = UUID()
            r.adjustments.pausedSections = [.dust, .lut]
            #expect(try Renderer.render(r).image.data == reference)
            r.colorLook = try CubeLUT(title: "blue", size: 2,
                                      values: Array(repeating: .init(red: 0, green: 0, blue: 1), count: 8))
            #expect(try Renderer.render(r).image.data == reference)
            r.adjustments.pausedSections = [.dust]
            #expect(try Renderer.render(r).image.data != reference)
        }
    }

    @Test func streamedExport() throws {
        var r = RenderRequest(source: try testScan(320, 180), adjustments: .neutral, analysis: testAnalysis())
        r.adjustments.healSpots = [
            HealSpot(points: [.center, .init(x: 0.55, y: 0.55)], source: .init(x: 0.3, y: 0.2))
        ]
        for edge in [nil, 256, 6000] as [Int?] {
            r.target = .export(.init(format: .tiff, bitDepth: .sixteen, maxLongEdge: edge))
            var rows = 0
            var data = Data()
            try Renderer.streamExport(r, tileRows: 11) { start, tile in
                #expect(start == rows && tile.height <= 11)
                #expect(tile.data.count <= 320 * 11 * 8)
                rows += tile.height
                data.append(tile.data)
            }
            #expect(rows == (edge == 256 ? 144 : 180))
            var one = Data()
            try Renderer.streamExport(r, tileRows: 200) { _, tile in one.append(tile.data) }
            #expect(data == one)
        }
    }

    @Test func chromaNoiseKeepsTilesAndFullPreviewInStep() throws {
        let source = try LinearImage(width: 64, height: 40, pixels: (0..<64 * 40).map { index in
            let x = index % 64, y = index / 64
            let edge = x < 32 ? Pixel(0.32, 0.15, 0.12, 1) : Pixel(0.12, 0.18, 0.34, 1)
            let grain = Float((x * 13 + y * 7) % 11) / 10_000
            return Pixel(edge.x + grain, edge.y + grain * 0.4, edge.z + grain * 0.2, 1)
        })
        var adjustments = FilmAdjustments.neutral
        adjustments.chromaNoiseReduction = 1
        var export = RenderRequest(source: source, adjustments: adjustments,
                                   isConverted: false, target: .export(.init(format: .tiff, colorSpace: .sRGB)))
        let whole = try Renderer.render(export).image
        var tiled = Data()
        try Renderer.streamExport(export, tileRows: 7) { _, tile in tiled.append(tile.data) }
        #expect(tiled == whole.data)

        export.target = .preview(longEdge: 64)
        let preview = try Renderer.render(export).image.raster()
        let finished = try whole.raster()
        #expect(preview.width == finished.width && preview.height == finished.height)
        for (a, b) in zip(preview.rgba, finished.rgba) { #expect(abs(Int(a) - Int(b)) <= 2) }

        adjustments.chromaNoiseReduction = nil
        export.adjustments = adjustments
        let zero = try Renderer.render(export).image.raster()
        export.adjustments.chromaNoiseReduction = 0
        let explicitZero = try Renderer.render(export).image.raster()
        #expect(zero.rgba == explicitZero.rgba)
    }

    @Test func theToneCurveBendsThePictureOnly() throws {
        let analysis = testAnalysis()
        func picture(_ curve: ToneCurve?, mono: Bool = false) throws -> [UInt8] {
            var a = FilmAdjustments.neutral
            a.toneCurve = curve
            a.monochrome = mono ? MonochromeSettings() : nil
            // The curves work on sRGB values, so look at them there.
            let request = RenderRequest(source: try testScan(120, 80), adjustments: a, analysis: analysis,
                                        target: .export(.init(format: .tiff)))
            return [UInt8](try Renderer.render(request).image.data)
        }
        let plain = try picture(nil)
        #expect(try picture(ToneCurve()) == plain)
        #expect(try picture(ToneCurve(master: [CurvePoint(0, 0), CurvePoint(0.5, 0.5), CurvePoint(1, 1)])) == plain)

        let center = (40 * 120 + 60) * 4
        let lifted = try picture(ToneCurve(master: [CurvePoint(0, 0.4), CurvePoint(1, 1)]))
        #expect(lifted[0..<4] == plain[0..<4])
        for c in 0..<3 {
            let wanted = 102 + Double(plain[center + c]) * 0.6
            #expect(abs(Double(lifted[center + c]) - wanted) < 1.6)
        }
        let blue = try picture(ToneCurve(blue: [CurvePoint(0, 0), CurvePoint(1, 0.5)]))
        #expect(blue[center] == plain[center] && blue[center + 1] == plain[center + 1])
        #expect(abs(Double(blue[center + 2]) - Double(plain[center + 2]) / 2) < 1.6)
        // A channel curve leaves black and white neutral.
        let grey = try picture(ToneCurve(blue: [CurvePoint(0, 0), CurvePoint(1, 0.5)]), mono: true)
        #expect(grey[center] == grey[center + 1] && grey[center] == grey[center + 2])

        // A paper grade goes through the same table: none on grade 2, and
        // the published ratio of contrast in the middle on the others.
        func print(_ mono: MonochromeSettings, _ curve: ToneCurve? = nil) throws -> [UInt8] {
            var a = FilmAdjustments.neutral
            a.monochrome = mono
            a.toneCurve = curve
            return [UInt8](try Renderer.render(RenderRequest(source: try testScan(120, 80), adjustments: a, analysis: analysis,
                                                            target: .export(.init(format: .tiff)))).image.data)
        }
        let two = try print(.init())
        #expect(try print(.init(paperGrade: 2)) == two && print(.init(paperGrade: 2, highlightGrade: 2)) == two)
        let bent = ToneCurve(master: CurveStyle.strong.points)
        #expect(try print(.init(paperGrade: 2), bent) == print(.init(), bent))
        let hard = try print(.init(paperGrade: 5)), soft = try print(.init(paperGrade: -1))
        #expect(hard != two && soft != two)
        for i in stride(from: 0, to: two.count, by: 4) where hard[i] != two[i] {
            #expect((hard[i] > two[i]) == (two[i] > 127) && hard[i] == hard[i + 1])
        }
    }

    @Test func sharpenedExportReadsAcrossBands() throws {
        var r = RenderRequest(source: try testScan(320, 180), adjustments: .neutral, analysis: testAnalysis())
        for edge in [nil, 256] as [Int?] {
            func file(_ sharpening: ExportSharpening?, rows: Int) throws -> Data {
                r.target = .export(.init(format: .tiff, bitDepth: .sixteen, maxLongEdge: edge, sharpening: sharpening))
                var data = Data()
                try Renderer.streamExport(r, tileRows: rows) { _, tile in data.append(tile.data) }
                return data
            }
            let whole = try file(ExportSharpening(target: .matte), rows: 200)
            #expect(try file(ExportSharpening(target: .matte), rows: 3) == whole)
            #expect(try file(nil, rows: 200) != whole)
        }
    }

    @Test func sharpeningLiftsEdgesButNotGrain() throws {
        let width = 40, height = 12
        func contrast(_ low: Float, _ high: Float, _ settings: ExportSharpening) throws -> (Float, Float, Float) {
            let rows = (0..<width * height).map { index -> Pixel in
                let value = index % width < width / 2 ? low : high
                return Pixel(value, value, value, 1)
            }
            let output = try Sharpener(settings).band(rows, top: 0, width: width, height: height, first: 0, count: height)
            let line = output[(5 * width)..<(6 * width)].map(\.x)
            return (line[width / 2 - 1], line[width / 2], line[2])
        }
        for target in SharpeningTarget.allCases {
            let settings = ExportSharpening(target: target)
            let (dark, bright, flat) = try contrast(0.2, 0.5, settings)
            #expect(dark < 0.19 && bright > 0.51)
            #expect(abs(flat - 0.2) < 1e-5)
            let strong = try contrast(0.2, 0.5, ExportSharpening(target: target, strength: .high))
            #expect(strong.1 > bright && strong.1 < 0.75)
            // One part in two hundred: the size of film grain, not of an edge.
            let grain = try contrast(0.300, 0.303, settings)
            #expect(grain.1 - grain.0 < 0.0034)
            #expect(abs(settings.weights.reduce(0, +) - 1) < 1e-12)
        }
    }

    @Test func missingStepAndCancellation() async throws {
        var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        r.adjustments.colorLookID = UUID()
        let preview = try Renderer.render(r)
        #expect(preview.info.analysisToSave == nil && preview.info.missingStep == "LUT")
        r.target = .export(.archivalTIFF)
        #expect(throws: RenderError.missingStep("LUT")) { try Renderer.render(r) }
        r.adjustments.colorLookID = nil
        let task = Task { [r] in
            var calls = 0
            do {
                try Renderer.streamExport(r, tileRows: 1) { _, _ in
                    calls += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return false
            } catch is CancellationError { return calls == 1 }
        }
        #expect(try await task.value)
    }
}

extension RenderingTests {
    @Test func encodedHistogramAndQuantization() throws {
        let gray = Pixel(RGB(repeating: RGBColor.decode(129.0 / 255)), 1)
        let source = try LinearImage(width: 256, height: 160, pixels: Array(repeating: gray, count: 256 * 160))
        var r = RenderRequest(source: source, adjustments: .neutral, isConverted: false)
        let preview = try Renderer.render(r)
        let hist = try #require(preview.histogram)
        #expect(hist.red == hist.blue && hist.green == hist.red)
        #expect(hist.red[32] == 1 && hist.red.reduce(0, +) == 1)
        #expect(preview.thumbnail?.width == 240 && preview.thumbnail?.height == 150)
        r.source = try LinearImage(width: 1, height: 1, pixels: [Pixel(0.18, 0.5, 1, 1)])
        r.target = .export(.init(format: .tiff, bitDepth: .sixteen, colorSpace: .sRGB))
        let bytes = try Renderer.render(r).image.data
        #expect(Array(bytes) == [0x1b, 0x76, 0x40, 0xbc, 0xff, 0xff, 0xff, 0xff])
        r.target = .export(.standardJPEG)
        #expect(try Array(Renderer.render(r).image.data) == [118, 188, 255, 255])
    }

    @Test func manualWhiteBalanceAndRevision() throws {
        var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        r.adjustments.neutralWhiteBalance = .init(
            point: .center,
            sampledColor: .init(red: 0.5, green: 0.4, blue: 0.6), gains: .init(red: 1.1, green: 1, blue: 0.8))
        let raw = RGB(0.4, 0.3, 0.2)
        let p = try Pipeline(r).processing
        let corrected = p.apply(raw, 48, 32)
        #expect(abs(corrected.x - RGBColor.decode(1.1 * RGBColor.encode(1 / 9))) < 1e-5)
        #expect(corrected.y > corrected.z)
        r.adjustments.neutralWhiteBalance?.sourceFlatFieldRevision = UUID()
        let stale = try Pipeline(r).processing
        #expect(stale.wb == nil && p.wb != nil)
        #expect(p.apply(raw, 0, 0) == stale.apply(raw, 0, 0))
    }

    @Test func thumbnailSamplesBeforeReduction() throws {
        // Noisy black/paper transitions and very dark negatives must not
        // be flattened by the fast path for smooth blocks.
        let pixels = (0..<64 * 32).map { i -> Pixel in
            let value: Float = i % 4 < 2 ? 0.08 : 0.8
            return Pixel(value, value * 0.75, value * 0.5, 1)
        }
        let image = try LinearImage(width: 64, height: 32, pixels: pixels)
        var r = RenderRequest(
            source: image, adjustments: .neutral, analysis: testAnalysis(), target: .thumbnail(longEdge: 8))
        let pipeline = try Pipeline(r)
        #expect(abs(pipeline.mip(2, 2, 8).x - 0.5) < 1e-5)
        r.adjustments.isHorizontallyFlipped = true
        #expect(abs(try Pipeline(r).mip(2, 2, 8).x - 0.5) < 1e-5)
    }

    @Test func malformedInputsAndStrictDetail() throws {
        #expect(throws: RenderError.invalidImage) {
            try LinearImage(width: 1, height: 1, pixels: [Pixel(.nan, 1, 1, 1)])
        }
        var r = RenderRequest(source: try testScan(), target: .detail(longEdge: 200, rect: nil))
        r.adjustments.colorLookID = UUID()
        #expect(throws: RenderError.missingStep("LUT")) { try Renderer.render(r) }
        r.colorLook = try CubeLUT(title: "bad", size: 2, values: Array(repeating: RGB.zero.value, count: 8))
        r.colorLook?.size = 4
        #expect(throws: RenderError.invalidSettings) { try Renderer.render(r) }
        r.colorLook = nil
        r.adjustments = .neutral
        r.adjustments.tint = .nan
        #expect(throws: RenderError.invalidSettings) { try Renderer.render(r) }
    }
}

extension RenderingTests {
    @Test func previewTaskCancellationAndDetailCoverage() async throws {
        let renderer = PreviewRenderer()
        var r = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        let task = Task { [r] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await renderer.render(r)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let visible = RenderRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        r.target = .detail(longEdge: 90, rect: visible.detailWindow)
        r.adjustments.colorLookID = UUID()
        r.allowDetailFallback = true
        let info = try await renderer.render(r).info
        #expect(info.missingStep == "LUT")
        #expect(info.covers(visible, requiredLongEdge: 92, nativeLongEdge: 96))
        #expect(!info.covers(visible, requiredLongEdge: 96, nativeLongEdge: 96))
        #expect(!info.covers(.unit, requiredLongEdge: 92, nativeLongEdge: 96))
        await renderer.cancel()
    }
}

extension RenderingTests {
    @Test func skinProtectionAndOffApertureGrading() throws {
        var request = RenderRequest(source: try testScan(), adjustments: .neutral, analysis: testAnalysis())
        request.adjustments.skinProtection = 1
        request.adjustments.colorGrading = .init(midtones: .init(hueDegrees: 185, amount: 0.7))
        request.colorLook = try CubeLUT(
            title: "blue", size: 2,
            values: Array(repeating: .init(red: 0, green: 0, blue: 1), count: 8))
        let skin = Curve.decode(RGB(0.72, 0.54, 0.42))
        let color = try Pipeline(request).processing
        let protected = color.creative(skin, true)
        #expect(((protected - skin) * (protected - skin)).sum() < 1e-10)
        let sky = RGB(0.02, 0.23, 0.43)
        #expect(color.creative(sky, false) == sky)
        let transformed = color.creative(sky, true)
        #expect(transformed.x == 0 && transformed.y == 0 && abs(transformed.z - 1) < 1e-6)
        let local = Local(RadialLocalAdjustment(tone: .init(exposure: 0, temperature: 0.5, tint: 0.3)))
        let neutral = local.apply(skin, at: .init(repeating: 0.5), protection: 1)
        #expect(((neutral - skin) * (neutral - skin)).sum() < 1e-10)
        #expect(local.apply(skin, at: .init(repeating: 0.5), protection: 0).x > skin.x)
    }

    @Test func tenBitAVIFStreamsSixteenBitSurface() throws {
        let width = 16, height = 80
        let source = try LinearImage(width: width, height: height, pixels: Array(repeating: SIMD4<Float>(0.5, 0.25, 0.75, 1), count: width * height))
        let recipe = ExportRecipe(format: .avif, colorSpace: .displayP3, jpegQuality: 1, avifBitDepth: 10)
        let request = RenderRequest(source: source, isConverted: false, target: .export(recipe))
        var rows = 0
        var totalBytes = 0
        try Renderer.streamExport(request, tileRows: 64) { first, tile in
            #expect(first == rows)
            #expect(tile.bitDepth == .sixteen)
            #expect(tile.data.count == width * tile.height * 8)
            rows += tile.height
            totalBytes += tile.data.count
        }
        #expect(rows == height)
        #expect(totalBytes == width * height * 8)

        let rendered = try Renderer.render(request)
        #expect(rendered.image.bitDepth == .sixteen)
        #expect(rendered.image.data.count == width * height * 8)
    }
}
