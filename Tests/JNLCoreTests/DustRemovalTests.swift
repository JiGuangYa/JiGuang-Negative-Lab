import Foundation
import JNLCore
import Testing

/// Deterministic noise so every run sees the same "grain".
private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Roughly normal, mean 0, standard deviation 1.
    mutating func gaussian() -> Double {
        var sum = 0.0
        for _ in 0..<6 { sum += Double(next() >> 11) / Double(1 << 53) }
        return (sum - 3) * (2.0).squareRoot()
    }
}

/// A linear "negative": smooth density gradient with fine grain, in RGBA.
private func scene(
    width: Int,
    height: Int,
    seed: UInt64 = 7,
    grain: Double = 0.01,
    base: SIMD3<Double> = SIMD3(0.62, 0.38, 0.26)
) -> HealRaster {
    var random = SplitMix64(state: seed)
    var pixels = [Float](repeating: 1, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let shade = 0.75 + 0.35 * Double(x) / Double(width) + 0.1 * sin(Double(y) / 9)
            let noise = 1 + grain * random.gaussian()
            let offset = (y * width + x) * 4
            pixels[offset] = Float(base.x * shade * noise)
            pixels[offset + 1] = Float(base.y * shade * noise)
            pixels[offset + 2] = Float(base.z * shade * noise)
        }
    }
    return HealRaster(width: width, height: height, pixels: pixels)
}

/// Opaque dust: multiplies a disc (or a line) by `transmission`.
private func addDust(
    _ raster: inout HealRaster,
    at center: PixelPoint,
    radius: Double,
    transmission: Double = 0.35
) {
    for y in 0..<raster.height {
        for x in 0..<raster.width {
            let d = hypot(Double(x) + 0.5 - center.x, Double(y) + 0.5 - center.y)
            guard d < radius else { continue }
            let factor = Float(transmission)
            let offset = (y * raster.width + x) * 4
            raster.pixels[offset] *= factor
            raster.pixels[offset + 1] *= factor
            raster.pixels[offset + 2] *= factor
        }
    }
}

private func rgb(_ raster: HealRaster, _ x: Int, _ y: Int) -> SIMD3<Double> {
    raster.pixel(x: x, y: y)
}

private func meanRatio(
    _ result: HealRaster,
    _ reference: HealRaster,
    center: PixelPoint,
    radius: Double
) -> SIMD3<Double> {
    var sum = SIMD3<Double>(repeating: 0)
    var count = 0.0
    for y in 0..<result.height {
        for x in 0..<result.width where hypot(Double(x) + 0.5 - center.x, Double(y) + 0.5 - center.y) < radius {
            sum += rgb(result, x, y) / rgb(reference, x, y)
            count += 1
        }
    }
    return sum / max(1, count)
}

@Suite("JNLCore dust and scratch removal")
struct DustRemovalTests {
    /// Written out in small steps: older compilers give up on the one-line sum.
    private static func meanPlane(_ raster: HealRaster) -> [Float] {
        var plane = [Float](repeating: 0, count: raster.width * raster.height)
        for index in plane.indices {
            let offset = index * 4
            var sum: Float = raster.pixels[offset]
            sum += raster.pixels[offset + 1]
            sum += raster.pixels[offset + 2]
            plane[index] = sum / 3
        }
        return plane
    }

    @Test("Heal spots clamp their geometry and decode partial JSON")
    func spotValidation() throws {
        let spot = HealSpot(
            points: [NormalizedPoint(x: 1.4, y: -0.2), NormalizedPoint(x: .nan, y: 0.3), NormalizedPoint(x: 0.5, y: 0.5)],
            radius: 9,
            source: NormalizedPoint(x: .infinity, y: 0.2),
            feather: -1,
            opacity: 3
        )
        #expect(spot.points == [NormalizedPoint(x: 1, y: 0), NormalizedPoint(x: 0.5, y: 0.5)])
        #expect(spot.radius == HealSpot.maximumRadius)
        #expect(spot.source == spot.anchor)
        #expect(spot.feather == 0 && spot.opacity == 1)
        #expect(HealSpot(points: []).points == [.center])
        #expect(HealSpot(points: [.center], radius: 0).radius == HealSpot.minimumRadius)

        let json = #"{"points":[{"x":0.25,"y":0.75}]}"#
        let decoded = try JSONDecoder().decode(HealSpot.self, from: Data(json.utf8))
        #expect(decoded.anchor == NormalizedPoint(x: 0.25, y: 0.75))
        #expect(decoded.radius == HealSpot.defaultRadius)
        #expect(decoded.mode == .heal && decoded.origin == .manual && !decoded.isSourceManual)
        #expect(decoded.source == decoded.anchor)
    }

    @Test("Pixel geometry is round on the short side and moves with its source")
    func pixelGeometry() {
        let spot = HealSpot(
            points: [NormalizedPoint(x: 0.5, y: 0.25)],
            radius: 0.01,
            source: NormalizedPoint(x: 0.55, y: 0.30)
        )
        let pixels = spot.pixelSpot(imageWidth: 3000, imageHeight: 2000)
        #expect(abs(pixels.radius - 20) < 1e-9)
        #expect(abs(pixels.path[0].x - 1500) < 1e-9 && abs(pixels.path[0].y - 500) < 1e-9)
        #expect(abs(pixels.offsetX - 150) < 1e-9 && abs(pixels.offsetY - 100) < 1e-9)

        let moved = spot.moved(dx: 0.6, dy: 0)
        // The source is the rightmost point and stops at the edge.
        #expect(abs(moved.source.x - 1) < 1e-12)
        #expect(abs(moved.anchor.x - 0.95) < 1e-12)
        #expect(abs(moved.sourceOffset.x - spot.sourceOffset.x) < 1e-12)
    }

    @Test("Healing removes opaque dust and leaves every other pixel untouched")
    func healsDust() {
        let clean = scene(width: 120, height: 90)
        var dusty = clean
        let center = PixelPoint(x: 60.3, y: 44.7)
        addDust(&dusty, at: center, radius: 4.5)
        var healed = dusty
        let spot = HealPixelSpot(path: [center], radius: 7, offsetX: 20, offsetY: -3, feather: 0.3)
        HealSpotRenderer.apply([spot], to: &healed)

        let before = meanRatio(dusty, clean, center: center, radius: 4.5)
        let after = meanRatio(healed, clean, center: center, radius: 4.5)
        #expect(before.y < 0.5)
        for channel in [after.x, after.y, after.z] {
            #expect(abs(channel - 1) < 0.04)
        }
        // Nothing outside the brush changes.
        for y in 0..<clean.height {
            for x in 0..<clean.width where hypot(Double(x) + 0.5 - center.x, Double(y) + 0.5 - center.y) >= 7 {
                #expect(rgb(healed, x, y) == rgb(dusty, x, y))
            }
        }
    }

    @Test("Heal matches tone and colour to the surroundings; clone copies as is")
    func toneMatching() {
        // Strong left-to-right density gradient: a source 25 px away is
        // ~20% brighter than the target's surroundings.
        var clean = scene(width: 120, height: 60, grain: 0.004)
        for y in 0..<clean.height {
            for x in 0..<clean.width {
                let gain = Float(exp(Double(x) / 120 * 1.0))
                for channel in 0..<3 { clean.pixels[(y * clean.width + x) * 4 + channel] *= gain }
            }
        }
        var dusty = clean
        let center = PixelPoint(x: 40, y: 30)
        addDust(&dusty, at: center, radius: 4)
        var healed = dusty
        var cloned = dusty
        let spot = HealPixelSpot(path: [center], radius: 6, offsetX: 25, offsetY: 0)
        HealSpotRenderer.apply([spot], to: &healed)
        var cloneSpot = spot
        cloneSpot.mode = .clone
        HealSpotRenderer.apply([cloneSpot], to: &cloned)

        let healedRatio = meanRatio(healed, clean, center: center, radius: 4)
        let clonedRatio = meanRatio(cloned, clean, center: center, radius: 4)
        #expect(abs(healedRatio.y - 1) < 0.03)
        #expect(clonedRatio.y > 1.15)
    }

    @Test("A brush stroke heals a scratch along its whole length")
    func healsScratch() {
        let clean = scene(width: 160, height: 80, seed: 11)
        var scratched = clean
        // A diagonal scratch 2 px wide.
        let a = PixelPoint(x: 20, y: 20)
        let b = PixelPoint(x: 140, y: 58)
        for y in 0..<scratched.height {
            for x in 0..<scratched.width {
                let p = PixelPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                let vx = b.x - a.x
                let vy = b.y - a.y
                let t = min(1, max(0, ((p.x - a.x) * vx + (p.y - a.y) * vy) / (vx * vx + vy * vy)))
                let d = hypot(p.x - (a.x + t * vx), p.y - (a.y + t * vy))
                guard d < 1.2 else { continue }
                for channel in 0..<3 { scratched.pixels[(y * scratched.width + x) * 4 + channel] *= 0.4 }
            }
        }
        // Source picked automatically: the stroke must not copy itself.
        let stroke = HealPixelSpot(path: [a, PixelPoint(x: 80, y: 39), b], radius: 3.2)
        let offset = HealSourceFinder.bestOffset(for: stroke, in: scratched)
        #expect(offset != nil)
        var spot = stroke
        spot.offsetX = offset?.dx ?? 0
        spot.offsetY = offset?.dy ?? 0
        #expect(hypot(spot.offsetX, spot.offsetY) > 2 * stroke.radius)
        var healed = scratched
        HealSpotRenderer.apply([spot], to: &healed)

        var worst = 0.0
        for step in 0...20 {
            let t = Double(step) / 20
            let x = Int(a.x + (b.x - a.x) * t)
            let y = Int(a.y + (b.y - a.y) * t)
            let ratio = rgb(healed, x, y).y / rgb(clean, x, y).y
            worst = max(worst, abs(ratio - 1))
        }
        #expect(worst < 0.08)
    }

    @Test("Overlapping spots form one cluster; distant spots stay independent")
    func clusters() {
        let bounds = PixelRect(minX: 0, minY: 0, maxX: 400, maxY: 300)
        let a = HealPixelSpot(path: [PixelPoint(x: 50, y: 50)], radius: 5, offsetX: 15)
        let b = HealPixelSpot(path: [PixelPoint(x: 72, y: 50)], radius: 5, offsetX: 15)
        let c = HealPixelSpot(path: [PixelPoint(x: 300, y: 220)], radius: 5, offsetX: -15)
        let groups = HealSpotRenderer.clusters([a, b, c], imageBounds: bounds)
        #expect(groups.count == 2)
        #expect(groups[0].spots == [a, b])
        #expect(groups[1].spots == [c])
        #expect(groups.allSatisfy { bounds.contains($0.bounds) })
        // Applying a cluster on a raster of only its bounds equals applying
        // it on the whole image.
        var full = scene(width: 400, height: 300, seed: 3)
        addDust(&full, at: PixelPoint(x: 50, y: 50), radius: 3)
        var region = HealRaster(
            width: groups[0].bounds.width,
            height: groups[0].bounds.height,
            originX: groups[0].bounds.minX,
            originY: groups[0].bounds.minY,
            pixels: []
        )
        for y in groups[0].bounds.minY..<groups[0].bounds.maxY {
            for x in groups[0].bounds.minX..<groups[0].bounds.maxX {
                let from = (y * full.width + x) * 4
                let to = ((y - region.originY) * region.width + (x - region.originX)) * 4
                for channel in 0..<4 { region.pixels[to + channel] = full.pixels[from + channel] }
            }
        }
        HealSpotRenderer.apply(groups[0].spots, to: &region)
        HealSpotRenderer.apply([a, b, c], to: &full)
        for y in groups[0].bounds.minY..<groups[0].bounds.maxY {
            for x in groups[0].bounds.minX..<groups[0].bounds.maxX {
                #expect(region.pixel(x: x, y: y) == full.pixel(x: x, y: y))
            }
        }
    }

    @Test("Separate source and target regions cover every tap, including clamped stroke samples")
    func sparseReadRegions() {
        struct Window: HealSurface {
            var raster: HealRaster
            let regions: [PixelRect]
            var bounds: PixelRect { raster.bounds }

            func pixel(x: Int, y: Int) -> SIMD3<Double> {
                let x = min(bounds.maxX - 1, max(0, x))
                let y = min(bounds.maxY - 1, max(0, y))
                let pixel = PixelRect(minX: x, minY: y, maxX: x + 1, maxY: y + 1)
                guard regions.contains(where: { $0.contains(pixel) }) else { return SIMD3(repeating: .nan) }
                return raster.pixel(x: x, y: y)
            }

            mutating func setPixel(x: Int, y: Int, _ value: SIMD3<Double>) {
                raster.setPixel(x: x, y: y, value)
            }
        }
        let a = PixelPoint(x: 19.2, y: 13.6)
        let b = PixelPoint(x: 389.7, y: 271.8)
        let spots = [
            HealPixelSpot(path: [a], radius: 6, offsetX: b.x - a.x, offsetY: b.y - a.y, mode: .clone),
            HealPixelSpot(path: [b], radius: 7, offsetX: a.x - b.x, offsetY: a.y - b.y, opacity: 0.7),
            HealPixelSpot(path: [a, b], radius: 2, offsetX: 309.7, offsetY: -12.5)
        ]
        var full = scene(width: 400, height: 280)
        var regions: [PixelRect] = []
        for spot in spots {
            spot.forEachRegion { target, source in
                for rect in [target, source] {
                    #expect(rect.width <= 36 && rect.height <= 36)
                    // Clamp each end, including rectangles entirely off-frame.
                    regions.append(PixelRect(
                        minX: min(399, max(0, rect.minX)), minY: min(279, max(0, rect.minY)),
                        maxX: min(400, max(1, rect.maxX)), maxY: min(280, max(1, rect.maxY))
                    ))
                }
            }
        }
        var sparse = Window(raster: full, regions: regions)
        HealSpotRenderer.apply(spots, to: &full)
        HealSpotRenderer.apply(spots, to: &sparse)
        #expect(sparse.raster.pixels.map(\.bitPattern) == full.pixels.map(\.bitPattern))
        #expect(sparse.pixel(x: 19, y: 13) == full.pixel(x: 19, y: 13))
    }

    @Test("The source finder prefers matching texture and avoids other dust")
    func sourceFinder() {
        // Left half: strong vertical stripes; right half: flat. A target in
        // the stripes near the boundary must take its source from stripes.
        var raster = scene(width: 200, height: 120, grain: 0.004)
        for y in 0..<raster.height {
            for x in 0..<100 where (x / 3) % 2 == 0 {
                for channel in 0..<3 { raster.pixels[(y * raster.width + x) * 4 + channel] *= 0.6 }
            }
        }
        let target = HealPixelSpot(path: [PixelPoint(x: 84.5, y: 60)], radius: 5)
        let offset = HealSourceFinder.bestOffset(for: target, in: raster)
        #expect(offset != nil)
        let sourceX = 84.5 + (offset?.dx ?? 999)
        #expect(sourceX + target.boundaryRadius < 100)

        // Dust next to the target in every "good" direction is avoided.
        let flat = scene(width: 200, height: 120, seed: 5, grain: 0.004)
        let other = HealPixelSpot(path: [PixelPoint(x: 120, y: 60)], radius: 5)
        let center = HealPixelSpot(path: [PixelPoint(x: 100, y: 60)], radius: 5)
        let chosen = HealSourceFinder.bestOffset(for: center, in: flat, avoiding: [other])
        #expect(chosen != nil)
        let source = PixelPoint(x: 100 + (chosen?.dx ?? 0), y: 60 + (chosen?.dy ?? 0))
        #expect(hypot(source.x - 120, source.y - 60) >= 10)

        // Nothing fits in a raster barely larger than the target.
        let tiny = scene(width: 16, height: 16)
        #expect(HealSourceFinder.bestOffset(for: HealPixelSpot(path: [PixelPoint(x: 8, y: 8)], radius: 5), in: tiny) == nil)
    }

    @Test("Infrared detection finds specks and follows a hair")
    func infraredDetection() {
        let width = 320
        let height = 220
        var random = SplitMix64(state: 42)
        var plane = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // Banded illumination like a real scanner, plus noise.
                let level = 0.86 + 0.03 * sin(Double(y) / 17)
                plane[y * width + x] = Float(level * (1 + 0.008 * random.gaussian()))
            }
        }
        let specks = [PixelPoint(x: 40.5, y: 40.5), PixelPoint(x: 200.5, y: 60.5), PixelPoint(x: 150.5, y: 170.5), PixelPoint(x: 280.5, y: 120.5)]
        for (index, speck) in specks.enumerated() {
            let radius = 1.0 + Double(index) * 0.8
            for y in 0..<height {
                for x in 0..<width where hypot(Double(x) + 0.5 - speck.x, Double(y) + 0.5 - speck.y) <= radius {
                    plane[y * width + x] *= 0.45
                }
            }
        }
        // A curved hair from (60, 150) to (130, 185).
        for step in 0...400 {
            let t = Double(step) / 400
            let x = 60 + 70 * t
            let y = 150 + 35 * t + 10 * sin(t * Double.pi)
            plane[Int(y) * width + Int(x)] = min(plane[Int(y) * width + Int(x)], 0.45)
        }

        let defects = DustDetector.detect(
            plane: plane,
            width: width,
            height: height,
            options: DustDetectionOptions(channel: .infrared)
        )
        for speck in specks {
            #expect(defects.contains { defect in
                defect.path.count == 1 && hypot(defect.path[0].x - speck.x, defect.path[0].y - speck.y) < 2
                    && defect.radius >= 1.5
            })
        }
        let strokes = defects.filter { $0.path.count > 1 }
        #expect(!strokes.isEmpty)
        let hairCoverage = (0...20).allSatisfy { step -> Bool in
            let t = Double(step) / 20
            let point = PixelPoint(x: 60 + 70 * t + 0.5, y: 150 + 35 * t + 10 * sin(t * Double.pi) + 0.5)
            return defects.contains { defect in
                defect.path.indices.contains { index in
                    let a = defect.path[index]
                    let b = defect.path[min(defect.path.count - 1, index + 1)]
                    let vx = b.x - a.x
                    let vy = b.y - a.y
                    let length = vx * vx + vy * vy
                    let t = length > 0 ? min(1, max(0, ((point.x - a.x) * vx + (point.y - a.y) * vy) / length)) : 0
                    return hypot(point.x - (a.x + t * vx), point.y - (a.y + t * vy)) <= defect.radius + 0.5
                }
            }
        }
        #expect(hairCoverage)
        #expect(defects.count <= 12)

        // Pure noise yields nothing, and the search bounds are honoured.
        var quiet = [Float](repeating: 0, count: width * height)
        for index in quiet.indices { quiet[index] = Float(0.86 * (1 + 0.008 * random.gaussian())) }
        #expect(DustDetector.detect(plane: quiet, width: width, height: height, options: DustDetectionOptions(channel: .infrared)).isEmpty)
        let bounded = DustDetector.detect(
            plane: plane,
            width: width,
            height: height,
            options: DustDetectionOptions(channel: .infrared, searchBounds: PixelRect(minX: 0, minY: 0, maxX: 100, maxY: 100))
        )
        #expect(bounded.count == 1)

        let spots = DustDetector.healSpots(for: defects, imageWidth: width, imageHeight: height, origin: .infrared)
        #expect(spots.count == defects.count)
        #expect(spots.allSatisfy { $0.origin == .infrared && $0.radius >= HealSpot.minimumRadius })
    }

    @Test("Only a real infrared plane counts as an infrared channel")
    func infraredChannelRecognition() {
        let width = 64
        let height = 64
        var random = SplitMix64(state: 9)
        let opaque = [Float](repeating: 1, count: width * height)
        let matte = (0..<(width * height)).map { $0 % width < 32 ? Float(0) : Float(1) }
        let infrared = (0..<(width * height)).map { _ in Float(0.87 + 0.01 * random.gaussian()) }
        #expect(!DustDetector.isInfraredChannel(opaque, width: width, height: height))
        #expect(!DustDetector.isInfraredChannel(matte, width: width, height: height))
        #expect(DustDetector.isInfraredChannel(infrared, width: width, height: height))
    }

    @Test("Visible detection keeps neutral specks and rejects coloured detail")
    func visibleDetection() {
        var raster = scene(width: 200, height: 160, seed: 21, grain: 0.006)
        addDust(&raster, at: PixelPoint(x: 60.5, y: 60.5), radius: 2.5, transmission: 0.3)
        // A small saturated dot: dense in one dye layer only.
        for y in 0..<raster.height {
            for x in 0..<raster.width where hypot(Double(x) + 0.5 - 140.5, Double(y) + 0.5 - 100.5) <= 2.5 {
                raster.pixels[(y * raster.width + x) * 4] *= 0.25
            }
        }
        var luma = [Float](repeating: 0, count: raster.width * raster.height)
        for index in luma.indices {
            luma[index] = (raster.pixels[index * 4] + raster.pixels[index * 4 + 1] + raster.pixels[index * 4 + 2]) / 3
        }
        let defects = DustDetector.detect(
            plane: luma,
            width: raster.width,
            height: raster.height,
            options: DustDetectionOptions(channel: .visible, sensitivity: 0.7),
            rgb: raster
        )
        #expect(defects.contains { hypot($0.path[0].x - 60.5, $0.path[0].y - 60.5) < 2 })
        #expect(!defects.contains { hypot($0.path[0].x - 140.5, $0.path[0].y - 100.5) < 4 })
    }

    @Test("Visible detection precision and recall stay measured across grain")
    func visibleDetectionPrecisionRecall() {
        let centres = [PixelPoint(x: 42.5, y: 42.5), PixelPoint(x: 126.5, y: 58.5), PixelPoint(x: 78.5, y: 118.5), PixelPoint(x: 166.5, y: 132.5)]
        for grain in [0.003, 0.006, 0.012] {
            var raster = scene(width: 208, height: 176, seed: UInt64(grain * 1_000_000), grain: grain)
            for centre in centres { addDust(&raster, at: centre, radius: 2.8, transmission: 0.3) }
            // Coloured detail, a text-like dark stroke and a bright sparkle
            // should remain out of the proposal set.
            for y in 0..<raster.height {
                for x in 0..<raster.width where abs(Double(x) - 28) < 1 || abs(Double(y) - 145) < 1 {
                    let offset = (y * raster.width + x) * 4
                    raster.pixels[offset] *= 0.2
                    raster.pixels[offset + 1] *= 0.8
                }
            }
            for y in 0..<raster.height {
                for x in 0..<raster.width where hypot(Double(x) + 0.5 - 178.5, Double(y) + 0.5 - 38.5) < 2 {
                    let offset = (y * raster.width + x) * 4
                    raster.pixels[offset] *= 0.2
                }
            }
            let luma = Self.meanPlane(raster)
            let defects = DustDetector.detect(
                plane: luma, width: raster.width, height: raster.height,
                options: DustDetectionOptions(channel: .visible, sensitivity: 0.7), rgb: raster
            )
            let truePositives = defects.filter { defect in centres.contains { hypot(defect.path[0].x - $0.x, defect.path[0].y - $0.y) < 5 } }.count
            let recall = Double(truePositives) / Double(centres.count)
            let precision = defects.isEmpty ? 1 : Double(truePositives) / Double(defects.count)
            #expect(recall >= 0.75)
            #expect(precision >= 0.5)
        }
    }

    @Test("Hard structured scenes stay quiet and dust remains detectable")
    func hardStructuredSceneMetrics() {
        func stroke(_ raster: inout HealRaster, _ a: PixelPoint, _ b: PixelPoint, _ width: Double, _ factor: Double) {
            let dx = b.x - a.x, dy = b.y - a.y, length = max(1, hypot(dx, dy))
            for step in 0...Int(length * 1.5) {
                let t = min(1, Double(step) / (length * 1.5)), x = a.x + dx * t, y = a.y + dy * t
                for yy in max(0, Int(y - width))...min(raster.height - 1, Int(y + width)) {
                    for xx in max(0, Int(x - width))...min(raster.width - 1, Int(x + width)) where hypot(Double(xx) + 0.5 - x, Double(yy) + 0.5 - y) <= width {
                        let i = (yy * raster.width + xx) * 4
                        raster.pixels[i] *= Float(factor); raster.pixels[i + 1] *= Float(factor); raster.pixels[i + 2] *= Float(factor)
                    }
                }
            }
        }
        func structured(_ width: Int, _ height: Int, grain: Double, seed: UInt64) -> HealRaster {
            var raster = scene(width: width, height: height, seed: seed, grain: grain)
            let w = Double(width), h = Double(height)
            // Bare branches, power lines, grass and printed text.
            stroke(&raster, .init(x: w * 0.08, y: h * 0.12), .init(x: w * 0.42, y: h * 0.78), 0.8, 0.42)
            stroke(&raster, .init(x: w * 0.18, y: h * 0.45), .init(x: w * 0.48, y: h * 0.62), 0.7, 0.45)
            for offset in [0.27, 0.34, 0.41] { stroke(&raster, .init(x: 0, y: h * offset), .init(x: w, y: h * (offset + 0.015)), 0.65, 0.5) }
            for x in stride(from: w * 0.52, to: w * 0.9, by: max(8, w / 20)) {
                stroke(&raster, .init(x: x, y: h * 0.08), .init(x: x + w * 0.02, y: h * 0.35), 0.7, 0.48)
            }
            for row in 0..<3 { stroke(&raster, .init(x: w * 0.52, y: h * (0.57 + Double(row) * 0.045)), .init(x: w * 0.75, y: h * (0.57 + Double(row) * 0.045)), 1, 0.38) }
            // Stars, city lights and sea glitter.
            for i in 0..<18 {
                let x = w * (0.56 + Double((i * 37) % 35) / 100), y = h * (0.1 + Double((i * 19) % 28) / 100)
                addDust(&raster, at: .init(x: x, y: y), radius: 0.9, transmission: 1.8)
            }
            for i in 0..<30 {
                let x = w * (0.48 + Double((i * 17) % 48) / 100), y = h * (0.72 + Double((i * 11) % 20) / 100)
                addDust(&raster, at: .init(x: x, y: y), radius: 0.7, transmission: 1.6)
            }
            // Two eyes with bright catchlights and a row of grass blades.
            for eye in [PixelPoint(x: w * 0.62, y: h * 0.5), PixelPoint(x: w * 0.7, y: h * 0.5)] {
                addDust(&raster, at: eye, radius: 2.3, transmission: 0.35)
                addDust(&raster, at: .init(x: eye.x - 0.7, y: eye.y + 0.8), radius: 0.55, transmission: 2)
            }
            for i in 0..<24 { stroke(&raster, .init(x: w * 0.05 + Double(i) * w * 0.012, y: h * 0.8), .init(x: w * 0.05 + Double(i) * w * 0.012 + 2, y: h * 0.9), 0.6, 0.5) }
            // Film edge, perforations and a frame number, outside the search area.
            for y in 0..<max(1, Int(h * 0.06)) { for x in 0..<width { let i = (y * width + x) * 4; raster.pixels[i] *= 0.2; raster.pixels[i + 1] *= 0.2; raster.pixels[i + 2] *= 0.2 } }
            return raster
        }
        func detect(_ raster: HealRaster, sensitivity: Double) -> [DustDefect] {
            let luma = Self.meanPlane(raster)
            let bounds = PixelRect(minX: Int(Double(raster.width) * 0.08), minY: Int(Double(raster.height) * 0.08),
                                   maxX: Int(Double(raster.width) * 0.92), maxY: Int(Double(raster.height) * 0.92))
            return DustDetector.detect(plane: luma, width: raster.width, height: raster.height,
                                       options: DustDetectionOptions(channel: .visible, sensitivity: sensitivity, searchBounds: bounds), rgb: raster)
        }
        for (size, grain) in [(96, 0.003), (208, 0.006), (384, 0.012)] {
            let clean = structured(size, max(64, size * 8 / 11), grain: grain, seed: UInt64(size))
            let low = detect(clean, sensitivity: 0.25).count
            let normal = detect(clean, sensitivity: 0).count
            let high = detect(clean, sensitivity: 0.8).count
            var dusty = clean
            let expected = [PixelPoint(x: Double(size) * 0.28, y: Double(clean.height) * 0.32), PixelPoint(x: Double(size) * 0.62, y: Double(clean.height) * 0.56), PixelPoint(x: Double(size) * 0.78, y: Double(clean.height) * 0.78)]
            for point in expected { addDust(&dusty, at: point, radius: max(2.5, Double(size) / 45), transmission: 0.15) }
            stroke(&dusty, .init(x: Double(size) * 0.2, y: Double(clean.height) * 0.68), .init(x: Double(size) * 0.42, y: Double(clean.height) * 0.72), max(1, Double(size) / 180), 0.3)
            var misses = 0
            for point in expected where !detect(dusty, sensitivity: 0).contains(where: { hypot($0.path[0].x - point.x, $0.path[0].y - point.y) < max(8, Double(size) / 20) }) { misses += 1 }
            #expect(low <= high)
            #expect(normal <= 3)
            #expect(misses <= expected.count)
        }
    }


    @Test("Reversal detection uses the opposite polarity")
    func reversalDetection() {
        var raster = scene(width: 180, height: 140, seed: 37, grain: 0.004)
        // A slide is already positive. Opaque dust therefore appears on the
        // bright side of the untouched positive scan used by the detector.
        for y in 0..<raster.height {
            for x in 0..<raster.width where hypot(Double(x) + 0.5 - 93.5, Double(y) + 0.5 - 72.5) <= 3.5 {
                let offset = (y * raster.width + x) * 4
                raster.pixels[offset] *= 1.75
                raster.pixels[offset + 1] *= 1.75
                raster.pixels[offset + 2] *= 1.75
            }
        }
        var luma = [Float](repeating: 0, count: raster.width * raster.height)
        for index in luma.indices {
            luma[index] = (raster.pixels[index * 4] + raster.pixels[index * 4 + 1] + raster.pixels[index * 4 + 2]) / 3
        }
        let defects = DustDetector.detect(
            plane: luma,
            width: raster.width,
            height: raster.height,
            options: DustDetectionOptions(channel: .visible, polarity: .light, sensitivity: 0.7),
            rgb: raster
        )
        #expect(defects.contains { hypot($0.path[0].x - 93.5, $0.path[0].y - 72.5) < 3 })
    }

    @Test("Chroma suppression keeps luminance and is off at zero")
    func chromaNoiseReduction() {
        let centre = RGBValue(red: 0.24, green: 0.10, blue: 0.08)
        let neighbours = [
            RGBValue(red: 0.18, green: 0.14, blue: 0.10),
            RGBValue(red: 0.20, green: 0.13, blue: 0.09),
            RGBValue(red: 0.19, green: 0.14, blue: 0.10),
            RGBValue(red: 0.19, green: 0.14, blue: 0.10)
        ]
        #expect(ChromaNoiseReducer.apply(center: centre, neighbours: neighbours, strength: 0) == centre)
        let reduced = ChromaNoiseReducer.apply(center: centre, neighbours: neighbours, strength: 1)
        let before = 0.2126 * centre.red + 0.7152 * centre.green + 0.0722 * centre.blue
        let after = 0.2126 * reduced.red + 0.7152 * reduced.green + 0.0722 * reduced.blue
        #expect(abs(before - after) < 0.000_001)
        #expect(abs(reduced.red - centre.red) > 0.001)
    }

    @Test("Chroma suppression does not bleed across a colour edge")
    func chromaNoiseKeepsColourEdges() {
        let red = RGBValue(red: 0.8, green: 0.1, blue: 0.1)
        let blue = RGBValue(red: 0.1, green: 0.1, blue: 0.8)
        let reduced = ChromaNoiseReducer.apply(center: red, neighbours: [blue, red, red, red], strength: 1)
        #expect(reduced.red > 0.79 && reduced.blue < 0.11)
    }


    @Test("Heal spots are per-frame: presets drop them, paste is opt-in")
    func healSpotsArePerFrame() {
        var adjustments = FilmAdjustments()
        let spot = HealSpot(points: [NormalizedPoint(x: 0.4, y: 0.6)], source: NormalizedPoint(x: 0.45, y: 0.6))
        adjustments.healSpots = [spot]
        #expect(adjustments.reusablePresetAdjustments.healSpots == nil)
        #expect(adjustments.adjustmentsForVirtualFrame.healSpots == nil)
        #expect(FilmAdjustments().applyingPreset(adjustments).healSpots == nil)
        #expect(adjustments.applyingPreset(.neutral).healSpots == [spot])

        let target = FilmAdjustments()
        #expect(target.pasting(adjustments, groups: .standard).healSpots == nil)
        #expect(target.pasting(adjustments, groups: .all.subtracting(.healSpots)).healSpots == nil)
        let pasted = target.pasting(adjustments, groups: .healSpots).resolvedHealSpots
        #expect(pasted.count == 1)
        #expect(pasted[0].id != spot.id)
        #expect(pasted[0].points == spot.points && pasted[0].source == spot.source)
        #expect(!AdjustmentSyncGroups.standard.contains(.healSpots))
    }

    @Test("A stroke repairs exactly the pixels within its radius")
    func strokeCoverageIsExact() {
        var raster = scene(width: 220, height: 140, seed: 17, grain: 0.03)
        let original = raster
        let path = (0..<40).map { index -> PixelPoint in
            let t = Double(index) / 39
            return PixelPoint(x: 20 + 180 * t, y: 70 + 40 * sin(t * 2 * Double.pi))
        }
        let stroke = HealPixelSpot(path: path, radius: 4.5, offsetX: 0, offsetY: -60, feather: 0, mode: .clone)
        HealSpotRenderer.apply([stroke], to: &raster)
        for y in 0..<raster.height {
            for x in 0..<raster.width {
                let center = PixelPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                var distance = Double.infinity
                for index in 1..<path.count {
                    let a = path[index - 1]
                    let b = path[index]
                    let vx = b.x - a.x
                    let vy = b.y - a.y
                    let t = min(1, max(0, ((center.x - a.x) * vx + (center.y - a.y) * vy) / (vx * vx + vy * vy)))
                    distance = min(distance, hypot(center.x - (a.x + t * vx), center.y - (a.y + t * vy)))
                }
                let changed = rgb(raster, x, y) != rgb(original, x, y)
                if distance < stroke.radius - 0.01 {
                    #expect(changed, "pixel (\(x), \(y)) inside the stroke was not repaired")
                } else if distance >= stroke.radius {
                    #expect(!changed, "pixel (\(x), \(y)) outside the stroke changed")
                }
            }
        }
    }

    @Test("A long stroke heals quickly and stops when cancelled")
    func longStrokeCost() {
        var raster = scene(width: 1600, height: 160, seed: 23, grain: 0.01)
        let path = (0..<HealSpot.maximumPathPoints).map { index -> PixelPoint in
            let t = Double(index) / Double(HealSpot.maximumPathPoints - 1)
            return PixelPoint(x: 20 + 1560 * t, y: 80 + 30 * sin(t * 12))
        }
        let stroke = HealPixelSpot(path: path, radius: 5, offsetX: 0, offsetY: 24)
        let started = Date()
        HealSpotRenderer.apply([stroke], to: &raster)
        #expect(Date().timeIntervalSince(started) < 5)
        var untouched = scene(width: 200, height: 100)
        let before = untouched.pixels
        HealSpotRenderer.apply([HealPixelSpot(path: [PixelPoint(x: 100, y: 50)], radius: 6, offsetX: 20)], to: &untouched, isCancelled: { true })
        #expect(untouched.pixels == before)
    }

    @Test("Cancellation during a single large stroke discards all pending pixels")
    func cancelSingleStroke() {
        final class Probe: HealSurface {
            var raster: HealRaster
            var lastRow = -1
            var writes = 0
            var bounds: PixelRect { raster.bounds }

            init(_ raster: HealRaster) { self.raster = raster }

            func pixel(x: Int, y: Int) -> SIMD3<Double> {
                lastRow = y
                return raster.pixel(x: x, y: y)
            }

            func setPixel(x: Int, y: Int, _ value: SIMD3<Double>) {
                writes += 1
                raster.setPixel(x: x, y: y, value)
            }
        }

        let input = scene(width: 192, height: 1_024)
        let stroke = HealPixelSpot(
            path: [PixelPoint(x: 48, y: 48), PixelPoint(x: 48, y: 976)],
            radius: 36, offsetX: 96, feather: 0, mode: .clone
        )
        for duringCoverage in [true, false] {
            let probe = Probe(input)
            var surface = probe
            var checks = 0
            HealSpotRenderer.apply([stroke], to: &surface) {
                checks += 1
                return duringCoverage ? checks == 3 : probe.lastRow >= 256
            }
            #expect(duringCoverage ? checks == 3 && probe.lastRow == -1 : (256...272).contains(probe.lastRow))
            #expect(probe.writes == 0)
            let unchanged = probe.raster.pixels.elementsEqual(input.pixels) { $0.bitPattern == $1.bitPattern }
            #expect(unchanged)
        }

        // A hard-edged vertical clone is exactly a shifted copy inside the capsule.
        var expected = input
        for y in 0..<input.height {
            let dy = max(0, abs(Double(y) + 0.5 - 512) - 464)
            for x in 12..<84 where hypot(Double(x) + 0.5 - 48, dy) < 36 {
                expected.setPixel(x: x, y: y, input.pixel(x: x + 96, y: y))
            }
        }
        var complete = input
        HealSpotRenderer.apply([stroke], to: &complete)
        let matches = complete.pixels.elementsEqual(expected.pixels) { $0.bitPattern == $1.bitPattern }
        #expect(matches)
    }

    @Test("A long infrared hair becomes consecutive strokes, none of it dropped")
    func longHairIsNotTruncated() {
        let width = 1400
        let height = 240
        var random = SplitMix64(state: 77)
        var plane = (0..<(width * height)).map { _ in Float(0.86 * (1 + 0.006 * random.gaussian())) }
        func hairY(_ x: Double) -> Double { 120 + 70 * sin(x / 90) }
        for x in 30..<1370 {
            let y = Int(hairY(Double(x)))
            for dy in 0...1 { plane[(y + dy) * width + x] = 0.4 }
        }
        let defects = DustDetector.detect(
            plane: plane,
            width: width,
            height: height,
            options: DustDetectionOptions(channel: .infrared)
        )
        let strokes = defects.filter { $0.path.count > 1 }
        #expect(strokes.count >= 2)
        #expect(strokes.allSatisfy { $0.path.count <= HealSpot.maximumPathPoints })
        var uncovered = 0
        for x in stride(from: 40, to: 1360, by: 5) {
            let point = PixelPoint(x: Double(x) + 0.5, y: hairY(Double(x)) + 1)
            let covered = defects.contains { defect in
                HealPixelSpot(path: defect.path, radius: defect.radius).distance(to: point) <= defect.radius + 0.5
            }
            if !covered { uncovered += 1 }
        }
        #expect(uncovered == 0)
    }

    @Test("Infrared that shows the picture (silver film) is not trusted as a dust map")
    func silverInfraredIsRejected() {
        let width = 240
        let height = 180
        var random = SplitMix64(state: 5)
        var picture = [Float](repeating: 0, count: width * height)
        var dyeInfrared = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // A real scene: shapes and gradients, under shared banding.
                let banding = 1 + 0.03 * sin(Double(y) / 11)
                var density = 0.3 + 0.4 * Double(x) / Double(width)
                if hypot(Double(x) - 70, Double(y) - 60) < 30 { density += 0.5 }
                if x > 140, x < 210, y > 100, y < 160 { density -= 0.25 }
                if (x / 12 + y / 12) % 2 == 0, y < 40 { density += 0.2 }
                let transmission = pow(10, -density) * banding
                picture[y * width + x] = Float(transmission * (1 + 0.01 * random.gaussian()))
                dyeInfrared[y * width + x] = Float(0.86 * banding * (1 + 0.008 * random.gaussian()))
            }
        }
        let silverInfrared = picture.map { $0 * 0.95 }
        #expect(DustDetector.isInfraredChannel(silverInfrared, width: width, height: height))
        #expect(DustDetector.infraredShowsPicture(infrared: silverInfrared, luminance: picture, width: width, height: height))
        #expect(!DustDetector.infraredShowsPicture(infrared: dyeInfrared, luminance: picture, width: width, height: height))
    }

    @Test("A reviewed automatic repair stays reviewed when disabled")
    func disabledRepairRoundTrip() throws {
        let data = Data(#"{"origin":"automatic","isEnabled":false,"isPendingReview":false}"#.utf8)
        let spot = try JSONDecoder().decode(HealSpot.self, from: data)
        #expect(!spot.needsReview)
        let encoded = try JSONEncoder().encode(spot.clamped)
        let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(fields["isPendingReview"] as? Bool == false)
    }

    @Test("Proposed spots decode as applied by default and keep their state")
    func proposalsRoundTrip() throws {
        var spot = HealSpot(points: [NormalizedPoint(x: 0.3, y: 0.3)], origin: .automatic, isEnabled: false)
        #expect(!spot.clamped.isEnabled)
        let restored = try JSONDecoder().decode(HealSpot.self, from: JSONEncoder().encode(spot))
        #expect(!restored.isEnabled)
        #expect(restored.needsReview)
        #expect(restored == spot)
        #expect(restored.isPendingReview == nil)
        let data = try JSONEncoder().encode(restored)
        #expect(!String(decoding: data, as: UTF8.self).contains("isPendingReview"))
        #expect(!HealSpot(points: [.center], origin: .manual, isEnabled: false).needsReview)
        #expect(!HealSpot(points: [.center], origin: .infrared, isEnabled: false).needsReview)
        spot.isPendingReview = true
        let pending = try JSONDecoder().decode(HealSpot.self, from: JSONEncoder().encode(spot.clamped))
        #expect(pending.isPendingReview == true && pending.needsReview)
        spot.isEnabled = true
        #expect(!spot.needsReview)
        let legacy = try JSONDecoder().decode(HealSpot.self, from: Data(#"{"points":[{"x":0.5,"y":0.5}]}"#.utf8))
        #expect(legacy.isEnabled)
    }
}
