import Foundation
import JNLCore

extension RenderRequest {
    var raw: Bool {
        if case .raw = healInput { return true }
        return false
    }
    var decodeClass: FlatFieldDecodeClass { raw ? .rawLinearWithLensCorrectionDisabledV1 : .renderedImageLinearV1 }
    var swapped: Bool { raw && (5...8).contains(rawOrientationFlag ?? 1) }
    var nativeWidth: Int { nativePixelWidth ?? (swapped ? source.height : source.width) }
    var nativeHeight: Int { nativePixelHeight ?? (swapped ? source.width : source.height) }
}

/// Padded, bottom-first gain texture. Extrapolate in EV, *then* exponentiate
/// the knots, since Core Image interpolates the resulting linear multipliers.
struct Field: Sendable {
    let revision: UUID
    let pitch: Int
    let cells: [RGB]
    let sx, sy: Float

    init?(_ request: RenderRequest) throws {
        guard let p = request.flatField?.upgradedFromMirroredRows(), p.isEnabled else { return nil }
        guard p.isValid, let revision = p.effectiveRenderRevision else { throw RenderError.invalidFlatField }
        var signature = request.captureSignature
        if p.rawSourceOrientation == .sensor && request.rawSourceOrientation == .sensor {
            signature?.sourceOrientation = request.rawOrientationFlag
        }
        if case .raw(true, _) = request.healInput { throw RenderError.incompatibleFlatField }
        guard
            p.isCompatible(
                pixelWidth: request.nativeWidth, pixelHeight: request.nativeHeight,
                decodeClass: request.decodeClass, rawSourceOrientation: request.rawSourceOrientation,
                captureSignature: signature),
            let gains = p.decodedLog2Gains(
                for: request.rawSourceOrientation, sourceOrientation: request.rawOrientationFlag)
        else { throw RenderError.incompatibleFlatField }
        self.revision = revision
        let w = p.gridWidth
        let h = p.gridHeight
        pitch = w + 2
        sx = Float(w) / Float(request.source.width)
        sy = Float(h) / Float(request.source.height)
        let limit = RGB(repeating: Float(FlatFieldProfile.maximumCompensationEV))
        func extend(_ a: RGB, _ b: RGB) -> RGB { (2 * a - b).clamped(lowerBound: -limit, upperBound: limit) }
        func knot(_ x: Int, _ y: Int) -> RGB {
            if x < 0 { return extend(knot(0, y), knot(min(1, w - 1), y)) }
            if x >= w { return extend(knot(w - 1, y), knot(max(0, w - 2), y)) }
            if y < 0 { return extend(knot(x, 0), knot(x, min(1, h - 1))) }
            if y >= h { return extend(knot(x, h - 1), knot(x, max(0, h - 2))) }
            return RGB(gains[y * w + x])
        }
        var cells = [RGB]()
        for y in -1...h {
            for x in -1...w {
                let ev = knot(x, y)
                cells.append(RGB(exp2(ev.x), exp2(ev.y), exp2(ev.z)))
            }
        }
        self.cells = cells
    }

    func gain(_ x: Int, _ y: Int) -> RGB {
        let u = (Float(x) + 0.5) * sx + 0.5
        let v = (Float(y) + 0.5) * sy + 0.5
        let i = Int(u) + pitch * Int(v)
        let dx = u - Float(Int(u))
        let dy = v - Float(Int(v))
        let a = cells[i] * (1 - dx) + cells[i + 1] * dx
        let b = cells[i + pitch] * (1 - dx) + cells[i + pitch + 1] * dx
        return a * (1 - dy) + b * dy
    }
}

/// A bottom-left window on an immutable top-first decoder buffer. Analysis
/// always reads this value before the sparse repair overlay is constructed.
struct Scan: Sendable {
    let image: LinearImage
    let field: Field?
    let left, bottom, width, height: Int
    var extent: RenderRect { RenderRect(x: 0, y: 0, width: width, height: height) }
    var bounds: PixelRect { PixelRect(minX: 0, minY: 0, maxX: width, maxY: height) }

    init(_ request: RenderRequest) throws {
        try Task.checkCancellation()
        image = request.source
        field = try Field(request)
        var frame = RenderRect(x: 0, y: 0, width: image.width, height: image.height)
        if let c = request.sourceCrop?.clamped(), c.width > 0 && c.height > 0 {
            frame = RenderRect(
                x: c.x * frame.width, y: c.y * frame.height, width: c.width * frame.width,
                height: c.height * frame.height
            ).integral.intersection(frame)
        }
        guard !frame.isEmpty else { throw RenderError.invalidRegion }
        left = Int(frame.minX)
        bottom = Int(frame.minY)
        width = Int(frame.width)
        height = Int(frame.height)
    }

    func index(_ x: Int, _ y: Int) -> Int { (image.height - 1 - bottom - y) * image.width + left + x }

    @inline(__always) func read(_ x: Int, _ y: Int) -> RGB {
        let p = image.pixels[index(x, y)]
        let color = RGB(p.x, p.y, p.z)
        return field.map { color * $0.gain(left + x, bottom + y) } ?? color
    }

    /// Core Image affine downsampling repeatedly halves both axes, then
    /// bilinearly interpolates the remaining fractional step.
    func resized(width w: Int, height h: Int, on canvas: ScanCanvas? = nil) throws -> [Pixel] {
        let sx = Double(width) * (canvas?.scaleX ?? 1) / Double(w)
        let sy = Double(height) * (canvas?.scaleY ?? 1) / Double(h)
        let dx = samplingFactor(sx)
        let dy = samplingFactor(sy)
        let phaseX = left % dx
        let phaseY = (image.height - bottom - height) % dy
        @Sendable func texel(_ x: Int, _ y: Int) -> RGB {
            var sum = RGB.zero
            for j in 0..<dy {
                let row = height - 1 - min(height - 1, max(0, y * dy + j - phaseY))
                for i in 0..<dx { sum += read(min(width - 1, max(0, x * dx + i - phaseX)), row) }
            }
            let result = sum / Float(dx * dy)
            return dx * dy > 1 ? truncateHalf(result) : result
        }
        return try parallelRows(w, h) { x, row in
            var px = (Double(x) + 0.5) * sx
            var py = (Double(row) + 0.5) * sy
            if let canvas {
                let p = canvas.scanPoint((Double(x) + 0.5) / Double(w), 1 - (Double(row) + 0.5) / Double(h))
                px = min(2, max(-1, p.x)) * Double(width)
                py = (1 - min(2, max(-1, p.y))) * Double(height)
            }
            let u = px / Double(dx) + Double(phaseX) / Double(dx) - 0.5
            let v = py / Double(dy) + Double(phaseY) / Double(dy) - 0.5
            let c = bilinear(u, v, texel)
            return Pixel(dx * dy > 1 ? roundedHalf(c) : c, 1)
        }
    }
}

/// HealSurface reads untouched pixels directly and allocates 32² pages only
/// on first write. Source and destination may be on opposite sides of a scan.
struct Repairs: HealSurface, Sendable {
    let scan: Scan
    private var samplingRaw: Bool
    var bounds: PixelRect { scan.bounds }
    private var tiles = [Int: [RGB]]()
    private var active = false
    var unmodified: Bool { !active && scan.field == nil }

    init(_ scan: Scan, _ request: RenderRequest, spots: [HealSpot]) throws {
        self.scan = scan
        samplingRaw = request.raw
        guard scan.width > 1, scan.height > 1 else { return }
        for spot in spots where spot.isEnabled {
            active = true
            let pixel = spot.pixelSpot(imageWidth: scan.width, imageHeight: scan.height)
            guard HealSpotRenderer.apply(pixel, to: &self, isCancelled: { Task.isCancelled }) else {
                throw CancellationError()
            }
        }
        // A RAW repair reads Float32. Unmapped background pages pass
        // through the same RGBAh intermediate as scanner backgrounds.
        samplingRaw = false
    }

    private func key(_ x: Int, _ y: Int) -> Int { (y >> 5) * scan.width + (x >> 5) }
    private func slot(_ x: Int, _ y: Int) -> Int { (y & 31) * 32 + (x & 31) }

    private func original(_ x: Int, _ y: Int) -> RGB {
        let c = scan.read(x, y)
        if samplingRaw { return c }
        return truncateHalf(c)
    }

    @inline(__always) func read(_ x: Int, _ y: Int) -> RGB {
        if !active { return scan.read(x, y) }
        return tiles[key(x, y)]?[slot(x, y)] ?? original(x, y)
    }

    func pixel(x: Int, y: Int) -> SIMD3<Double> {
        SIMD3<Double>(read(min(scan.width - 1, max(0, x)), min(scan.height - 1, max(0, y))))
    }
    mutating func setPixel(x: Int, y: Int, _ value: SIMD3<Double>) {
        let k = key(x, y)
        if tiles[k] == nil {
            let x0 = x & ~31
            let y0 = y & ~31
            var page = [RGB](repeating: .zero, count: 1024)
            for j in y0..<min(y0 + 32, scan.height) {
                for i in x0..<min(x0 + 32, scan.width) { page[slot(i, j)] = original(i, j) }
            }
            tiles[k] = page
        }
        tiles[k]![slot(x, y)] = RGB(value)
    }
}

func truncateHalf(_ c: RGB) -> RGB {
    // Scanner pages pass through a round-toward-zero RGBAh store.
    func half(_ f: Float) -> Float {
        let bits = f.bitPattern
        if abs(f) < 0.00006103515625 { return (f * 16_777_216).rounded(.towardZero) / 16_777_216 }
        return Float(bitPattern: bits & 0xffff_e000)
    }
    return RGB(half(c.x), half(c.y), half(c.z))
}

// Half-float texture filtering rounds to nearest, unlike stores. Float16
// is unavailable on some x86 toolchains. Keep the calculation in Float32.
func roundedHalf(_ c: RGB) -> RGB {
    func half(_ f: Float) -> Float {
        if abs(f) < 0.00006103515625 { return (f * 16_777_216).rounded(.toNearestOrEven) / 16_777_216 }
        let bits = f.bitPattern
        return Float(bitPattern: (bits &+ 4095 &+ ((bits >> 13) & 1)) & 0xffff_e000)
    }
    return RGB(half(c.x), half(c.y), half(c.z))
}
