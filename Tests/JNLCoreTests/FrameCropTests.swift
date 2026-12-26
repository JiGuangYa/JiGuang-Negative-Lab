import Foundation
import JNLCore
import Testing

@Suite("JNLCore frame crop")
struct FrameCropTests {
    private func close(_ lhs: Double, _ rhs: Double, _ tolerance: Double = 1e-9) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private func inside(_ rect: NormalizedRect) -> Bool {
        rect.x >= -1e-12 && rect.y >= -1e-12 && rect.maxX <= 1 + 1e-12 && rect.maxY <= 1 + 1e-12
    }

    @Test("Presets resolve to pixel aspects for both orientations")
    func presetAspects() {
        #expect(close(CropAspectPreset.ratio3x2.pixelAspect(frameAspect: 1.5, orientation: .landscape)!, 1.5))
        #expect(close(CropAspectPreset.ratio3x2.pixelAspect(frameAspect: 1.5, orientation: .portrait)!, 2.0 / 3.0))
        #expect(close(CropAspectPreset.ratio6x7.pixelAspect(frameAspect: 1, orientation: .portrait)!, 6.0 / 7.0))
        #expect(close(CropAspectPreset.ratio16x9.pixelAspect(frameAspect: 1, orientation: .landscape)!, 16.0 / 9.0))
        #expect(close(CropAspectPreset.square.pixelAspect(frameAspect: 0.8, orientation: .portrait)!, 1))
        // "Original" is the frame's own proportion in its own orientation.
        #expect(close(CropAspectPreset.original.pixelAspect(frameAspect: 0.75, orientation: .portrait)!, 0.75))
        #expect(close(CropAspectPreset.original.pixelAspect(frameAspect: 0.75, orientation: .landscape)!, 4.0 / 3.0))
        #expect(CropAspectPreset.free.pixelAspect(frameAspect: 1.5, orientation: .landscape) == nil)
        #expect(CropOrientation.matching(aspect: 1.5) == .landscape)
        #expect(CropOrientation.matching(aspect: 0.6) == .portrait)
        #expect(Set(CropAspectPreset.allCases.compactMap(\.ratioLabel)) == ["3:2", "4:3", "5:4", "1:1", "16:9", "7:6", "A", "6×4.5", "6×7", "6×9", "6×12", "6×17", "XPan", "56:24"])
    }

    @Test func filmFormatsKeepLegacyCropsAndDecodeInOlderReaders() throws {
        let data = Data(#"{"aspect":"ratio6x7","orientation":"landscape","rect":{"x":0.1,"y":0.2,"width":0.7,"height":0.6}}"#.utf8)
        let legacy = try JSONDecoder().decode(FrameCrop.self, from: data)
        #expect(legacy.preset == .ratio6x7 && legacy.format == nil)
        #expect(legacy.rect == NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6))
        #expect(close(legacy.resolvedRect(frameAspect: 1).width, 0.7))
        #expect(CropAspectPreset.nearestFilm(to: 56 / 69.5) == .film67)
        #expect(CropAspectPreset.nearestFilm(to: 1) == nil)
        #expect(close(CropAspectPreset.film67.longToShort!, 69.5 / 56))
        #expect(close(CropAspectPreset.paperA.longToShort!, sqrt(2)))
        for format in CropAspectPreset.allCases.filter(\.usesFormatField) {
            let crop = legacy.changing(aspect: format, frameAspect: 1.5)
            #expect(close(crop.rect.width * 1.5 / crop.rect.height, format.longToShort!))
            let encoded = try JSONEncoder().encode(crop)
            var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(object["aspect"] as? String == "free")
            #expect(try JSONDecoder().decode(FrameCrop.self, from: encoded) == crop)
            object.removeValue(forKey: "format")
            let old = try JSONDecoder().decode(FrameCrop.self, from: JSONSerialization.data(withJSONObject: object))
            #expect(old.preset == .free && old.rect == crop.rect)
            #expect(crop.changing(aspect: .square, frameAspect: 1.5).format == nil)
        }
    }

    @Test("The maximal crop is as large as the ratio allows and centered")
    func maximalCrop() {
        let same = FrameCrop.maximal(aspect: .ratio3x2, orientation: .landscape, frameAspect: 1.5)
        #expect(close(same.rect.width, 1) && close(same.rect.height, 1))
        #expect(!same.isEffective(frameAspect: 1.5))

        let square = FrameCrop.maximal(aspect: .square, orientation: .landscape, frameAspect: 1.5)
        #expect(close(square.rect.width, 2.0 / 3.0) && close(square.rect.height, 1))
        #expect(close(square.rect.x, 1.0 / 6.0) && close(square.rect.y, 0))
        // 1:1 in pixels: normalized width × frame aspect equals height.
        #expect(close(square.rect.width * 1.5, square.rect.height))
        #expect(square.isEffective(frameAspect: 1.5))

        let portrait = FrameCrop.maximal(aspect: .ratio5x4, orientation: .portrait, frameAspect: 1.5)
        let pixelAspect = portrait.rect.width * 1.5 / portrait.rect.height
        #expect(close(pixelAspect, 0.8, 1e-9))
        #expect(inside(portrait.rect))
    }

    @Test("Rendering fits any stored rect to the exact ratio inside the picture")
    func resolvedRect() {
        let crop = FrameCrop(
            aspect: .ratio4x3,
            orientation: .landscape,
            rect: NormalizedRect(x: 0.7, y: -0.2, width: 0.6, height: 0.9)
        )
        for frameAspect in [1.5, 1.0, 0.66, 2.4] {
            let rect = crop.resolvedRect(frameAspect: frameAspect)
            #expect(inside(rect))
            #expect(close(rect.width * frameAspect / rect.height, 4.0 / 3.0, 1e-9))
        }
        let free = FrameCrop(rect: NormalizedRect(x: 0.2, y: 0.1, width: 0.001, height: 2))
        let freeRect = free.resolvedRect(frameAspect: 1.5)
        #expect(close(freeRect.width, FrameCrop.minimumExtent) && close(freeRect.height, 1))
        #expect(inside(freeRect))
        let nonFinite = FrameCrop(rect: NormalizedRect(x: .nan, y: .infinity, width: .nan, height: 0.5))
        #expect(inside(nonFinite.rect))

        // A square on an uncut 30:1 strip is narrower than the handle-size
        // floor; it must still be a square inside the picture.
        let square = FrameCrop(aspect: .square, rect: NormalizedRect(x: 0.4, y: 0, width: 0.2, height: 1))
        for frameAspect in [30.0, 1.0 / 30.0] {
            let rect = square.resolvedRect(frameAspect: frameAspect)
            #expect(inside(rect))
            #expect(close(rect.width * frameAspect / rect.height, 1, 1e-9))
        }
    }

    @Test("Locked corner drags keep the ratio and the opposite corner")
    func lockedCornerDrag() {
        let frameAspect = 1.5
        let crop = FrameCrop.maximal(aspect: .ratio5x4, orientation: .landscape, frameAspect: frameAspect)
        let start = crop.rect
        let dragged = crop.resizing(
            from: start,
            handle: .topLeft,
            to: NormalizedPoint(x: start.x + 0.2, y: start.y + 0.05),
            frameAspect: frameAspect
        )
        #expect(close(dragged.rect.maxX, start.maxX) && close(dragged.rect.maxY, start.maxY))
        #expect(close(dragged.rect.width * frameAspect / dragged.rect.height, 1.25, 1e-9))
        #expect(dragged.rect.width < start.width)

        // Dragging far outside stops at the picture edge.
        let small = FrameCrop(aspect: .ratio5x4, orientation: .landscape, rect: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.24))
        let grown = small.resizing(
            from: small.rect,
            handle: .bottomRight,
            to: NormalizedPoint(x: 3, y: 3),
            frameAspect: frameAspect
        )
        #expect(inside(grown.rect))
        #expect(close(grown.rect.x, 0.4) && close(grown.rect.y, 0.4))
        #expect(close(grown.rect.width * frameAspect / grown.rect.height, 1.25, 1e-9))

        // Crossing over the anchor collapses to the minimum, never inverts.
        let crossed = small.resizing(
            from: small.rect,
            handle: .bottomRight,
            to: NormalizedPoint(x: 0, y: 0),
            frameAspect: frameAspect
        )
        #expect(crossed.rect.width > 0 && crossed.rect.height >= FrameCrop.minimumExtent - 1e-12)
        #expect(close(crossed.rect.x, 0.4) && close(crossed.rect.y, 0.4))
    }

    @Test("Locked edge drags keep the opposite edge and the center line")
    func lockedEdgeDrag() {
        let frameAspect = 1.5
        let crop = FrameCrop(aspect: .square, orientation: .landscape, rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.2, height: 0.3))
        let dragged = crop.resizing(
            from: crop.rect,
            handle: .right,
            to: NormalizedPoint(x: 0.6, y: 0.9),
            frameAspect: frameAspect
        )
        #expect(close(dragged.rect.x, 0.3))
        #expect(close(dragged.rect.y + dragged.rect.height / 2, 0.45))
        #expect(close(dragged.rect.width * frameAspect, dragged.rect.height, 1e-9))
        #expect(inside(dragged.rect))

        let top = crop.resizing(
            from: crop.rect,
            handle: .top,
            to: NormalizedPoint(x: 0, y: -1),
            frameAspect: frameAspect
        )
        #expect(close(top.rect.maxY, 0.6))
        #expect(close(top.rect.x + top.rect.width / 2, 0.4))
        #expect(inside(top.rect))
    }

    @Test("Free drags move one edge and respect the minimum size")
    func freeDrag() {
        let crop = FrameCrop(rect: NormalizedRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
        let moved = crop.resizing(from: crop.rect, handle: .left, to: NormalizedPoint(x: 0.1, y: 0.9), frameAspect: 1.5)
        #expect(close(moved.rect.x, 0.1) && close(moved.rect.maxX, 0.7))
        #expect(close(moved.rect.y, 0.2) && close(moved.rect.height, 0.5))
        let collapsed = crop.resizing(from: crop.rect, handle: .bottomRight, to: NormalizedPoint(x: 0, y: 0), frameAspect: 1.5)
        #expect(close(collapsed.rect.width, FrameCrop.minimumExtent) && close(collapsed.rect.height, FrameCrop.minimumExtent))
    }

    @Test("Moving stays inside the picture")
    func moving() {
        let crop = FrameCrop(rect: NormalizedRect(x: 0.2, y: 0.2, width: 0.5, height: 0.4))
        let moved = crop.moved(dx: 0.9, dy: -0.9)
        #expect(close(moved.rect.x, 0.5) && close(moved.rect.y, 0))
        #expect(close(moved.rect.width, 0.5) && close(moved.rect.height, 0.4))
    }

    @Test("Changing preset or orientation keeps the crop large and near its center")
    func changingPreset() {
        let frameAspect = 1.5
        var crop = FrameCrop(rect: NormalizedRect(x: 0.5, y: 0.1, width: 0.4, height: 0.3))
        crop = crop.changing(aspect: .square, frameAspect: frameAspect)
        #expect(close(crop.rect.height, 1) && close(crop.rect.width, 2.0 / 3.0))
        #expect(close(crop.rect.maxX, 1)) // pushed against the right edge
        crop = crop.changing(aspect: .ratio3x2, orientation: .portrait, frameAspect: frameAspect)
        #expect(close(crop.rect.width * frameAspect / crop.rect.height, 2.0 / 3.0, 1e-9))
        #expect(crop.orientation == .portrait)
        #expect(inside(crop.rect))
    }

    @Test("Quarter turns and flips carry the crop with the content")
    func reorientation() {
        let crop = FrameCrop(aspect: .ratio3x2, orientation: .landscape, rect: NormalizedRect(x: 0.1, y: 0.2, width: 0.5, height: 0.3))
        let turned = crop.reoriented(fromQuarterTurns: 0, flipped: false, toQuarterTurns: 1, flipped: false)
        // Clockwise on screen: the left edge becomes the top edge.
        #expect(close(turned.rect.x, 1 - 0.5) && close(turned.rect.y, 0.1))
        #expect(close(turned.rect.width, 0.3) && close(turned.rect.height, 0.5))
        #expect(turned.orientation == .portrait)

        var round = crop
        for turn in 0..<4 {
            round = round.reoriented(fromQuarterTurns: turn, flipped: false, toQuarterTurns: turn + 1, flipped: false)
        }
        #expect(close(round.rect.x, crop.rect.x) && close(round.rect.y, crop.rect.y))
        #expect(round.orientation == crop.orientation)

        let flipped = crop.reoriented(fromQuarterTurns: 0, flipped: false, toQuarterTurns: 0, flipped: true)
        #expect(close(flipped.rect.x, 1 - 0.6) && close(flipped.rect.y, 0.2))
        #expect(flipped.orientation == .landscape)
    }

    @Test("Crop is per-frame: presets and virtual frames drop it, paste is opt-in")
    func cropIsPerFrame() {
        let crop = FrameCrop.maximal(aspect: .square, orientation: .landscape, frameAspect: 1.5)
        var adjustments = FilmAdjustments()
        adjustments.crop = crop
        #expect(adjustments.reusablePresetAdjustments.crop == nil)
        #expect(adjustments.adjustmentsForVirtualFrame.crop == nil)
        #expect(FilmAdjustments().applyingPreset(adjustments).crop == nil)
        var cropped = FilmAdjustments()
        cropped.crop = crop
        #expect(cropped.applyingPreset(FilmAdjustments.neutral).crop == crop)

        let target = FilmAdjustments()
        #expect(target.pasting(adjustments, groups: .standard).crop == nil)
        #expect(target.pasting(adjustments, groups: .crop).crop == crop)
        #expect(!AdjustmentSyncGroups.standard.contains(.crop))
        #expect(AdjustmentSyncGroups.all.contains(.crop))
        #expect(AdjustmentSyncGroups.orderedGroups.contains(.crop))

        // A crop pasted from a rotated frame lands on the same content of an
        // unrotated one.
        var rotatedSource = adjustments
        rotatedSource.rotationQuarterTurns = 1
        let pasted = target.pasting(rotatedSource, groups: .crop)
        let expected = crop.reoriented(fromQuarterTurns: 1, flipped: false, toQuarterTurns: 0, flipped: false)
        #expect(pasted.crop == expected)

        // Pasting only orientation turns the destination's own crop with it.
        var destination = FilmAdjustments()
        destination.crop = crop
        let reoriented = destination.pasting(rotatedSource, groups: .orientation)
        #expect(reoriented.rotationQuarterTurns == 1)
        #expect(reoriented.crop == crop.reoriented(fromQuarterTurns: 0, flipped: false, toQuarterTurns: 1, flipped: false))
    }

    @Test("Effective crop ignores a crop that keeps the whole picture")
    func effectiveCrop() {
        var adjustments = FilmAdjustments()
        #expect(adjustments.effectiveCrop(frameAspect: 1.5) == nil)
        adjustments.crop = FrameCrop(aspect: .original, orientation: .landscape)
        #expect(adjustments.effectiveCrop(frameAspect: 1.5) == nil)
        adjustments.crop = FrameCrop.maximal(aspect: .square, orientation: .landscape, frameAspect: 1.5)
        let rect = adjustments.effectiveCrop(frameAspect: 1.5)
        #expect(rect != nil)
        #expect(close(rect!.width * 1.5, rect!.height, 1e-9))
    }

    @Test("Legacy adjustments decode without crop or heal spots and new ones round trip")
    func codable() throws {
        let legacy = try JSONEncoder().encode(FilmAdjustments())
        var object = try #require(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object.removeValue(forKey: "crop")
        object.removeValue(forKey: "healSpots")
        let decoded = try JSONDecoder().decode(
            FilmAdjustments.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(decoded.crop == nil && decoded.healSpots == nil)

        var adjustments = FilmAdjustments()
        adjustments.crop = FrameCrop.maximal(aspect: .ratio6x7, orientation: .portrait, frameAspect: 1.2)
        adjustments.healSpots = [HealSpot(points: [NormalizedPoint(x: 0.3, y: 0.4)], source: NormalizedPoint(x: 0.35, y: 0.4))]
        let restored = try JSONDecoder().decode(FilmAdjustments.self, from: JSONEncoder().encode(adjustments))
        #expect(restored == adjustments)
    }

    @Test("The preview mapper composes the crop after straightening and keystone")
    func mapperWithCrop() {
        let crop = NormalizedRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)
        for turns in 0..<4 {
            for flipped in [false, true] {
                let plain = PreviewCoordinateMapper(
                    sourceViewport: NormalizedRect(x: 0.05, y: 0.1, width: 0.9, height: 0.8),
                    quarterTurns: turns,
                    horizontallyFlipped: flipped,
                    straightenDegrees: 3.5,
                    displayAspect: 1.4,
                    keystoneVertical: 0.2
                )
                let cropped = PreviewCoordinateMapper(
                    sourceViewport: NormalizedRect(x: 0.05, y: 0.1, width: 0.9, height: 0.8),
                    quarterTurns: turns,
                    horizontallyFlipped: flipped,
                    straightenDegrees: 3.5,
                    displayAspect: 1.4,
                    keystoneVertical: 0.2,
                    crop: crop
                )
                let source = NormalizedPoint(x: 0.45, y: 0.55)
                let frame = plain.displayPoint(forSourcePoint: source)
                let display = cropped.displayPoint(forSourcePoint: source)
                #expect(close(display.x, (frame.x - crop.x) / crop.width, 1e-9))
                #expect(close(display.y, (frame.y - crop.y) / crop.height, 1e-9))
                let back = cropped.sourcePoint(forDisplayPoint: display)
                #expect(close(back.x, source.x, 1e-7) && close(back.y, source.y, 1e-7))

                let radii = NormalizedPoint(x: 0.03, y: 0.05)
                let plainRadii = plain.displayRadii(forSourceRadii: radii, at: source)
                let croppedRadii = cropped.displayRadii(forSourceRadii: radii, at: source)
                #expect(close(croppedRadii.x, plainRadii.x / crop.width, 1e-9))
                #expect(close(croppedRadii.y, plainRadii.y / crop.height, 1e-9))
                let restored = cropped.sourceRadii(forDisplayRadii: croppedRadii, at: source)
                #expect(close(restored.x, radii.x, 1e-9) && close(restored.y, radii.y, 1e-9))

                // The unclamped inverse agrees with the clamped one inside.
                let unclamped = cropped.unclampedSourcePoint(forDisplayPoint: display)
                #expect(close(unclamped.x, source.x, 1e-7) && close(unclamped.y, source.y, 1e-7))
            }
        }
        #expect(close(PreviewCoordinateMapper.frameAspect(renderedAspect: 1, crop: crop), 1.2))
        #expect(PreviewCoordinateMapper(crop: NormalizedRect(x: 0, y: 0, width: 1, height: 1)).crop == nil)
    }

    @Test("Heal-spot radii are round in pixels on any frame shape")
    func roundSpotRadii() {
        for viewport in [NormalizedRect(x: 0, y: 0, width: 1, height: 1), NormalizedRect(x: 0.1, y: 0.2, width: 0.7, height: 0.5)] {
            for turns in 0..<4 {
                // A 3000 × 2000 source; the display aspect follows viewport and turn.
                let orientedWidth = turns % 2 == 0 ? 3000 * viewport.width : 2000 * viewport.height
                let orientedHeight = turns % 2 == 0 ? 2000 * viewport.height : 3000 * viewport.width
                let mapper = PreviewCoordinateMapper(
                    sourceViewport: viewport,
                    quarterTurns: turns,
                    displayAspect: orientedWidth / orientedHeight
                )
                #expect(close(mapper.sourceAspect, 1.5, 1e-9))
                let radii = mapper.sourceRadii(forShortSideFraction: 0.01)
                #expect(close(radii.x * 3000, 20, 1e-6) && close(radii.y * 2000, 20, 1e-6))
                let display = mapper.displayRadii(forSourceRadii: radii)
                #expect(close(display.x * orientedWidth, display.y * orientedHeight, 1e-6))
                #expect(close(mapper.shortSideFraction(forDisplayRadius: display.x), 0.01, 1e-6))
            }
        }
    }
}
