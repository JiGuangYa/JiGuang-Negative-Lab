import Foundation
import Testing
@testable import JNLCore

private extension EdgeScan {
    func measure(format: FilmEdgeFormat? = nil, slide: Bool = false, inside: Bool = true,
                 frame: NormalizedRect? = nil) throws -> FilmEdgeDetector.SourceMeasurement {
        try FilmEdgeDetector.measureSource(
            rgba: rgba, width: width, height: height, aperture: frame ?? aperture, assetID: UUID(),
            fingerprint: gate.rawValue, isSlide: slide,
            format: format ?? (gate.sizes.holes == 0 ? .unperforated120 : .perforated35), isInsideRoll: inside
        )
    }
}

@Suite(.serialized)
struct MeasuredFilmEdgeTests {
    @Test func measuredScans() throws {
        for gate in [EdgeScan.Gate.half, .halfThree, .full, .panorama, .wide, .maskedPanorama,
                     .square, .sixFourFive, .sixSeven, .sixNine, .sixTwelve, .sixSeventeen] {
            for turned in [false, true] {
                let scan = EdgeScan(gate, long: turned ? 1025 : 1024, turned: turned,
                                    exposure: turned ? 0.30 : 1, defect: .label)
                let measurement = try scan.measure()
                let edge = measurement.snapshot, frame = scan.aperture
                #expect(measurement.reliable && !edge.frameContourWasFallback)
                #expect(edge.matte?.holes.count ?? 0 == gate.sizes.holes * 2)
                #expect(edge.isValid && edge.isWithinStorageBudget)
                let expected = [(frame.x, frame.y), (frame.maxX, frame.y), (frame.maxX, frame.maxY), (frame.x, frame.maxY)]
                let error = zip(edge.corners, expected).map { point, target in
                    max(abs(point.x - target.0) * Double(scan.width), abs(point.y - target.1) * Double(scan.height))
                }.max()!
                print("Edge \(gate) \(scan.width)×\(scan.height) max error \(error) px, \(edge.matte?.holes.count ?? 0) holes")
                #expect(error <= 1.1)
                #expect((edge.filmBounds != nil) == (gate.sizes.holes == 0))
                let restored = try JSONDecoder().decode(FilmEdgeSourceSnapshot.self, from: JSONEncoder().encode(edge))
                #expect(restored.identity == edge.identity)
                let picture = FilmEdgePixelSize(width: Int((frame.width * Double(scan.width)).rounded()),
                                                height: Int((frame.height * Double(scan.height)).rounded()))
                let mount = try #require(FilmEdgeMount(restored, picture: picture))
                #expect(mount.canvas == edge.sourceSize)
                #expect(abs(Double(mount.pictureX) - frame.x * Double(scan.width)) < 1)
                #expect(abs(Double(mount.pictureY) - (1 - frame.maxY) * Double(scan.height)) < 1)
                #expect(mount.holes.count == gate.sizes.holes * 2)
                if gate.sizes.holes == 0 { #expect(mount.paper().allSatisfy { $0 == 0 }) }
                for hole in mount.holes {
                    let short = min(hole.width * Double(scan.width), hole.height * Double(scan.height))
                    let dimensions = gate.sizes.scan
                    let radius = Int(0.95 * Double(turned ? 1025 : 1024) / max(dimensions.0, dimensions.1))
                    #expect(abs(short - Double(radius * 2)) < 1.1)
                }
                let square = try #require(FilmEdgeMount(restored, picture: .init(width: 500, height: 500)))
                #expect(square.pictureX >= 0 && square.pictureY >= 0)
            }
        }
    }

    @Test func apertureAndHoleRulesIndependentOfResolution() throws {
        for kind in [EdgeScan.Gate.half, .panorama, .square, .sixSeven] {
            #expect(throws: FilmEdgeDetector.SourceFailure.insufficientResolution) {
                try EdgeScan(kind, long: 1023).measure()
            }
        }
        for defect in [EdgeScan.Defect.missingRow, .missingBoth, .clippedRow] {
            #expect(throws: FilmEdgeDetector.SourceFailure.noWholeHolesOnBothSides) {
                try EdgeScan(.full, defect: defect).measure()
            }
        }
        for kind in [EdgeScan.Gate.half, .full, .panorama] {
            for turned in [false, true] {
                let scan = EdgeScan(kind, turned: turned, defect: .missingBoth)
                #expect(throws: FilmEdgeDetector.SourceFailure.self) { try scan.measure(format: .unperforated120) }
            }
        }
        let unperforated = EdgeScan(.square)
        #expect(throws: FilmEdgeDetector.SourceFailure.noWholeHolesOnBothSides) {
            try unperforated.measure(format: .perforated35)
        }
        #expect(throws: FilmEdgeDetector.SourceFailure.slide) { try unperforated.measure(slide: true) }
        #expect(throws: FilmEdgeDetector.SourceFailure.outsideRoll) { try unperforated.measure(inside: false) }
        #expect(throws: FilmEdgeDetector.SourceFailure.noBelievableAperture) {
            try unperforated.measure(frame: .wholeFrame)
        }
    }

    /// Keep the same 6×17 negative at the centre and vary the holder
    /// independently. There must be enough pixels in all three places.
    @Test func independentResolutionAndClearFilmFloors() throws {
        func read(short: Int, gate: Int, left: Int, estimate: Int? = nil) throws -> FilmEdgeDetector.SourceMeasurement {
            let width = 1024, x0 = (width - gate * 3) / 2, y0 = (short - gate) / 2
            var pixels = [SIMD4<Float>](repeating: .zero, count: width * short)
            for y in (y0 - 13)..<(y0 + gate + 13) {
                for x in (x0 - left)..<(x0 + gate * 3 + 13) {
                    let inside = (x0..<x0 + gate * 3).contains(x) && (y0..<y0 + gate).contains(y)
                    pixels[y * width + x] = inside ? SIMD4(0.15 + Float(x) / 3000, 0.1, 0.04, 1) : SIMD4(0.68, 0.36, 0.14, 1)
                }
            }
            let frame = NormalizedRect(x: Double(x0) / 1024, y: Double(short - y0 - gate) / Double(short),
                                       width: Double(gate * 3) / 1024, height: Double(estimate ?? gate) / Double(short))
            return try pixels.withUnsafeBytes {
                try FilmEdgeDetector.measureSource(buffer: $0.bindMemory(to: Float.self), width: width, height: short,
                    aperture: frame, assetID: UUID(), fingerprint: "floor", isSlide: false, format: .unperforated120)
            }
        }
        #expect(throws: FilmEdgeDetector.SourceFailure.insufficientResolution) { try read(short: 319, gate: 256, left: 8) }
        #expect(throws: FilmEdgeDetector.SourceFailure.insufficientResolution) { try read(short: 320, gate: 255, left: 8) }
        #expect(throws: FilmEdgeDetector.SourceFailure.insufficientResolution) { try read(short: 320, gate: 255, left: 8, estimate: 257) }
        #expect(throws: FilmEdgeDetector.SourceFailure.noClearFilm) { try read(short: 320, gate: 256, left: 7) }
        for extra in 0...1 {
            let edge = try read(short: 320 + extra, gate: 256 + extra, left: 8 + extra).snapshot
            let bounds = try #require(edge.filmBounds)
            #expect(abs((edge.corners[0].x - bounds.x) * 1024 - Double(8 + extra)) < 0.01)
        }
    }

    @Test func neutralFilmNeedsBothVisibleOuterEdges() throws {
        #expect(throws: FilmEdgeDetector.SourceFailure.noClearFilm) { try EdgeScan(.square, defect: .neutral).measure() }
        let edge = try EdgeScan(.square, defect: .rails).measure().snapshot
        let bounds = try #require(edge.filmBounds)
        #expect(abs(bounds.y * 1024 - 5) < 0.01 && edge.matte == nil)
    }

    @Test func aBlueSkyInAnOrangeMatIsNotAColourNegative() throws {
        let scan = EdgeScan(.square)
        var rgba = scan.rgba
        // Same shape, contrast, orange margins and spatial variance. A
        // passive negative cannot transmit more blue than its clear base.
        for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i] < 0.7 {
            rgba[i + 2] = 0.45
        }
        #expect(throws: FilmEdgeDetector.SourceFailure.noClearFilm) {
            try FilmEdgeDetector.measureSource(rgba: rgba, width: scan.width, height: scan.height, aperture: scan.aperture,
                assetID: UUID(), fingerprint: "positive", format: .unperforated120)
        }
    }

    @Test func estimatedApertureIsOnlyTheStartingPoint() throws {
        let scan = EdgeScan(.sixSeven, turned: true)
        var frame = scan.aperture
        frame.x += 0.006
        frame.y -= 0.004
        let measured = try scan.measure(frame: frame)
        let corner = try #require(measured.snapshot.corners.first)
        #expect(abs(corner.x - scan.aperture.x) * Double(scan.width) < 0.01)
        #expect(abs(corner.y - scan.aperture.y) * Double(scan.height) < 0.01)
        #expect((measured.frameErrorPixels ?? 0) > 4)
    }

    @Test func oldFullFrameStillAllowsAnExplicitCornerFallback() throws {
        let scan = EdgeScan(.full, long: 3000, defect: .weak)
        let measured = try scan.measure()
        #expect(!measured.reliable && measured.snapshot.frameContourWasFallback)
        #expect(measured.snapshot.frameContour == nil && measured.snapshot.filmBounds == nil)
        #expect(measured.snapshot.matte?.holes.count == 16)
        let data = try JSONEncoder().encode(measured.snapshot)
        #expect(!String(decoding: data, as: UTF8.self).contains("filmBounds"))
        let restored = try JSONDecoder().decode(FilmEdgeSourceSnapshot.self, from: data)
        #expect(restored.identity == measured.snapshot.identity)
        #expect(FilmEdgeMount(restored, picture: .init(width: 640, height: 420))?.holes.count == 16)
    }

    @Test func refusesUnmeasuredOrContaminatedSides() throws {
        for defect in [EdgeScan.Defect.ordinary, .box, .clipped, .weak, .holder, .tight] {
            for turned in [false, true] {
                let scan = EdgeScan(.sixSeven, turned: turned, defect: defect)
                #expect(throws: FilmEdgeDetector.SourceFailure.self) { try scan.measure() }
            }
        }
        for defect in [EdgeScan.Defect.clipped, .holder, .weak, .tight] {
            #expect(throws: FilmEdgeDetector.SourceFailure.self) { try EdgeScan(.panorama, defect: defect).measure() }
        }
        let scan = EdgeScan(.square)
        var wrong = scan.aperture
        wrong.x += 0.08
        #expect(throws: FilmEdgeDetector.SourceFailure.noBelievableAperture) { try scan.measure(frame: wrong) }
    }

    @Test func formatEvidenceIsRequiredAndOnlyTheMeasuredBoundsAreMounted() throws {
        let scan = EdgeScan(.sixNine, defect: .outerHolder)
        let edge = try scan.measure().snapshot
        let frame = try #require(edge.filmBounds)
        #expect(abs(frame.x * Double(scan.width) - 4) <= 1)
        #expect(abs(frame.y * Double(scan.height) - 4) <= 1)
        let size = FilmEdgePixelSize(width: 840, height: 560)
        let normal = try #require(FilmEdgeMount(edge, picture: size))
        let rotated = try #require(FilmEdgeMount(edge, picture: .init(width: 560, height: 840),
                                                  orientation: .init(quarterTurns: 1, horizontallyMirrored: true)))
        #expect(normal.canvas.width == rotated.canvas.height && normal.canvas.height == rotated.canvas.width)
        #expect(normal.pictureX == rotated.pictureY || normal.pictureX == rotated.canvas.height - rotated.pictureY - 840)
        var invalid = edge
        invalid.filmBounds = nil
        #expect(FilmEdgeMount(invalid, picture: size) == nil)
        invalid = edge
        invalid.frameContourWasFallback = true
        #expect(FilmEdgeMount(invalid, picture: size) == nil)
        invalid = edge
        invalid.filmBounds = .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        #expect(FilmEdgeMount(invalid, picture: size) == nil)
    }
}
