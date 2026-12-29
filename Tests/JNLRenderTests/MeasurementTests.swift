import Foundation
import JNLCore
import Testing

@testable import JNLRender

@Suite struct MeasurementTests {
    @Test func fieldAndRevision() throws {
        let width = 160
        let height = 96
        var pixels = [Pixel]()
        for y in 0..<height {
            let gain: Float = 0.5 - 0.1 * Float(y) / Float(height)
            pixels += [Pixel](repeating: Pixel(gain, gain, gain, 1), count: width)
        }
        let image = try LinearImage(width: width, height: height, pixels: pixels)
        var r = RenderRequest(source: image, adjustments: .neutral, analysis: testAnalysis())
        let field = try Renderer.makeFlatFieldProfile(r, filename: "blank.pfm")
        try Renderer.validateFlatFieldProfile(field, for: [r])
        r.flatField = field
        let scan = try Scan(r)
        #expect(scan.field?.revision == field.renderRevision)
        #expect(abs(scan.read(80, 0).x - scan.read(80, 95).x) < 0.01)
        r.sourceCrop = .init(x: 0.2, y: 0, width: 0.5, height: 0.25)
        let cropped = try Scan(r)
        #expect(cropped.height == 24)
        #expect(cropped.read(30, 0) == scan.read(62, 0))
        r.nativePixelWidth = 300
        #expect(throws: RenderError.incompatibleFlatField) { try Scan(r) }
    }

    @Test func patchMeasurementsAndReanalysis() throws {
        var r = RenderRequest(source: try testScan(192, 128), adjustments: .neutral, analysis: testAnalysis())
        let samples = try Renderer.sampleLinearPatches(r, at: [.init(x: 0.3, y: 0.3), .init(x: 0.7, y: 0.7)])
        #expect(samples.samples[0].green > samples.samples[1].green)
        let wb = try Renderer.sampleNeutralWhiteBalance(r, at: .center, sampleRadius: 0.025)
        #expect(wb.gains.red > 1 && wb.gains.blue < 1)
        #expect(throws: RenderError.outsideAperture) {
            try Renderer.sampleNeutralWhiteBalance(r, at: .init(x: 0.01, y: 0.01))
        }
        let ref = try Renderer.sampleDensityReference(r, at: .center)
        #expect(abs(ref.linearRGB.red - 0.44828) < 0.001)
        r.adjustments.healSpots = [
            HealSpot(points: [.center], radius: 0.12, source: .init(x: 0.2, y: 0.2), mode: .clone)
        ]
        #expect(try Renderer.sampleDensityReference(r, at: .center).linearRGB == ref.linearRGB)
        let corrected = try Renderer.sampleNeutralWhiteBalance(r, at: .center)
        #expect(corrected.sampledColor != wb.sampledColor)
        r.analysis?.setManualAperture(.init(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        r.forceAnalysis = true
        let fresh = try Renderer.analyze(r)
        #expect(fresh.manualAperture == r.analysis?.manualAperture)
        #expect(fresh.analyzedAt != r.analysis?.analyzedAt)
        r.adjustments.healSpots = nil
        #expect(try Renderer.analyze(r).densityStatistics == fresh.densityStatistics)
    }

    @Test func theScanMapAnswersLikeAPatch() throws {
        var r = RenderRequest(source: try testScan(192, 128), adjustments: .neutral, analysis: testAnalysis())
        for longEdge in [96, 768] {
            let map = try Renderer.scanMap(r, longEdge: longEdge)
            #expect(map.width == min(192, longEdge) && map.height == min(128, longEdge * 2 / 3))
            for point in [NormalizedPoint(x: 0.3, y: 0.3), .init(x: 0.7, y: 0.7), .init(x: 0.5, y: 0.2)] {
                let patch = try Renderer.sampleDensityReference(r, at: point).linearRGB
                let light = try #require(map.light(at: point))
                #expect(abs(light.red - patch.red) < 0.02)
                #expect(abs(light.green - patch.green) < 0.02)
            }
        }
        // A frame of a strip has its own corners.
        let whole = try Renderer.scanMap(r, longEdge: 768)
        r.sourceCrop = .init(x: 0.5, y: 0, width: 0.5, height: 0.5)
        let frame = try Renderer.scanMap(r, longEdge: 768)
        let inside = try #require(frame.light(at: .init(x: 0.5, y: 0.5)))
        let outside = try #require(whole.light(at: .init(x: 0.75, y: 0.25)))
        #expect(frame.width == 96 && abs(inside.green - outside.green) < 0.01)
    }

    @Test func repairsAtCorners() throws {
        let r = RenderRequest(source: try testScan(), adjustments: .neutral)
        let spot = HealSpot(points: [.init(x: 0, y: 1)], radius: 0.1, source: .init(x: 1, y: 0), mode: .clone)
        let scan = try Scan(r)
        let tiles = try Repairs(scan, r, spots: [spot])
        #expect(abs(tiles.read(0, 63).x - scan.read(95, 0).x) < 0.001)
        #expect(tiles.read(70, 50) == truncateHalf(scan.read(70, 50)))
        _ = try Renderer.suggestHealSource(r, spot: HealSpot(points: [.center], radius: 0.06))
    }

    @Test func dustPlanes() throws {
        let w = 128
        let h = 100
        let pixels = [Pixel](repeating: Pixel(0.3, 0.3, 0.3, 1), count: w * h)
        var plane = (0..<(w * h)).map { Float(0.84) + Float($0 % 17) * 0.0003 }
        for y in 28...31 { for x in 65...68 { plane[y * w + x] = 0.15 } }
        let scan = try LinearImage(width: w, height: h, pixels: pixels, infrared: plane)
        let r = RenderRequest(source: scan)
        let dust = try Renderer.detectDust(r)
        #expect(dust.channel == .infrared)
        #expect(dust.spots.first?.anchor.y ?? 0 > 0.6)
        let visible = try Renderer.detectDust(
            RenderRequest(source: LinearImage(width: w, height: h, pixels: pixels)))
        #expect(visible.channel == .visible)
    }
}

extension MeasurementTests {
    @Test func blankLightboxPadding() throws {
        // Red increases by half an EV from left to right. The outer
        // columns must extrapolate before converting to linear gains.
        let grid: [Int16] = [0, 0, 0, 4096, 0, 0, 0, 0, 0, 4096, 0, 0]
        var request = RenderRequest(source: try testScan(8, 8))
        let profile = FlatFieldProfile(
            sourceFilename: "blank", sourcePixelWidth: 8, sourcePixelHeight: 8,
            gridWidth: 2, gridHeight: 2, log2GainData: grid.withUnsafeBytes { Data($0) },
            diagnostics: .init(
                centerReference: .init(red: 0.5, green: 0.5, blue: 0.5),
                maximumCompensationEV: 0.5, residualTextureEV: 0, validPixelFraction: 1, clippedPixelFraction: 0))
        request.flatField = profile
        let field = try #require(try Scan(request).field)
        #expect(abs(field.gain(0, 0).x - (0.625 + 0.375 / sqrt(2))) < 1e-5)
        #expect(abs(field.gain(7, 7).x - (0.625 * sqrt(2) + 0.375 * 2)) < 1e-5)
        request.flatField?.log2GainData[0] = 1
        #expect(throws: RenderError.invalidFlatField) { try Renderer.render(request) }
    }

    @Test func exposureFitUsedForFreshAndCachedDensities() throws {
        func settings(_ gain: Double) -> DensityScanSession {
            DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, apertureFNumber: 8, isoSpeed: 100)
        }
        let borders = [0.4, 0.6, 0.8].map { gain -> FilmAnalysis in
            var analysis = testAnalysis()
            analysis.rawDecodeRevision = .extendedHighlights
            analysis.densityStatistics?.rawDecodeRevision = .extendedHighlights
            analysis.densityStatistics?.scanSession = settings(gain)
            analysis.densityStatistics?.filmBaseSource = .filmBorder
            analysis.densityStatistics?.filmBaseLinear = RGBValue(red: gain, green: gain * 0.7, blue: gain * 0.4)
            return analysis
        }
        let settings = settings(0.7)
        let ref = try #require(RollDensityReference.make(from: borders, flatFieldRevision: nil, scanSession: settings))
        // Vary both axes. A flat strip of clear colour down one
        // side is a verified border and must win over the roll.
        let pixels = try testScan(160, 96).pixels.map { pixel in
            Pixel(pixel.x * 0.06, pixel.y * 0.06, pixel.z * 0.06, 1)
        }
        var request = RenderRequest(source: try LinearImage(width: 160, height: 96, pixels: pixels), target: .thumbnail())
        request.scanSession = settings
        request.rollReference = ref
        let measured = try Renderer.analyze(request)
        #expect(measured.densityStatistics?.filmBaseSource == .frameHighlight)
        #expect(measured.densityStatistics?.rollBaseRevision == DensityStatistics.currentRollBaseRevision)
        #expect(measured.densityStatistics?.maximumDensityBaseLinear == ref.filmBaseLinear)
        #expect(Renderer.canReuse(measured, adjustments: request.adjustments, revision: nil, reference: ref))
        var legacy = measured
        legacy.densityStatistics?.rollBaseRevision = nil
        legacy.densityStatistics?.maximumDensityBaseLinear = nil
        #expect(Renderer.canReuse(legacy, adjustments: request.adjustments, revision: nil, reference: ref))
        request.scanSession?.isoSpeed = nil
        #expect(try Renderer.analyze(request).densityStatistics?.maximumDensityBaseLinear == nil)
    }

    @Test func rollRefreshAndRemoval() throws {
        var r = RenderRequest(source: try testScan(160, 96), adjustments: .neutral, target: .thumbnail())
        let initial = try Renderer.analyze(r)
        #expect(initial.densityStatistics?.filmBaseSource == .frameHighlight)
        r.analysis = initial
        let base = RGBValue(red: 0.92, green: 0.76, blue: 0.69)
        r.rollReference = .init(filmBaseLinear: base, contributingFrameCount: 2, sourceFlatFieldRevision: nil)
        let linked = try #require(try Renderer.render(r).info.analysis)
        #expect(linked.densityStatistics?.maximumDensityBaseLinear == base)
        r.analysis = linked
        #expect(try Renderer.render(r).info.analysis?.analyzedAt == linked.analyzedAt)
        r.rollReference = nil
        #expect(try Renderer.render(r).info.analysis?.densityStatistics == initial.densityStatistics)
        r.rollReference = .init(filmBaseLinear: base, contributingFrameCount: 2, sourceFlatFieldRevision: UUID())
        #expect(try Renderer.render(r).info.analysis?.densityStatistics == initial.densityStatistics)
        r.analysis = initial
        r.forceAnalysis = true
        #expect(try Renderer.render(r).info.analysis?.analyzedAt != initial.analyzedAt)
    }

    @Test func wholeStripAndLegacyRawCoordinates() throws {
        var r = RenderRequest(source: try testScan(320, 96))
        r.sourceCrop = .init(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        r.adjustments.rotationQuarterTurns = 1
        r.healInput = .raw(lensCorrection: false, preview: true)
        r.rawOrientationFlag = 6
        let strip = try Renderer.analyzeFilmStrip(r, previewLongEdge: 160, analysisLongEdge: 320)
        #expect(strip.image.width == 160 && strip.image.height == 48)
        #expect(strip.rawCoordinates == .sensorRotated180)
        r.rawSourceOrientation = .sensor
        #expect(try r.filmStripCoordinates() == .sensor)
        r.healInput = .scan
        #expect(try r.filmStripCoordinates() == nil)
    }
}

extension MeasurementTests {
    @Test func whiteBalanceUsesWholePixels() throws {
        // At 12.5 ± 2 pixels, only columns 11...13 are fully inside.
        var pixels = [Pixel](repeating: Pixel(0.08, 0.06, 0.04, 1), count: 25 * 25)
        for y in 11...13 {
            for x in 11...13 { pixels[y * 25 + x] = Pixel(0.4, 0.3, 0.2, 1) }
        }
        let r = RenderRequest(
            source: try LinearImage(width: 25, height: 25, pixels: pixels),
            adjustments: .neutral, analysis: testAnalysis())
        let wb = try Renderer.sampleNeutralWhiteBalance(r, at: .center, sampleRadius: 0.08)
        #expect(abs(wb.sampledColor.red - 94.0 / 255) < 1e-6)
        #expect(wb.gains.red == wb.gains.blue)
        #expect(throws: RenderError.invalidSample) {
            try Renderer.sampleNeutralWhiteBalance(r, at: .init(x: 0.48, y: 0.48), sampleRadius: 0.022)
        }
    }
}

extension MeasurementTests {
    @Test func visibleScratchCanBeRepairedOnlyAfterConfirmation() throws {
        let w = 160, h = 128
        var pixels = [Pixel](repeating: Pixel(0.6, 0.45, 0.28, 1), count: w * h)
        for y in 0..<h { pixels[y * w + 60] = Pixel(0.3, 0.225, 0.14, 1) }
        let request = RenderRequest(source: try LinearImage(width: w, height: h, pixels: pixels))
        let result = try Renderer.detectDust(request)
        #expect(result.channel == .visible)
        let line = try #require(result.spots.first { $0.points.count > 1 })
        #expect(line.needsReview && !line.isEnabled && line.source != line.anchor)
    }
}
