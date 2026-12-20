import Foundation
import JNLCore

struct Pipeline: Sendable {
    let repairs: Repairs
    let processing: Processing
    let geometry: Geometry
    let plan: OutputPlan
    let info: RenderInfo
    let horizontal,vertical: Lanczos?

    init(_ request: RenderRequest) throws {
        let a = request.adjustments
        guard [a.gamma,a.exposure,a.contrast,a.saturation,a.shadows,a.highlights,a.whites,a.blacks,a.temperature,a.tint]
            .allSatisfy({ $0.isFinite }) else { throw RenderError.invalidSettings }
        var status = RenderStatus()
        if a.colorLookID != nil && request.colorLook == nil { status.record("LUT") }
        if let step = status.missingStep {
            switch request.target {
            case .detail,.export: throw RenderError.missingStep(step)
            default: break
            }
        }
        let scan = try Scan(request)
        repairs = try Repairs(scan,request,spots: a.resolvedHealSpots)
        let analysis = request.isConverted ? try Renderer.analyze(request,scan: scan,refresh: false) : nil
        let aperture = analysis?.effectiveAperture ?? NormalizedRect(x: 0,y: 0,width: 1,height: 1)
        guard aperture.width > 0 && aperture.height > 0 else { throw RenderError.invalidSettings }
        processing = Processing(request,scan: scan,analysis: analysis,aperture: aperture)
        geometry = Geometry(scan,a,aperture,converted: analysis != nil)
        plan = try OutputPlan(geometry,request.target)
        info = RenderInfo(analysis: analysis,crop: geometry.crop,status: status,fullSize: plan.full,
                          rect: plan.rect,targetLongEdge: plan.target,flatFieldRevision: scan.field?.revision)
        if plan.recipe != nil && plan.scale < 1 {
            horizontal = Lanczos(input: geometry.width,output: plan.width,scale: plan.scale)
            vertical = Lanczos(input: geometry.height,output: plan.height,scale: plan.scale,shift: plan.shiftY)
        } else { horizontal = nil; vertical = nil }
    }

    @inline(__always) func process(_ x: Int,_ y: Int) -> RGB {
        processing.apply(repairs.read(x,y),x,y)
    }

    func native(_ x: Int,_ y: Int) -> RGB {
        let g = geometry
        if g.turns == 0 && !g.flip && g.correction.isIdentity {
            return process(Int(g.source.x+g.offsetX)+x,Int(g.source.maxY-g.offsetY)-1-y)
        }
        let (u,v) = g.inverse(Double(x)+0.5,Double(y)+0.5)
        if g.correction.isIdentity { return process(Int(u),Int(v)) }
        let sx = min(g.source.maxX-1,max(g.source.x,u))
        let sy = min(g.source.maxY-1,max(g.source.y,v))
        return bilinear(sx,sy) { process($0,$1) }
    }

    func preview(_ x: Int,_ y: Int) -> RGB {
        if plan.scale == 1 { return native(x,y) }
        var factor = 1
        while Double(factor*2)*plan.scale <= 1 { factor *= 2 }
        let sx = (Double(x)+0.5+plan.shiftX)/(plan.scale*Double(factor))-0.5
        let sy = (Double(y)+0.5+plan.shiftY)/(plan.scale*Double(factor))-0.5
        return bilinear(sx,sy) { i,j in
            var sum = RGB.zero
            for row in 0..<factor {
                let b = min(geometry.height-1,max(0,j*factor+row))
                for column in 0..<factor {
                    sum += native(min(geometry.width-1,max(0,i*factor+column)),b)
                }
            }
            return sum / Float(factor*factor)
        }
    }

    func stream(rows: Int,_ emit: (Int,RenderedPixels) throws -> Void) throws {
        let w = plan.width
        let space = plan.recipe?.colorSpace ?? .displayP3
        let depth = plan.recipe?.bitDepth ?? .eight
        guard rows > 0 else { throw RenderError.invalidRegion }
        for first in stride(from: 0,to: plan.height,by: rows) {
            try Task.checkCancellation()
            let count = min(rows,plan.height-first)
            let strip: [Pixel]?
            if let horizontal, let vertical {
                strip = try Lanczos.strip(horizontal,vertical,first: first,count: count) { x,y in Pixel(native(x,y),1) }
            } else { strip = nil }
            let tile = try Renderer.encode(w,count,space,depth) { x,y in
                if let strip {
                    let v = strip[y*w+x]
                    return RGB(v.x,v.y,v.z)
                }
                return preview(x+plan.startX,y+plan.startY+first)
            }
            try emit(first,tile)
        }
        try Task.checkCancellation()
    }
}

extension Renderer {
    /// The consumer receives successive top-first row bands and may release
    /// each after writing. Errors abort the stream before any further callback.
    @discardableResult
    public static func streamExport(_ request: RenderRequest, tileRows: Int = 128,
                                    _ consume: (Int,RenderedPixels) throws -> Void) throws -> RenderInfo {
        guard case .export = request.target else { throw RenderError.invalidSettings }
        let pipeline = try Pipeline(request)
        try pipeline.stream(rows: tileRows,consume)
        return pipeline.info
    }

    public static func render(_ request: RenderRequest) throws -> RenderResult {
        let pipeline = try Pipeline(request), plan = pipeline.plan
        var data = Data()
        let depth = plan.recipe?.bitDepth ?? .eight
        data.reserveCapacity(plan.width*plan.height*(depth.rawValue/2))
        try pipeline.stream(rows: 128) { _,tile in data.append(tile.data) }
        let image = RenderedPixels(width: plan.width,height: plan.height,colorSpace: plan.recipe?.colorSpace ?? .displayP3,
                                   bitDepth: depth,data: data)
        var histogram: RenderHistogram?, thumbnail: RenderedPixels?
        if case .preview = request.target {
            let display = try materialize(image)
            histogram = try Self.histogram(display)
            let scale = min(1,240/Double(max(image.width,image.height)))
            thumbnail = scale == 1 ? image : try scaledPreview(display,width: Int(ceil(Double(image.width)*scale)),
                                                                height: Int(ceil(Double(image.height)*scale)))
        }
        return RenderResult(image: image,info: pipeline.info,histogram: histogram,thumbnail: thumbnail)
    }

    static func encode(_ w: Int,_ h: Int,_ space: ExportColorSpace,_ depth: ExportBitDepth,
                       read: @Sendable (Int,Int) -> RGB) throws -> RenderedPixels {
        let curve = space == .adobeRGB1998 ? Curve.adobe : Curve.encoding
        @Sendable func channel(_ x: Float) -> Float {
            if space == .adobeRGB1998 && x < 1/1024 { return RGBColor.encode(x,space: space) }
            return curve.at(x)
        }
        @Sendable func encoded(_ x: Int,_ y: Int) -> RGB {
            let c = RGBColor.fromLinearSRGB(read(x,y),to: space).bounded
            return RGB(channel(c.x),channel(c.y),channel(c.z))
        }
        let data: Data
        if depth == .eight {
            let pixels = try parallelRows(w,h) { x,y -> SIMD4<UInt8> in
                let v = (encoded(x,y)*255).rounded(.toNearestOrEven)
                return SIMD4(UInt8(v.x),UInt8(v.y),UInt8(v.z),255)
            }
            data = pixels.withUnsafeBytes { Data($0) }
        } else {
            let pixels = try parallelRows(w,h) { x,y -> SIMD4<UInt16> in
                let v = (encoded(x,y)*65535).rounded(.toNearestOrEven)
                return SIMD4(UInt16(v.x).littleEndian,UInt16(v.y).littleEndian,UInt16(v.z).littleEndian,65535)
            }
            data = pixels.withUnsafeBytes { Data($0) }
        }
        return RenderedPixels(width: w,height: h,colorSpace: space,bitDepth: depth,data: data)
    }

    private static func materialize(_ image: RenderedPixels) throws -> Scan {
        let bytes = [UInt8](image.data)
        let lut = (0...255).map { RGBColor.decode(Float($0)/255) }
        let pixels = try parallelRows(image.width,image.height) { x,y in
            let i = (y*image.width+x)*4
            let p = RGB(lut[Int(bytes[i])],lut[Int(bytes[i+1])],lut[Int(bytes[i+2])])
            return Pixel(p,1)
        }
        // These temporary samples are already in display primaries. Keep the
        // matrix outside the linear interpolation to avoid two gamut changes.
        return try Scan(RenderRequest(source: LinearImage(width: image.width,height: image.height,pixels: pixels)))
    }

    private static func scaledPreview(_ display: Scan,width: Int,height: Int) throws -> RenderedPixels {
        let small = try display.resized(width: width,height: height)
        return try encode(width,height,.displayP3,.eight) { x,y in
            let p = small[y*width+x]
            return RGBColor.linearSRGB(RGB(p.x,p.y,p.z),from: .displayP3)
        }
    }

    private static func histogram(_ display: Scan) throws -> RenderHistogram {
        let pixels = try scaledPreview(display,width: 256,height: 160)
        var counts = [Int](repeating: 0,count: 192)
        pixels.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in stride(from: 0,to: bytes.count,by: 4) {
                for j in 0..<3 { counts[j*64+Int(bytes[i+j])/4] += 1 }
            }
        }
        let maximum = Double(counts.max()!)
        func channel(_ start: Int) -> [Double] { counts[start..<start+64].map { sqrt(Double($0)/maximum) } }
        return RenderHistogram(red: channel(0),green: channel(64),blue: channel(128))
    }
}
