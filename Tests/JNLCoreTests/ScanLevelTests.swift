import Foundation
import Testing
@testable import JNLCore

/// Turning the whole scan first, then cutting the frame and the crop from it.
struct ScanLevelTests {
    private let levels = [
        ScanLevel(aspect: 1.5, degrees: 4.2), ScanLevel(aspect: 1.5, degrees: -11, vertical: 0.3, horizontal: -0.2),
        ScanLevel(aspect: 0.7, degrees: 30), ScanLevel(aspect: 1, vertical: -0.5)
    ]

    private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

    private func corners(_ r: NormalizedRect) -> [NormalizedPoint] {
        [(r.x, r.y), (r.maxX, r.y), (r.maxX, r.maxY), (r.x, r.maxY)].map { NormalizedPoint(x: $0.0, y: $0.1) }
    }

    @Test func photosFromOlderLibrariesKeepTheirOrder() throws {
        let old = try JSONDecoder().decode(FilmAdjustments.self, from: JSONEncoder().encode(FilmAdjustments(straightenDegrees: 3)))
        #expect(old.geometryOrder == nil && old.scanLevel(aspect: 1.5) == nil)
        #expect(FilmAdjustments(geometryOrder: .scanFirst).scanLevel(aspect: 1.5) == nil, "a level scan has nothing to turn")
        let new = FilmAdjustments(straightenDegrees: 3, geometryOrder: .scanFirst)
        #expect(new.scanLevel(aspect: 1.5) == ScanLevel(aspect: 1.5, degrees: 3))
    }

    @Test func everyPointFindsItsWayBack() {
        for level in levels {
            let canvas = ScanCanvas(level)
            for x in stride(from: 0.0, through: 1, by: 0.25) {
                for y in stride(from: 0.0, through: 1, by: 0.25) {
                    let there = canvas.point(forScanPoint: NormalizedPoint(x: x, y: y))
                    let back = canvas.scanPoint(for: there)
                    #expect(close(back.x, x) && close(back.y, y))
                    #expect(there.x > -1e-9 && there.x < 1 + 1e-9 && there.y > -1e-9 && there.y < 1 + 1e-9, "all of it has room")
                }
            }
            let outline = canvas.outline
            #expect(close(outline.map(\.x).min()!, 0) && close(outline.map(\.x).max()!, 1))
            #expect(close(outline.map(\.y).min()!, 0) && close(outline.map(\.y).max()!, 1))
        }
    }

    @Test func aFrameShrinksWhereTheScanEndsAndGrowsBack() {
        let frame = NormalizedRect(x: 0.03, y: 0.04, width: 0.94, height: 0.92)
        for level in levels {
            let canvas = ScanCanvas(level)
            let placed = ScanCanvas.place(frame, from: nil, on: level)
            #expect(canvas.contains(placed))
            let before = level.aspect * frame.width / frame.height
            let after = level.aspect * canvas.scaleX * placed.width / (canvas.scaleY * placed.height)
            #expect(close(before, after, 1e-6), "it keeps its shape")
        }
        // The frame that was drawn is kept, so nothing is lost on the way back.
        var analysis = FilmAnalysis.fallback
        analysis.setManualAperture(frame)
        #expect(analysis.frame(on: levels[0]).width < frame.width && analysis.frame(on: nil) == analysis.manualAperture)
        // A small one has room at any angle.
        let small = NormalizedRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        let turned = ScanCanvas.place(small, from: nil, on: levels[0]), canvas = ScanCanvas(levels[0])
        #expect(close(turned.width * canvas.scaleX, 0.4) && close(turned.height * canvas.scaleY, 0.4))
    }

    @Test func aDraggedSideStopsAtTheTiltedEdgeAndTheOthersStay() {
        let canvas = ScanCanvas(levels[0])
        let start = NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3)
        // Only the left side.
        let left = canvas.dragged(start, to: NormalizedRect(x: -0.2, y: 0.3, width: 0.8, height: 0.3))
        #expect(canvas.contains(left) && left.x < 0.1 && close(left.maxX, 0.6) && close(left.y, 0.3) && close(left.height, 0.3))
        // A corner goes on along the edge instead of sticking to it.
        let corner = canvas.dragged(start, to: NormalizedRect(x: 0.3, y: 0.3, width: 0.69, height: 0.5))
        #expect(canvas.contains(corner) && close(corner.x, 0.3) && close(corner.y, 0.3))
        #expect(corner.maxX > 0.9 || corner.maxY > 0.75, "\(corner)")
        let inside = NormalizedRect(x: 0.2, y: 0.3, width: 0.4, height: 0.4)
        #expect(canvas.dragged(start, to: inside) == inside)
    }

    @Test func theCropStaysOnItsPartOfThePhoto() {
        var analysis = FilmAnalysis.fallback
        analysis.setManualAperture(NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        for (turns, flipped) in [(0, false), (1, false), (2, true), (3, true)] {
            var level = FilmAdjustments(preserveSprockets: false, geometryOrder: .scanFirst)
            level.rotationQuarterTurns = turns
            level.isHorizontallyFlipped = flipped
            var turned = level
            turned.straightenDegrees = 6
            let old = ScanFraming(level, analysis: analysis, aspect: 1.5)
            // The frame itself is found again and turns out larger.
            var found = analysis
            found.setManualAperture(NormalizedRect(x: 0.15, y: 0.18, width: 0.7, height: 0.65), on: turned.scanLevel(aspect: 1.5))
            let new = ScanFraming(turned, analysis: found, aspect: 1.5)
            let crop = FrameCrop(aspect: .free, rect: NormalizedRect(x: 0.3, y: 0.25, width: 0.4, height: 0.5))
            let moved = crop.following(from: old, to: new, quarterTurns: turns, horizontallyFlipped: flipped)
            func middle(_ crop: FrameCrop, _ framing: ScanFraming) -> NormalizedPoint {
                let r = crop.rect.unoriented(quarterTurns: turns, horizontallyFlipped: flipped).verticallyFlipped(), a = framing.aperture
                let p = NormalizedPoint(x: a.x + (r.x + r.width / 2) * a.width, y: a.y + (r.y + r.height / 2) * a.height)
                return framing.canvas?.scanPoint(for: p) ?? p
            }
            let before = middle(crop, old), after = middle(moved, new)
            #expect(close(before.x, after.x) && close(before.y, after.y), "\(turns) \(flipped)")
            func size(_ crop: FrameCrop, _ framing: ScanFraming) -> (width: Double, height: Double) {
                let r = crop.rect.unoriented(quarterTurns: turns, horizontallyFlipped: flipped)
                let whole = framing.size(of: framing.aperture, width: 1500, height: 1000)
                return (whole.width * r.width, whole.height * r.height)
            }
            #expect(close(size(crop, old).width, size(moved, new).width, 1e-6))
            #expect(close(size(crop, old).height, size(moved, new).height, 1e-6))
            // From side to side stays from side to side.
            let wide = FrameCrop(aspect: .free, rect: NormalizedRect(x: 0, y: 0.2, width: 1, height: 0.5))
                .following(from: old, to: new, quarterTurns: turns, horizontallyFlipped: flipped)
            #expect(wide.rect.x == 0 && wide.rect.width == 1 && wide.rect.height < 0.55)
            #expect(crop.following(from: old, to: old, quarterTurns: turns, horizontallyFlipped: flipped) == crop)
        }
    }

    @Test func aFixedShapeStaysThatShape() {
        var adjustments = FilmAdjustments(preserveSprockets: false, geometryOrder: .scanFirst)
        let old = ScanFraming(adjustments, analysis: nil, aspect: 1.5)
        adjustments.straightenDegrees = 9
        let new = ScanFraming(adjustments, analysis: nil, aspect: 1.5)
        let frame = new.aspect(of: new.aperture)
        for rect in [NormalizedRect(x: 0.05, y: 0.1, width: 0.5, height: 0.75), NormalizedRect(x: 0.1, y: 0, width: 2 / 3.0, height: 1)] {
            let crop = FrameCrop(aspect: .square, rect: rect).following(from: old, to: new, quarterTurns: 0, horizontallyFlipped: false)
            #expect(close(crop.rect.width * frame, crop.rect.height, 1e-6), "\(crop.rect)")
            #expect(crop.rect.x >= 0 && crop.rect.maxX <= 1 + 1e-9 && crop.rect.y >= 0 && crop.rect.maxY <= 1 + 1e-9)
        }
    }

    @Test func aPointOnScreenLeadsToTheScanAndBack() {
        for level in levels {
            let viewport = ScanCanvas.place(NormalizedRect(x: 0.2, y: 0.25, width: 0.5, height: 0.5), from: nil, on: level)
            for turns in 0..<4 {
                let mapper = PreviewCoordinateMapper(sourceViewport: viewport, quarterTurns: turns, horizontallyFlipped: turns > 1,
                                                     displayAspect: 1.2, level: level)
                for point in corners(NormalizedRect(x: 0.2, y: 0.3, width: 0.5, height: 0.6)) {
                    let source = mapper.sourcePoint(forDisplayPoint: point)
                    let back = mapper.displayPoint(forSourcePoint: source)
                    #expect(close(back.x, point.x, 1e-7) && close(back.y, point.y, 1e-7))
                }
                let radii = NormalizedPoint(x: 0.1, y: 0.15), center = NormalizedPoint(x: 0.45, y: 0.5)
                let shown = mapper.displayRadii(forSourceRadii: radii, at: center)
                let back = mapper.sourceRadii(forDisplayRadii: shown, at: center)
                #expect(close(back.x, 0.1, 1e-7) && close(back.y, 0.15, 1e-7))
            }
        }
    }

    @Test func theAreaOfATiltedFrame() {
        var analysis = FilmAnalysis.fallback
        analysis.setManualAperture(NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        let adjustments = FilmAdjustments(straightenDegrees: 8, geometryOrder: .scanFirst)
        let framing = ScanFraming(adjustments, analysis: analysis, aspect: 1.5)
        let outer = framing.scanArea(inside: false), inner = framing.scanArea(inside: true)
        #expect(corners(inner).allSatisfy(framing.showsPoint))
        #expect(!corners(outer).contains(where: framing.showsPoint))
        #expect(inner.width > 0.4 && outer.width < 0.75 && framing.showsPoint(framing.scanCenter))
    }
}
