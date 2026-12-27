import CoreGraphics
import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// The same boxes on both sides: fonts are the only platform-specific part.
struct BoxCaption: TextRasterizer {
    func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
        let height = max(1, Int(size.rounded())), width = max(1, Int(Double(text.count) * size / 2))
        let rows = (0..<height).flatMap { y in (0..<width).map { UInt8(truncatingIfNeeded: $0 * 7 + y * 13) } }
        return TextMask(width: width, height: height, ascent: height, coverage: rows)
    }
}

@main
struct PortableParity {
    typealias Scenario = JNLRenderDigest.Scenario
    static func variants(_ base: Scenario) -> [Scenario] {
        var all = [Scenario]()
        func variant(_ name: String, _ change: (inout FilmAdjustments) -> Void) {
            var next = base
            next.name = name
            change(&next.asset.adjustments)
            all.append(next)
        }
        for preset in DevelopmentPresetCatalog.builtIn {
            variant(preset.name) { $0 = preset.adjustments }
        }
        for stock in FilmStockProfileCatalog.builtIn where !stock.isNameOnly {
            variant(stock.id) { $0 = stock.recommendedAdjustments }
        }
        variant("legacy-tone") {
            $0.toneModel = nil
            $0.blacks = 0.25
        }
        variant("levels-lift") {
            $0.highlights = 0.46
            $0.whites = -0.21
            $0.blacks = 0.15
        }
        for filter in MonochromeFilter.allCases {
            variant("mono-\(filter.rawValue)") { $0.monochrome = MonochromeSettings(filter: filter) }
        }
        for toning in MonochromeToning.allCases {
            variant("tone-\(toning.rawValue)") {
                $0.monochrome = MonochromeSettings(filter: .yellow, filterStrength: 0.5, toning: toning, toningStrength: 1,
                                                   paperWarmth: toning == .cold ? -1 : 0.8)
                $0.preserveSprockets = toning != .sepia
                $0.straightenDegrees = toning == .selenium ? 2.5 : nil
            }
        }
        for style in CurveStyle.allCases where style != .linear {
            variant("curve-\(style.rawValue)") { $0.toneCurve = ToneCurve(master: style.points) }
        }
        let bend = [CurvePoint(0.06, 0), CurvePoint(0.3, 0.42), CurvePoint(0.62, 0.55), CurvePoint(0.94, 1)]
        variant("curve-channels") {
            $0.toneCurve = ToneCurve(master: CurveStyle.soft.points, red: bend, green: ToneCurve.line,
                                     blue: [CurvePoint(0, 0.12), CurvePoint(0.5, 0.44), CurvePoint(1, 0.9)])
            $0.preserveSprockets = false
        }
        if let pair = try? TwoPointNeutral(.init(RGBValue(red: 0.25, green: 0.31, blue: 0.24)), .init(RGBValue(red: 0.74, green: 0.69, blue: 0.75))) {
            variant("curve-two-greys") { $0.toneCurve = pair.applied(to: ToneCurve()) }
        }
        variant("curve-mono") {
            $0.toneCurve = ToneCurve(master: CurveStyle.strong.points, red: bend)
            $0.monochrome = MonochromeSettings(filter: .orange, toning: .sepia)
        }
        variant("paper-grade") {
            $0.toneCurve = ToneCurve(master: CurveStyle.soft.points)
            $0.monochrome = MonochromeSettings(filter: .yellow, toning: .selenium, paperGrade: 4)
        }
        variant("split-grade") {
            $0.monochrome = MonochromeSettings(paperGrade: 5, highlightGrade: -1)
        }
        variant("chroma-noise") { $0.chromaNoiseReduction = 1 }
        variant("paper-soft") { $0.paperResponse = .soft }
        variant("paper-contrasty") { $0.paperResponse = .contrasty }
        variant("roll-off") {
            $0.highlightRollOff = 0.8
            $0.shadowRollOff = 0.6
            $0.exposure = 0.7
        }
        variant("eight-colour") {
            $0.colorMixer = MixerHue.allCases.indices.map { index in
                MixerBand(hue: index.isMultiple(of: 2) ? 0.32 : -0.27,
                          saturation: index < 3 ? 0.48 : -0.38, luminance: index < 4 ? -0.16 : 0.22)
            }
        }
        variant("paused-groups") {
            $0.exposure = 2
            $0.colorMixer = [MixerBand(hue: 1)]
            $0.monochrome = MonochromeSettings(filter: .orange)
            $0.toneCurve = ToneCurve(master: CurveStyle.strong.points)
            $0.pausedSections = DevelopmentSection.allCases
        }
        variant("transparent") { $0.borderTone = .transparent }
        variant("straighten") { $0.straightenDegrees = 6.3 }
        variant("keystone") {
            $0.keystoneVertical = 0.42
            $0.keystoneHorizontal = -0.25
        }
        for i in 0..<4 {
            variant("rotate-\(i)-flip") {
                $0.rotationQuarterTurns = i
                $0.isHorizontallyFlipped = true
            }
            variant("rotate-\(i)-hide") {
                $0.rotationQuarterTurns = i
                $0.preserveSprockets = false
            }
        }
        for ratio in CropAspectPreset.allCases {
            variant("crop-\(ratio.rawValue)") {
                $0.crop = FrameCrop(aspect: ratio, rect: NormalizedRect(x: 0.1, y: 0.13, width: 0.7, height: 0.72))
                $0.preserveSprockets = false
            }
        }
        variant("masked-crop") {
            $0.crop = FrameCrop(aspect: .square)
            $0.straightenDegrees = -3.7
            $0.keystoneHorizontal = 0.25
            $0.rotationQuarterTurns = 1
        }
        // The whole scan is turned first, then the frame is cut upright.
        func level(_ name: String, _ degrees: Double, _ change: (inout FilmAdjustments) -> Void = { _ in }) {
            variant("level-" + name) {
                $0.geometryOrder = .scanFirst
                $0.straightenDegrees = degrees
                change(&$0)
            }
        }
        level("edge", 4.2)
        level("cut", -3.1) { $0.preserveSprockets = false }
        level("whole", 5) { $0.geometryOrder = .wholeScan }
        level("whole-keystone", 2) {
            $0.geometryOrder = .wholeScan
            $0.keystoneVertical = 0.3
        }
        // Core Image reduces a keystone in a way of its own, half a step of
        // 255 away on the raster the frame is found on. That is enough to
        // move an edge by one of its 128 columns, so the frame is given here.
        all[all.count - 1].asset.filmAnalysis = .fallback
        all[all.count - 1].asset.filmAnalysis?.setManualAperture(
            .init(x: 0.14, y: 0.18, width: 0.53, height: 0.65), on: ScanLevel(aspect: 1.5, degrees: 2, vertical: 0.3))
        level("whole-cut", -4) {
            $0.geometryOrder = .wholeScan
            $0.preserveSprockets = false
            $0.rotationQuarterTurns = 1
        }
        // The negative beside the finished picture keeps its framing.
        for order in [GeometryOrder.scanFirst, .wholeScan] {
            level("negative-\(order.rawValue)", 3.7) {
                $0.geometryOrder = order
                $0.isHorizontallyFlipped = true
                $0.crop = FrameCrop(aspect: .free, rect: NormalizedRect(x: 0.15, y: 0.1, width: 0.6, height: 0.7))
            }
            all[all.count - 1].asset.isConverted = false
        }
        level("keystone", 0) {
            $0.keystoneVertical = 0.31
            $0.keystoneHorizontal = -0.22
        }
        level("turned", 2.6) {
            $0.rotationQuarterTurns = 3
            $0.isHorizontallyFlipped = true
            $0.keystoneVertical = 0.2
            $0.preserveSprockets = false
        }
        level("legacy", 3.3) { $0.negativeConversionMethod = nil }
        level("masked-crop", -4.4) {
            $0.crop = FrameCrop(aspect: .square)
            $0.rotationQuarterTurns = 1
        }
        level("crop", 6) {
            $0.crop = FrameCrop(aspect: .free, rect: NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6))
            $0.preserveSprockets = false
        }
        level("local", 3) {
            $0.localAdjustments = [RadialLocalAdjustment(
                name: "A", mask: RadialMask(center: NormalizedPoint(x: 0.4, y: 0.55), radiusX: 0.2, radiusY: 0.3),
                tone: LocalToneAdjustment(exposure: 0.8, saturation: 0.3))]
        }
        for kind in [MaskKind.linear, .luminance, .color] {
            level("component-" + kind.rawValue, 3.7) {
                $0.rotationQuarterTurns = 1
                $0.isHorizontallyFlipped = true
                $0.keystoneVertical = 0.17
                $0.localAdjustments = [RadialLocalAdjustment(
                    tone: LocalToneAdjustment(exposure: 1.2, saturation: 0.3),
                    components: [
                        MaskComponent(kind: kind, end: NormalizedPoint(x: 0.7, y: 0.24), tolerance: 0.42),
                        MaskComponent(subtract: true, shape: RadialMask(radiusX: 0.14, radiusY: 0.2))
                    ], amount: 0.74, inverted: kind == .color)]
            }
        }
        // Reversal film: developed, but never inverted and without film edge.
        func slide(_ name: String, _ change: (inout FilmAdjustments) -> Void = { _ in }) {
            var next = base
            next.name = "slide-" + name
            next.asset.isConverted = false
            next.asset.isSlide = true
            next.asset.filmAnalysis = nil
            next.asset.adjustments = .neutral
            change(&next.asset.adjustments)
            all.append(next)
        }
        let balance = NeutralWhiteBalance(point: .init(x: 0.5, y: 0.5), sampledColor: .init(red: 0.45, green: 0.52, blue: 0.57),
                                          gains: .init(red: 1.12, green: 0.97, blue: 0.88))
        let spots = [RadialLocalAdjustment(
            name: "A", mask: RadialMask(center: NormalizedPoint(x: 0.4, y: 0.55), radiusX: 0.2, radiusY: 0.3),
            tone: LocalToneAdjustment(exposure: 0.8, saturation: 0.3, temperature: 0.4))]
        slide("neutral")
        slide("developed") {
            $0.neutralWhiteBalance = balance
            $0.localAdjustments = spots
            $0.exposure = 0.4
            $0.shadows = 0.3
            $0.temperature = 300
            $0.skinProtection = 0.7
            $0.toneCurve = ToneCurve(master: CurveStyle.soft.points)
        }
        slide("level") {
            $0.geometryOrder = .scanFirst
            $0.straightenDegrees = 3.2
            $0.neutralWhiteBalance = balance
            $0.localAdjustments = spots
            $0.crop = FrameCrop(aspect: .square)
            $0.rotationQuarterTurns = 1
        }
        slide("mono") { $0.monochrome = MonochromeSettings(filter: .red, toning: .sepia) }
        for name in ["level-measured-refresh", "level-manual-refresh"] {
            var measured = base
            measured.name = name
            measured.asset.adjustments.geometryOrder = .scanFirst
            measured.asset.adjustments.straightenDegrees = 3.4
            measured.asset.filmAnalysis = .fallback
            if name == "level-manual-refresh" {
                measured.asset.filmAnalysis?.setManualAperture(
                    .init(x: 0.14, y: 0.16, width: 0.7, height: 0.64), on: ScanLevel(aspect: 1.5, degrees: 1.2))
            }
            all.append(measured)
        }
        var manual = base
        manual.name = "manual-aperture-refresh"
        manual.asset.filmAnalysis = .fallback
        manual.asset.filmAnalysis?.setManualAperture(.init(x: 0.14, y: 0.16, width: 0.7, height: 0.64))
        all.append(manual)
        var virtual = base
        virtual.name = "virtual-roll"
        virtual.asset.sourceCrop = NormalizedRect(x: 0.14, y: 0.17, width: 0.68, height: 0.66)
        all.append(virtual)
        return all
    }

    // D65, including negative components for colours outside the working
    // triangle. ColorScience.lab clamps negative linear sRGB components.
    static func lab(_ v: SIMD3<Float>, _ space: ExportColorSpace) -> ColorScience.Lab {
        let c = RGBColor.linearSRGB(v, from: space)
        let r = Double(c.x)
        let g = Double(c.y)
        let b = Double(c.z)
        func f(_ t: Double) -> Double { t > 216 / 24389.0 ? cbrt(t) : (24389 * t / 27 + 16) / 116 }
        let x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047)
        let y = f(0.2126729 * r + 0.7151522 * g + 0.072175 * b)
        let z = f((0.0193339 * r + 0.119192 * g + 0.9503041 * b) / 1.08883)
        var result = ColorScience.lab(fromLinearSRGB: RGBValue(red: 0, green: 0, blue: 0))
        result.l = 116 * y - 16
        result.a = 500 * (x - y)
        result.b = 200 * (y - z)
        return result
    }

    static func difference(_ reference: [UInt16], _ image: RenderedPixels) -> (Double, Double) {
        let space = image.colorSpace
        let table = (0..<65536).map { RGBColor.decode(Float($0) / 65535, space: space) }
        let values = image.data.withUnsafeBytes { raw in
            image.bitDepth == .eight ? raw.map { UInt16($0) * 257 } : Array(raw.bindMemory(to: UInt16.self))
        }
        var errors = [Double]()
        errors.reserveCapacity(values.count / 4)
        for i in stride(from: 0, to: values.count, by: 4) {
            func color(_ a: [UInt16]) -> ColorScience.Lab {
                lab(SIMD3(table[Int(a[i])], table[Int(a[i + 1])], table[Int(a[i + 2])]), space)
            }
            if reference[i] == values[i], reference[i + 1] == values[i + 1], reference[i + 2] == values[i + 2] {
                errors.append(0)
            } else {
                errors.append(ColorScience.deltaE2000(color(reference), color(values)))
            }
        }
        let mean = errors.reduce(0, +) / Double(errors.count)
        errors.sort()
        return (mean, errors[Int(ceil(Double(errors.count) * 0.99)) - 1])
    }

    static func bins(_ a: HistogramData, _ b: RenderHistogram) -> Double {
        // Undo the display's square-root and shared-peak normalization.
        func distribution(_ v: [Double]) -> [Double] {
            let sum = v.reduce(0) { $0 + $1 * $1 }
            return v.map { $0 * $0 / sum }
        }
        return zip([a.red, a.green, a.blue], [b.red, b.green, b.blue]).map { x, y in
            zip(distribution(x), distribution(y)).map { abs($0 - $1) }.max()!
        }.max()!
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let folder = URL(fileURLWithPath: args[1])
        var cases = try await JNLRenderDigest.scenarios(writingInputsTo: folder)
        func edgeSource(for asset: FilmAsset) -> FilmEdgeSourceSnapshot {
            let size = FilmEdgePixelSize(width: RenderFixtures.sweepSize.width, height: RenderFixtures.sweepSize.height)
            func hole(_ x: Double, _ y: Double) -> FilmEdgeHole {
                FilmEdgeHole(points: [
                    .init(x: x, y: y), .init(x: x + 0.045, y: y),
                    .init(x: x + 0.045, y: y + 0.12), .init(x: x, y: y + 0.12)
                ], pixelSize: size)
            }
            return FilmEdgeSourceSnapshot(
                assetID: asset.id, fingerprint: "portable-film-edge-v1",
                corners: [
                    .init(x: RenderFixtures.sweepAperture.x, y: RenderFixtures.sweepAperture.y),
                    .init(x: RenderFixtures.sweepAperture.maxX, y: RenderFixtures.sweepAperture.y),
                    .init(x: RenderFixtures.sweepAperture.maxX, y: RenderFixtures.sweepAperture.maxY),
                    .init(x: RenderFixtures.sweepAperture.x, y: RenderFixtures.sweepAperture.maxY)
                ], sourceSize: size,
                matte: FilmEdgeMatte(size: size, holes: [
                    hole(0.01, 0.17), hole(0.945, 0.17), hole(0.01, 0.71), hole(0.945, 0.71)
                ])
            )
        }
        let mountSource = edgeSource(for: cases[0].asset)
        var edges: [String: FilmEdgeSourceSnapshot] = [:]
        for (name, turns, mirrored) in [("film-edge-upright", 0, false), ("film-edge-quarter", 1, false), ("film-edge-mirror", 0, true)] {
            var mounted = cases[0]
            mounted.name = name
            edges[name] = mountSource
            mounted.asset.adjustments.setFilmEdgeChoice(.roll)
            mounted.asset.adjustments.rotationQuarterTurns = turns
            mounted.asset.adjustments.isHorizontallyFlipped = mirrored
            cases.append(mounted)
        }
        var custom = cases.first { $0.name == "sweep-creative" }!
        custom.name = "custom-domain"
        custom.colorLook?.cube.domainMin = .init(red: 0.03, green: 0.02, blue: 0.08)
        custom.colorLook?.cube.domainMax = .init(red: 0.87, green: 0.98, blue: 1.05)
        cases.append(custom)
        cases += variants(cases[0])
        var large = cases[0]
        large.name = "24MP"
        cases.append(large)
        let engine = ImagePipeline(text: BoxCaption())
        var outputs: [(String, RenderTarget)] = [
            ("preview", .preview(longEdge: 900)),
            ("detail", .detail(longEdge: 2560, rect: RenderRect(x: 0.17, y: 0.21, width: 0.58, height: 0.51))),
            ("thumb", .thumbnail())
        ]
        for space in ExportColorSpace.allCases {
            for (label, format, depth) in [
                ("JPEG", ExportFileFormat.jpeg, ExportBitDepth.eight),
                ("TIFF8", .tiff, .eight), ("TIFF16", .tiff, .sixteen)
            ] {
                outputs.append(
                    (
                        "\(label) \(space.rawValue)",
                        .export(ExportRecipe(format: format, bitDepth: depth, colorSpace: space))
                    ))
            }
        }
        let quick = args.contains("--quick")
        if quick { outputs = Array(outputs.prefix(3)) }
        var table = "| Scenario | Output | Dimensions | Mean ΔE00 | p99 | Max bin Δ (pp) | Result |\n"
        table += "|---|---|---|---:|---:|---:|---|\n"
        var failures = 0
        var comparisons = 0
        let names = args.dropFirst(2).filter { $0 != "--quick" }
        for var scenario in cases {
            if !names.isEmpty && !names.contains(where: { scenario.name.hasPrefix($0) }) { continue }
            let asset = scenario.asset
            var targets = outputs
            var request: RenderRequest
            if scenario.name == "24MP" {
                request = try benchmarkFixture()
                scenario.asset.filmAnalysis = request.analysis
                scenario.asset.adjustments = request.adjustments
                targets = [
                    ("preview", .preview(longEdge: 1600)),
                    (
                        "detail",
                        .detail(longEdge: 6000, rect: .init(x: 0.15, y: 0.25, width: 2560.0 / 6000, height: 0.36))
                    ),
                    (
                        "fractional detail",
                        .detail(longEdge: 6000, rect: .init(x: 0.25, y: 0.25, width: 2560.0 / 6000, height: 0.36))
                    ),
                    ("thumb", .thumbnail())
                ]
            } else {
                request = RenderRequest(
                    source: try await engine.decodeFixture(asset), adjustments: asset.adjustments,
                    isConverted: asset.isConverted, analysis: asset.filmAnalysis)
                request.isSlide = asset.isSlide == true
            }
            request.forceAnalysis = scenario.name.hasSuffix("-refresh")
            request.sourceCrop = asset.sourceCrop
            request.flatField = scenario.flatFieldProfile
            request.colorLook = scenario.colorLook?.cube
            request.filmEdgeSource = edges[scenario.name]
            if scenario.name == "virtual-roll" {
                request.rollReference = RollDensityReference(
                    filmBaseLinear: .init(red: 0.85, green: 0.55, blue: 0.35),
                    contributingFrameCount: 3, sourceFlatFieldRevision: nil,
                    rawDecodeRevision: .extendedHighlights)
            }
            // The limits and the sheet count for the film around the picture.
            if edges[scenario.name] != nil {
                request.text = BoxCaption()
                request.frameLines = [.init(text: "Portra 400", isTitle: true)]
                targets += [
                    ("Lanczos", .export(ExportRecipe(format: .tiff, bitDepth: .sixteen, maxLongEdge: 320))),
                    ("sharpen", .export(ExportRecipe(format: .tiff, bitDepth: .sixteen, maxLongEdge: 640,
                                                     sharpening: ExportSharpening(target: .matte, strength: .high)))),
                    ("sheet", .export(ExportRecipe(format: .tiff, bitDepth: .sixteen, maxLongEdge: 500,
                                                   frame: ExportFrame(matte: .charcoal, shape: .portrait))))
                ]
            }
            if scenario.name == "sweep-density-edge" {
                targets.append(
                    ("Lanczos", .export(ExportRecipe(format: .tiff, bitDepth: .sixteen, maxLongEdge: 320))))
                for (target, strength, edge) in [
                    (SharpeningTarget.screen, SharpeningStrength.standard, 320 as Int?),
                    (.glossy, .low, nil), (.matte, .high, 640)
                ] {
                    targets.append(("sharpen \(target.rawValue)", .export(ExportRecipe(
                        format: .tiff, bitDepth: .sixteen, maxLongEdge: edge,
                        sharpening: ExportSharpening(target: target, strength: strength)))))
                }
            }
            if scenario.name == "sweep-density-edge" {
                request.text = BoxCaption()
                request.frameLines = [.init(text: "Portra 400", isTitle: true), .init(text: "Leica M6", isTitle: false)]
                for (shape, matte, edge, space, depth) in [
                    (FrameShape.border, FrameMatte.white, nil as Int?, ExportColorSpace.sRGB, ExportBitDepth.eight),
                    (.portrait, .warmWhite, 640, .displayP3, .sixteen),
                    (.square, .charcoal, 500, .adobeRGB1998, .eight), (.instant, .warmWhite, 420, .sRGB, .sixteen)
                ] {
                    targets.append(("sheet \(shape.rawValue)", .export(ExportRecipe(
                        format: .tiff, bitDepth: depth, colorSpace: space, maxLongEdge: edge,
                        frame: ExportFrame(matte: matte, shape: shape)))))
                }
            }
            for (label, target) in targets {
                request.target = target
                let (reference, histogram, thumbnail) = try await engine.reference(scenario, request)
                let result = try Renderer.render(request)
                func compare(
                    _ label: String, _ reference: CGImage, _ pixels: RenderedPixels,
                    histogram: HistogramData? = nil
                ) throws {
                    if let folder = ProcessInfo.processInfo.environment["JNL_PARITY_DUMP"] {
                        let path = URL(fileURLWithPath: folder).appendingPathComponent(scenario.name + "-" + label)
                        try pixels.data.write(to: path.appendingPathExtension("cpu"))
                        try JNLRenderDigest.rgba16(reference).withUnsafeBytes {
                            try Data($0).write(to: path.appendingPathExtension("ci"))
                        }
                    }
                    let same = reference.width == pixels.width && reference.height == pixels.height
                    let difference =
                        same ? try difference(JNLRenderDigest.rgba16(reference), pixels) : (.infinity, .infinity)
                    let bin = histogram.map { bins($0, result.histogram!) } ?? 0
                    let ok =
                        same && difference.0 <= 1 && difference.1 <= 3 && bin <= 0.01
                        && result.info.missingStep == nil
                    if !ok { failures += 1 }
                    comparisons += 1
                    let size =
                        "\(pixels.width)×\(pixels.height)"
                        + (same ? "" : " vs \(reference.width)×\(reference.height)")
                    let delta = String(format: "%.4f | %.4f", difference.0, difference.1)
                    let row =
                        "| \(scenario.name) | \(label) | \(size) | \(delta) | \(histogram == nil ? "—" : String(format: "%.4f",bin*100)) | \(ok ? "pass" : "FAIL") |"
                    print(row)
                    table += row + "\n"
                }
                try compare(label, reference, result.image, histogram: histogram)
                if let thumbnail {
                    guard let companion = result.thumbnail else { throw RenderError.missingStep("thumbnail") }
                    try compare("preview thumb", thumbnail, companion)
                }
            }
        }
        print("\(comparisons) comparisons, \(failures) failures")
        if args.count == 2 {
            let url = URL(fileURLWithPath: "docs/render-parity.md")
            let header = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "## Measurements")[0]
            try (header + "## Measurements\n\n" + table).write(to: url, atomically: true, encoding: .utf8)
        }
        if failures > 0 || comparisons == 0 { exit(1) }
    }
}
