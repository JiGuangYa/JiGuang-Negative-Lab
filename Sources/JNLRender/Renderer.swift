import Foundation
import JNLCore

private struct MutableBytes: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
}

struct Pipeline: Sendable {
    let repairs: Repairs
    let upright: UprightScan
    let processing: Processing
    let geometry: Geometry
    let plan: OutputPlan
    let info: RenderInfo
    let horizontal, vertical: Lanczos?
    let direct: Bool
    let artwork: FrameArtwork?
    /// A roll choice is mounted only for products that leave the renderer.
    /// Preview and detail targets remain the bare picture for the interface.
    let mount: FilmEdgeMount?
    let mountMask: [UInt8]?

    init(_ request: RenderRequest) throws {
        var request = request
        let flatMaster: Bool, linearDNG: Bool
        if case .export(let recipe) = request.target, recipe.isNegativeMaster {
            guard request.isConverted, !request.isSlide else { throw RenderError.invalidSettings }
            linearDNG = recipe.isLinearDNG
            flatMaster = recipe.isFlatMaster
            request.adjustments = linearDNG ? request.adjustments.forLinearNegative : request.adjustments.forFlatMaster
            request.colorLook = nil
        } else {
            linearDNG = false
            flatMaster = false
        }
        if request.adjustments.pausedSections?.contains(.lut) == true { request.colorLook = nil }
        request.adjustments = request.adjustments.rendered
        let a = request.adjustments
        guard
            [
                a.gamma, a.exposure, a.contrast, a.saturation, a.shadows, a.highlights, a.whites, a.blacks,
                a.temperature, a.tint
            ]
            .allSatisfy({ Float($0).isFinite }), exp2(Float(a.exposure)).isFinite
        else { throw RenderError.invalidSettings }
        // A CubeLUT can be mutated after parsing. Recheck its layout
        // before setting up the unchecked inner sampling loop.
        if let cube = request.colorLook {
            let span = RGB(cube.domainMax) - RGB(cube.domainMin)
            guard (2...65).contains(cube.size), cube.values.count == cube.size * cube.size * cube.size,
                span.min() > 0, span.max().isFinite,
                cube.values.allSatisfy({
                    Float($0.red).isFinite && Float($0.green).isFinite && Float($0.blue).isFinite
                })
            else { throw RenderError.invalidSettings }
        }
        var status = RenderStatus()
        if a.colorLookID != nil && request.colorLook == nil { status.record("LUT") }
        if let step = status.missingStep {
            switch request.target {
            case .detail where request.allowDetailFallback: break
            case .detail, .export: throw RenderError.missingStep(step)
            default: break
            }
        }
        let scan = try Scan(request)
        repairs = try Repairs(scan, request, spots: a.resolvedHealSpots)
        let analysis = request.isConverted && !request.isSlide ? try Renderer.analyze(request, scan: scan, refresh: false) : nil
        // Everything after the repairs works on the upright scan, so the
        // frame, the masks and the crop are upright as well.
        let framing = scan.framing(a, analysis)
        upright = UprightScan(repairs, framing.canvas)
        let aperture = framing.aperture
        guard aperture.width > 0, aperture.height > 0, aperture.x >= 0, aperture.y >= 0,
            aperture.maxX <= 1.000001, aperture.maxY <= 1.000001
        else { throw RenderError.invalidSettings }
        // Use the measured aperture for framing. Only a positive needs a
        // developer. Scan light bypasses inversion and all creative steps.
        processing = Processing(request, upright: upright, analysis: linearDNG ? nil : analysis,
                                aperture: framing.edited, flatMaster: flatMaster)
        if flatMaster, processing.flatDensity?.isValid != true { throw RenderError.invalidSettings }
        geometry = Geometry(upright.extent, framing.canvas == nil ? a : a.afterLevelling, framing,
                            converted: analysis != nil)
        direct =
            repairs.unmodified && framing.canvas == nil && geometry.turns == 0 && !geometry.flip && geometry.correction.isIdentity
            && processing.look == nil && processing.window == nil
        let isOutput: Bool = switch request.target {
        case .thumbnail, .export: true
        default: false
        }
        let whole = isOutput ? FilmEdgeMount(
            request.filmEdgeSource, for: a, isNegative: request.isConverted && !request.isSlide,
            picture: .init(width: geometry.width, height: geometry.height)) : nil
        let canvas = whole.map { RenderSize(width: $0.canvas.width, height: $0.canvas.height) }
        let plan = try OutputPlan(geometry, request.target, captionLines: request.frameLines.count, canvas: canvas)
        let mount = whole?.scaled(by: plan.scale, picture: .init(width: plan.width, height: plan.height))
        self.mount = mount
        mountMask = mount.flatMap { $0.holes.isEmpty ? nil : $0.paper() }
        let limit = plan.recipe?.longEdgeLimit(
            width: Double(canvas?.width ?? geometry.width), height: Double(canvas?.height ?? geometry.height),
            captionLines: request.frameLines.count)
        let artwork = plan.recipe?.frame.map {
            FrameArtwork(picture: mount?.canvas.width ?? plan.width, mount?.canvas.height ?? plan.height, frame: $0, lines: request.frameLines,
                         longEdge: limit, text: request.text)
        }
        self.plan = plan
        self.artwork = artwork
        info = RenderInfo(
            analysis: analysis, crop: geometry.crop, status: status,
            fullSize: artwork.map { RenderSize(width: $0.layout.width, height: $0.layout.height) }
                ?? mount.map { RenderSize(width: $0.canvas.width, height: $0.canvas.height) }
                ?? plan.full,
            rect: plan.rect, targetLongEdge: plan.target, flatFieldRevision: scan.field?.revision)
        if plan.recipe != nil && plan.scale < 1 {
            horizontal = Lanczos(input: geometry.width, output: plan.width, scale: plan.scale)
            vertical = Lanczos(input: geometry.height, output: plan.height, scale: plan.scale, shift: plan.shiftY)
        } else {
            horizontal = nil
            vertical = nil
        }
    }

    @inline(__always) func process(_ x: Int, _ y: Int) -> RGB {
        let raw = upright.canvas == nil ? repairs.read(x, y) : upright.read(x, y)
        return processing.chromaNoise > 0 ? processed(raw, Float(x), Float(y)) : processing.apply(raw, Float(x), Float(y))
    }

    @inline(__always) func processed(_ raw: RGB, _ x: Float, _ y: Float) -> RGB {
        guard processing.chromaNoise > 0 else { return processing.apply(raw, x, y) }
        let centre = processing.preChroma(raw, x, y)
        let ix = Int(floor(x)), iy = Int(floor(y))
        let neighbours = [
            processing.preChroma(upright.read(max(0, min(upright.width - 1, ix - 1)), max(0, min(upright.height - 1, iy))), Float(ix - 1), Float(iy)),
            processing.preChroma(upright.read(max(0, min(upright.width - 1, ix + 1)), max(0, min(upright.height - 1, iy))), Float(ix + 1), Float(iy)),
            processing.preChroma(upright.read(max(0, min(upright.width - 1, ix)), max(0, min(upright.height - 1, iy - 1))), Float(ix), Float(iy - 1)),
            processing.preChroma(upright.read(max(0, min(upright.width - 1, ix)), max(0, min(upright.height - 1, iy + 1))), Float(ix), Float(iy + 1))
        ].map { RGBValue(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) }
        let filtered = ChromaNoiseReducer.apply(
            center: RGBValue(red: Double(centre.x), green: Double(centre.y), blue: Double(centre.z)),
            neighbours: neighbours, strength: Double(processing.chromaNoise)
        )
        let uv = SIMD2((x + 0.5) / processing.width, (y + 0.5) / processing.height)
        let inside =
            uv.x >= processing.apertureMin.x && uv.y >= processing.apertureMin.y
            && uv.x <= processing.apertureMax.x && uv.y <= processing.apertureMax.y
        if let window = processing.window, window.masks(x, y) { return processing.border }
        if !inside && processing.finalMatte { return processing.matte(raw) }
        return processing.creative(
            processing.postChroma(RGB(Float(filtered.red), Float(filtered.green), Float(filtered.blue)), x, y), inside
        )
    }

    func native(_ x: Int, _ y: Int) -> RGB {
        let g = geometry
        if g.turns == 0 && !g.flip && g.correction.isIdentity {
            return process(Int(g.source.x + g.offsetX) + x, Int(g.source.maxY - g.offsetY) - 1 - y)
        }
        let (u, v) = g.inverse(Double(x) + 0.5, Double(y) + 0.5)
        if g.correction.isIdentity { return process(Int(u), Int(v)) }
        let sx = min(g.source.maxX - 1, max(g.source.x, u))
        let sy = min(g.source.maxY - 1, max(g.source.y, v))
        if processing.window != nil, processing.chromaNoise == 0 { return masked(sx, sy) }
        let raw = bilinear(sx, sy, repairs.read)
        return processing.chromaNoise > 0 ? processed(raw, Float(sx), Float(sy)) : processing.apply(raw, Float(sx), Float(sy))
    }

    func preview(_ x: Int, _ y: Int, draft: Bool = false) -> RGB {
        if plan.scale == 1 { return native(x, y) }
        // Core Image fuses the affine preview scale into the source
        // sampler. Evaluate colour and aperture tests at that sample's
        // continuous image coordinate, including fractional crop origins.
        let factor = draft ? 1 : samplingFactor(1 / plan.scale)
        let (u, v) = geometry.inverse((Double(x) + 0.5 + plan.shiftX) / plan.scale, (Double(y) + 0.5 + plan.shiftY) / plan.scale)
        if factor == 1 {
            let raw = upright.sample(u, v)
            return processing.chromaNoise > 0 ? processed(raw, Float(u), Float(v)) : sampled(raw, u, v)
        }
        // The halved copies belong to the upright scan and start at its
        // corner, whatever is cut from it.
        return bilinear((u + 0.5) / Double(factor) - 0.5, (v + 0.5) / Double(factor) - 0.5) { i, j in mip(i, j, factor) }
    }

    // The perspective window remains a separate mask until after the
    // affine transform. Interpolating a pre-matted raster softens its edge.
    func masked(_ u: Double, _ v: Double) -> RGB {
        if processing.window?.masks(Float(u), Float(v)) == true { return processing.border }
        return bilinear(u, v) { x, y in
            let (i, j) = processing.within(x, y)
            return processing.picture(upright.read(i, j), Float(i), Float(j))
        }
    }

    func sampled(_ raw: RGB, _ u: Double, _ v: Double) -> RGB {
        let p = processing
        if p.chromaNoise > 0 { return processed(raw, Float(u), Float(v)) }
        if p.window != nil { return masked(u, v) }
        if p.look == nil { return p.apply(raw, Float(u), Float(v)) }
        let uv = SIMD2((Float(u) + 0.5) / p.width, (Float(v) + 0.5) / p.height)
        let inside =
            uv.x >= p.apertureMin.x && uv.y >= p.apertureMin.y && uv.x <= p.apertureMax.x
            && uv.y <= p.apertureMax.y
        if !inside && p.finalMatte { return p.matte(raw) }
        let color = bilinear(u, v) { x, y in
            let (i, j) = p.within(x, y)
            return truncateHalf(p.base(upright.read(i, j), Float(i), Float(j)))
        }
        let graded = bilinear(u, v) { x, y in
            let (i, j) = p.within(x, y)
            let base = p.base(upright.read(i, j), Float(i), Float(j))
            let point = SIMD2((Float(i) + 0.5) / p.width, (Float(j) + 0.5) / p.height)
            if p.edge
                && (point.x < p.apertureMin.x || point.y < p.apertureMin.y || point.x > p.apertureMax.x
                    || point.y > p.apertureMax.y)
            {
                return truncateHalf(base)
            }
            return truncateHalf(p.grade?.apply(base) ?? base)
        }
        return p.creative(color, inside, graded: graded)
    }

    /// One pixel of the upright scan at a fraction of its size, from the
    /// bottom left.
    func mip(_ i: Int, _ j: Int, _ factor: Int) -> RGB {
        var result = RGB.zero
        let frame = geometry.picture
        let x = i * factor
        let y = j * factor
        if direct && Double(x) >= frame.x && Double(y) >= frame.y
            && Double(x + factor) <= frame.maxX && Double(y + factor) <= frame.maxY {
            let scan = repairs.scan
            let pitch = scan.image.width
            let index = scan.index(x, y)
            let pixels = scan.image.pixels
            if factor == 2 {
                let lo = pixels[index] + pixels[index + 1]
                let hi = pixels[index - pitch] + pixels[index - pitch + 1]
                let avg = (lo + hi) * 0.25
                return processed(RGB(avg.x, avg.y, avg.z), Float(x) + 0.5, Float(y) + 0.5)
            }
            // Avoid evaluating a nonlinear look at a single average across
            // edges. Only collapse deep, smooth blocks without spatial edits.
            if factor >= 8, processing.masks.isEmpty, processing.grade == nil, processing.monochrome?.toned != true, processing.curve == nil,
                processing.development?.density == nil
            {
                let left = Float(x) / processing.width
                let right = Float(x + factor) / processing.width
                let bottom = Float(y) / processing.height
                let top = Float(y + factor) / processing.height
                let a = processing.apertureMin
                let b = processing.apertureMax
                if (left >= a.x && right <= b.x && bottom >= a.y && top <= b.y) || left >= b.x || right <= a.x
                    || bottom >= b.y || top <= a.y
                {
                    var sum = Pixel.zero
                    var minValue = pixels[index]
                    var maxValue = minValue
                    for row in 0..<factor {
                        let start = index - row * pitch
                        var line = Pixel.zero
                        for col in 0..<factor {
                            let p = pixels[start + col]
                            line += p
                            minValue.replace(with: p, where: p .< minValue)
                            maxValue.replace(with: p, where: p .> maxValue)
                        }
                        sum += line
                    }
                    let spread = maxValue - minValue
                    // A small absolute spread can still span many stops
                    // near black. Bound the relative spread there as well.
                    if spread.max() < 0.024 && (spread - minValue * 0.4).max() <= 0 {
                        let avg = sum / Float(factor * factor)
                        return processed(
                            RGB(avg.x, avg.y, avg.z), Float(x) + Float(factor - 1) / 2,
                            Float(y) + Float(factor - 1) / 2)
                    }
                }
            }
            for row in stride(from: 0, to: factor, by: 2) {
                let start = index - row * pitch
                for col in stride(from: 0, to: factor, by: 2) {
                    let i = start + col
                    let avg = ((pixels[i] + pixels[i + 1]) + (pixels[i - pitch] + pixels[i - pitch + 1])) * 0.25
                    result += processed(
                        RGB(avg.x, avg.y, avg.z), Float(x + col) + 0.5, Float(y + row) + 0.5)
                }
            }
            return result / Float(factor * factor / 4)
        }
        for row in stride(from: 0, to: factor, by: 2) {
            for col in stride(from: 0, to: factor, by: 2) {
                let u = min(frame.maxX - 1, max(frame.x, Double(x + col) + 0.5))
                let v = min(frame.maxY - 1, max(frame.y, Double(y + row) + 0.5))
                result += sampled(upright.sample(u, v), u, v)
            }
        }
        return result / Float(factor * factor / 4)
    }

    /// The finished file: the picture, on its gallery sheet if it has one.
    func file(rows: Int, _ emit: (Int, RenderedPixels) throws -> Void) throws {
        guard let artwork, let recipe = plan.recipe else { return try stream(rows: rows, emit) }
        guard rows > 0 else { throw RenderError.invalidRegion }
        let layout = artwork.layout
        let below = layout.pictureY + layout.pictureHeight
        func sheet(_ range: Range<Int>) throws {
            for first in stride(from: range.lowerBound, to: range.upperBound, by: rows) {
                try Task.checkCancellation()
                try emit(first, artwork.pixels(0, first, layout.width, min(rows, range.upperBound - first), recipe))
            }
        }
        try sheet(0..<layout.pictureY)
        try stream(rows: rows) { first, tile in
            let y = layout.pictureY + first
            let right = layout.pictureX + layout.pictureWidth
            try emit(y, tile.padded(
                by: artwork.pixels(0, y, layout.pictureX, tile.height, recipe),
                artwork.pixels(right, y, layout.width - right, tile.height, recipe)))
        }
        try sheet(below..<layout.height)
    }

    func stream(rows: Int, _ emit: (Int, RenderedPixels) throws -> Void) throws {
        let outputWidth = mount?.canvas.width ?? plan.width
        let outputHeight = mount?.canvas.height ?? plan.height
        let pictureWidth = plan.width
        let pictureHeight = plan.height
        let w = outputWidth
        let space = plan.recipe?.colorSpace ?? .displayP3
        let depth = plan.recipe?.renderBitDepth ?? .eight
        let sharpener = plan.recipe?.sharpening.map(Sharpener.init)
        guard rows > 0 else { throw RenderError.invalidRegion }
        for first in stride(from: 0, to: outputHeight, by: rows) {
            try Task.checkCancellation()
            let count = min(rows, outputHeight - first)
            let pictureFirst = mount.map { max(0, first - $0.pictureY) } ?? first
            let pictureLast = mount.map { min(pictureHeight, first + count - $0.pictureY) } ?? first + count
            let pictureCount = max(0, pictureLast - pictureFirst)
            func scaled(_ first: Int, _ count: Int) throws -> [Pixel]? {
                guard let horizontal, let vertical else { return nil }
                return try Lanczos.strip(horizontal, vertical, first: first, count: count) { x, y in
                    Pixel(native(x, y), 1)
                }
            }
            let strip: [Pixel]?
            if pictureCount == 0 {
                strip = nil
            } else if let sharpener {
                let top = max(0, pictureFirst - Sharpener.radius)
                let lines = min(pictureHeight, pictureFirst + pictureCount + Sharpener.radius) - top
                let rows = try scaled(top, lines) ?? parallelRows(pictureWidth, lines) { x, y in
                    Pixel(preview(x + plan.startX, y + plan.startY + top), 1)
                }
                strip = try sharpener.band(rows, top: top, width: pictureWidth, height: pictureHeight,
                                           first: pictureFirst, count: pictureCount)
            } else {
                strip = try scaled(pictureFirst, pictureCount)
            }
            var tile = try Renderer.encode(w, count, space, depth, flatMaster: plan.recipe?.isFlatMaster == true,
                                           linearDNG: plan.recipe?.isLinearDNG == true) { x, y in
                if let mount {
                    let px = x - mount.pictureX
                    let py = first + y - mount.pictureY
                    if px >= 0, px < pictureWidth, py >= 0, py < pictureHeight {
                        if let strip {
                            let v = strip[(py - pictureFirst) * pictureWidth + px]
                            return RGB(v.x, v.y, v.z)
                        }
                        return preview(px + plan.startX, py + plan.startY)
                    }
                    let t = Float(mountMask?[(first + y) * outputWidth + x] ?? 0) / 255
                    return processing.border + (processing.paper - processing.border) * t
                }
                if let strip {
                    let v = strip[y * pictureWidth + x]
                    return RGB(v.x, v.y, v.z)
                }
                return preview(x + plan.startX, y + plan.startY + first)
            }
            // A fractional preview extent is drawn into its enclosing raster.
            // Coverage is one source pixel wide, before affine scaling.
            if mount == nil && plan.recipe == nil && plan.scale < 1 {
                tile.data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                    for row in 0..<count {
                        let y = row + first + plan.startY
                        let v = (Double(y) + 0.5 + plan.shiftY) / plan.scale
                        let dy = min(1, max(0, min(v, Double(geometry.height) - v) + 0.5))
                        func cover(_ col: Int) {
                            let x = col + plan.startX
                            let u = (Double(x) + 0.5 + plan.shiftX) / plan.scale
                            let dx = min(1, max(0, min(u, Double(geometry.width) - u) + 0.5))
                            let i = (row * w + col) * 4
                            for k in 0..<4 { bytes[i + k] = UInt8((Double(bytes[i + k]) * dx * dy).rounded()) }
                        }
                        if dy < 1 {
                            for col in 0..<w { cover(col) }
                        } else {
                            cover(0)
                            if w > 1 { cover(w - 1) }
                        }
                    }
                }
            }
            try Task.checkCancellation()
            try emit(first, tile)
        }
        try Task.checkCancellation()
    }
}

extension Renderer {
    /// The consumer receives successive top-first row bands and may release
    /// each after writing. Errors abort the stream before any further callback.
    @discardableResult
    public static func streamExport(
        _ request: RenderRequest, tileRows: Int = 128,
        _ consume: (Int, RenderedPixels) throws -> Void
    ) throws -> RenderInfo {
        guard case .export = request.target else { throw RenderError.invalidSettings }
        let pipeline = try Pipeline(request)
        try pipeline.file(rows: tileRows, consume)
        return pipeline.info
    }

    /// A transient gesture frame. Evaluate the full colour and geometry
    /// pipeline at the pixel centres without building a minification pyramid.
    /// Only the settled render is suitable for histograms or the library.
    package static func interactive(_ request: RenderRequest) throws -> RenderedPixels {
        guard case .thumbnail = request.target else { throw RenderError.invalidSettings }
        let pipeline = try Pipeline(request)
        return try encode(pipeline.plan.width, pipeline.plan.height, .displayP3, .eight) {
            pipeline.preview($0, $1, draft: true)
        }
    }

    public static func render(_ request: RenderRequest) throws -> RenderResult {
        let pipeline = try Pipeline(request)
        let plan = pipeline.plan
        var data = Data()
        let depth = plan.recipe?.renderBitDepth ?? .eight
        let width = pipeline.artwork?.layout.width ?? pipeline.mount?.canvas.width ?? plan.width
        let height = pipeline.artwork?.layout.height ?? pipeline.mount?.canvas.height ?? plan.height
        data.reserveCapacity(width * height * (depth.rawValue / 2))
        try pipeline.file(rows: 128) { _, tile in data.append(tile.data) }
        let image = RenderedPixels(
            width: width, height: height, colorSpace: plan.recipe?.colorSpace ?? .displayP3,
            bitDepth: depth, data: data)
        var histogram: RenderHistogram?
        var thumbnail: RenderedPixels?
        if case .preview = request.target {
            let display = Display(image)
            histogram = try display.histogram()
            let scale = min(1, 240 / Double(max(image.width, image.height)))
            thumbnail =
                scale == 1
                ? image
                : try display.resized(
                    width: Int(ceil(Double(image.width) * scale)),
                    height: Int(ceil(Double(image.height) * scale)), scale: scale)
        }
        return RenderResult(image: image, info: pipeline.info, histogram: histogram, thumbnail: thumbnail)
    }

    static func encode(
        _ w: Int, _ h: Int, _ space: ExportColorSpace, _ depth: ExportBitDepth,
        flatMaster: Bool = false, linearDNG: Bool = false, read: @Sendable (Int, Int) -> RGB
    ) throws -> RenderedPixels {
        let curve = space == .adobeRGB1998 ? Curve.adobe : Curve.encoding
        @Sendable func channel(_ x: Float) -> Float {
            if space == .adobeRGB1998 && x < 1 / 1024 { return RGBColor.encode(x, space: space) }
            return curve.at(x)
        }
        @Sendable func encoded(_ x: Int, _ y: Int) -> RGB {
            if linearDNG { return (read(x, y) * 0.5).bounded }
            if flatMaster { return read(x, y).bounded }
            let c = RGBColor.fromLinearSRGB(read(x, y), to: space).bounded
            return RGB(channel(c.x), channel(c.y), channel(c.z))
        }
        // Write rows directly into the final byte buffer. The previous path
        // materialized an array of SIMD pixels and copied it into Data, which
        // doubled peak tile memory and made every slider step pay an extra
        // full-frame copy. Each row has a unique destination, so this remains
        // deterministic and bit-identical to the SIMD array path.
        let bytesPerPixel = depth == .eight ? 4 : 8
        var data = Data(count: w * h * bytesPerPixel)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Void in
            guard let base = raw.baseAddress else { return }
            let bytes = MutableBytes(base: base)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = bytes.base.advanced(by: y * w * bytesPerPixel)
                for x in 0..<w {
                    let v = encoded(x, y)
                    let offset = x * bytesPerPixel
                    if depth == .eight {
                        let pixel = row.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
                        let q = (v * 255).rounded(.toNearestOrEven)
                        pixel[0] = UInt8(q.x)
                        pixel[1] = UInt8(q.y)
                        pixel[2] = UInt8(q.z)
                        pixel[3] = 255
                    } else {
                        let q = (v * 65535).rounded(.toNearestOrEven)
                        row.storeBytes(of: UInt16(q.x).littleEndian, toByteOffset: offset, as: UInt16.self)
                        row.storeBytes(of: UInt16(q.y).littleEndian, toByteOffset: offset + 2, as: UInt16.self)
                        row.storeBytes(of: UInt16(q.z).littleEndian, toByteOffset: offset + 4, as: UInt16.self)
                        row.storeBytes(of: UInt16.max, toByteOffset: offset + 6, as: UInt16.self)
                    }
                }
            }
        }
        return RenderedPixels(width: w, height: h, colorSpace: space, bitDepth: depth, data: data)
    }
}
