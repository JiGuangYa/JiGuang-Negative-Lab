import CJNLWindowsImage
import Foundation
import JNLCore
import JNLRender
import JNLStudio

package enum WindowsImageEncoder {
    /// Write to the queue's exclusively reserved staging path. The queue owns
    /// publication, cancellation cleanup and the warning for skipped metadata.
    @discardableResult
    package static func export(
        _ request: RenderRequest, to url: URL, recipe: ExportRecipe, metadata: ExportMetadata? = nil,
        version: String? = nil, sourceURL: URL? = nil
    ) throws -> Bool {
        let recipe = recipe.normalized
        if recipe.format == .avif {
            let metadata = recipe.embedded(metadata)
            return try AVIFEncoder.export(
                request, to: url, recipe: recipe.forOutput(request.adjustments,
                                                            isConverted: request.isConverted && !request.isSlide,
                                                            hasColorLook: request.colorLook != nil),
                metadata: metadata, version: version
            )
        }
        return try encode(request, to: url, recipe: recipe, metadata: metadata, version: version,
                   kind: recipe.format == .jpeg ? 0 : 1, sourceURL: sourceURL)
    }

    /// PNG isn't a shared recipe case. Reuse TIFF's depth and gamut policy.
    @discardableResult
    package static func png(
        _ request: RenderRequest, to url: URL, bitDepth: ExportBitDepth, colorSpace: ExportColorSpace,
        metadata: ExportMetadata? = nil, version: String? = nil
    ) throws -> Bool {
        let recipe = ExportRecipe(format: .tiff, bitDepth: bitDepth, colorSpace: colorSpace)
        return try encode(request, to: url, recipe: recipe, metadata: metadata, version: version, kind: 2)
    }

    /// A composed page, compressed through a private temporary file.
    package static func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file, options: .withoutOverwriting)
        let profile = ICCProfile.data(for: .sRGB)
        var writer: OpaquePointer?
        func check(_ status: Int32) throws {
            if status < 0 { throw WindowsImageDecoderError.windowsImagingFailure(status) }
        }
        do {
            defer { jnl_writer_close(writer) }
            try check(file.path.withCString(encodedAs: UTF16.self) { path in
                profile.withUnsafeBytes { bytes in
                    jnl_writer_create(path, 0, UInt32(raster.width), UInt32(raster.height), 8, 0, Float(quality), 72,
                                      bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count), &writer)
                }
            })
            let rows = 64
            try raster.rgba.withUnsafeBufferPointer { pixels in
                for first in stride(from: 0, to: raster.height, by: rows) {
                    try Task.checkCancellation()
                    try check(jnl_writer_write(writer, pixels.baseAddress! + first * raster.width * 4,
                                               UInt32(min(rows, raster.height - first))))
                }
            }
            try check(jnl_writer_commit(writer))
        }
        return try Data(contentsOf: file)
    }

    private static func encode(
        _ input: RenderRequest, to url: URL, recipe: ExportRecipe, metadata: ExportMetadata?,
        version: String?, kind: Int32, sourceURL: URL? = nil
    ) throws -> Bool {
        var request = input
        let recipe = recipe.forOutput(input.adjustments, isConverted: input.isConverted && !input.isSlide, hasColorLook: input.colorLook != nil)
        let gray = recipe.grayscale == true
        request.target = .export(recipe)
        let rows = 64
        var writer: OpaquePointer?
        var catalog = recipe.embedded(metadata)
        let dated = catalog?.originalTime != nil
        let camera = try (kind == 0 || (kind == 1 && dated) ? sourceURL : nil).map { try CameraEXIF(source: $0) }
        if dated, let scan = camera?.scanTime { catalog?.digitizedAt = scan }
        if recipe.isLinearDNG {
            return try LinearDNG.write(to: url, source: sourceURL, recipe: recipe, metadata: catalog, version: version) { append in
                try Renderer.streamExport(request, tileRows: rows) { y, tile in
                    try append(y, tile.width, tile.height, tile.data)
                }
            }
        }
        let profile = recipe.outputProfile
        var exif = Data()
        func check(_ status: Int32) throws {
            // These HRESULTs come specifically from writing the destination.
            // Preserve the underlying storage fault for the shared queue.
            switch UInt32(bitPattern: status) {
            case 0x8003_0070, 0x8007_0070, 0x8007_0027: throw CocoaError(.fileWriteOutOfSpace)
            case 0x8003_0005, 0x8007_0005, 0x8007_0013: throw CocoaError(.fileWriteNoPermission)
            default:
                if status < 0 { throw WindowsImageDecoderError.windowsImagingFailure(status) }
            }
        }
        func start(_ width: Int, _ height: Int) throws {
            guard width <= Int(UInt32.max) / 8 / rows, height <= Int(UInt32.max) else {
                throw RenderError.invalidImage
            }
            let resolution = recipe.pixelsPerInch(width: width, height: height)
            if kind == 0, let camera = camera ?? (dated ? CameraEXIF() : nil) {
                exif = camera.segment(width: width, height: height, colorSpace: recipe.colorSpace,
                                      catalog: catalog, version: version, gray: gray, resolution: resolution)
            }
            try check(WindowsFile.withCodecPath(url) { path in
                profile.withUnsafeBytes { bytes in
                    jnl_writer_create(path, kind, UInt32(width), UInt32(height), Int32(recipe.bitDepth.rawValue),
                                      gray ? 1 : 0, Float(recipe.jpegQuality), Double(resolution ?? 72), bytes.bindMemory(to: UInt8.self).baseAddress,
                                      UInt32(bytes.count), &writer)
                }
            })
        }
        func write(_ data: Data, _ count: Int) throws {
            try check(data.withUnsafeBytes {
                jnl_writer_write(writer, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(count))
            })
        }
        do {
            defer { jnl_writer_close(writer) }
            let a = input.adjustments
            if request.sourceCrop == nil && a.crop == nil && !a.hasGeometryCorrection &&
                (a.preserveSprockets || !request.isConverted) && recipe.maxLongEdge == nil && recipe.printSize == nil && recipe.frame == nil {
                let turned = (a.rotationQuarterTurns ?? 0) % 2 != 0
                let height = turned ? input.source.width : input.source.height
                var next = 0
                try Renderer.streamExport(request, tileRows: rows) { first, band in
                    if first == 0 { try start(band.width, height) }
                    guard first == next, first + band.height <= height else { throw RenderError.invalidImage }
                    try write(band.data, band.height)
                    next += band.height
                }
                guard next == height else { throw RenderError.invalidImage }
            } else {
                // WIC needs height before the first row. When a new aperture or
                // geometry determines it, streamExport reveals it only on return.
                // Spool once, with bounded memory and no second development pass.
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data().write(to: file, options: .withoutOverwriting)
                defer { try? FileManager.default.removeItem(at: file) }
                let spool = try FileHandle(forUpdating: file)
                defer { try? spool.close() }
                let info = try Renderer.streamExport(request, tileRows: rows) { _, band in
                    try spool.write(contentsOf: band.data)
                }
                let size = info.fullSize
                try start(size.width, size.height)
                try spool.seek(toOffset: 0)
                for first in stride(from: 0, to: size.height, by: rows) {
                    try Task.checkCancellation()
                    let n = min(rows, size.height - first)
                    let length = size.width * n * (recipe.bitDepth.rawValue / 2)
                    guard let data = try spool.read(upToCount: length), data.count == length else {
                        throw RenderError.invalidImage
                    }
                    try write(data, n)
                }
            }
            try check(jnl_writer_commit(writer))
        }
        try Task.checkCancellation()
        let packet = catalog.map { XMP.packet($0, version: version) }
        guard recipe.isFlatMaster || packet != nil || !exif.isEmpty || kind == 2 else { return true }
        let written = try XMP.embed(packet ?? Data(), at: url, kind: kind, exif: exif, dates: catalog,
                                    fields: [(270, recipe.imageDescription), (315, catalog?.creator), (33432, catalog?.rights)])
        if recipe.isFlatMaster && !written { throw RenderError.invalidImage }
        return written
    }
    /// A finished strip has no donor of camera EXIF or catalogue metadata.
    package static func writeSequence(_ pixels: SequencePixels, to url: URL, recipe: ExportRecipe) throws {
        if recipe.format == .avif {
            let bytesPerPixel = pixels.depth == .sixteen ? 8 : 4
            let denominator: Float = pixels.depth == .sixteen ? 65535 : 255
            var request = RenderRequest(
                source: try LinearImage(width: pixels.width, height: pixels.height,
                                       pixels: pixels.data.withUnsafeBytes { bytes in
                                           (0..<(pixels.width * pixels.height)).map { i in
                                               let offset = i * bytesPerPixel
                                               return SIMD4<Float>(
                                                   pixels.depth == .sixteen ? Float(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) / denominator : Float(bytes[offset]) / denominator,
                                                   pixels.depth == .sixteen ? Float(bytes.loadUnaligned(fromByteOffset: offset + 2, as: UInt16.self)) / denominator : Float(bytes[offset + 1]) / denominator,
                                                   pixels.depth == .sixteen ? Float(bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt16.self)) / denominator : Float(bytes[offset + 2]) / denominator,
                                                   1
                                               )
                                           }
                                       }), target: .export(recipe))
            _ = try AVIFEncoder.export(request, to: url, recipe: recipe, metadata: nil, version: nil)
            return
        }
        _ = try write(to: url, recipe: recipe, metadata: nil, version: nil, kind: recipe.format == .jpeg ? 0 : 1,
                      sourceURL: nil) { start, write, rows in
            try start(pixels.width, pixels.height)
            for first in stride(from: 0, to: pixels.height, by: rows) {
                try Task.checkCancellation()
                let tile = RenderedPixels(pixels, colorSpace: recipe.colorSpace, rows: first..<min(first + rows, pixels.height))
                try write(tile.data, tile.height)
            }
        }
    }

    private static func write(
        to url: URL, recipe: ExportRecipe, metadata: ExportMetadata?, version: String?, kind: Int32, sourceURL: URL?,
        render: ((Int, Int) throws -> Void, (Data, Int) throws -> Void, Int) throws -> Void
    ) throws -> Bool {
        let gray = recipe.grayscale == true
        let profile = recipe.outputProfile
        let rows = 64
        var writer: OpaquePointer?
        var catalog = recipe.embedded(metadata)
        let dated = catalog?.originalTime != nil
        let camera = try (kind == 0 || (kind == 1 && dated) ? sourceURL : nil).map { try CameraEXIF(source: $0) }
        if dated, let scan = camera?.scanTime { catalog?.digitizedAt = scan }
        var exif = Data()
        func check(_ status: Int32) throws {
            // These HRESULTs come specifically from writing the destination.
            // Preserve the underlying storage fault for the shared queue.
            switch UInt32(bitPattern: status) {
            case 0x8003_0070, 0x8007_0070, 0x8007_0027: throw CocoaError(.fileWriteOutOfSpace)
            case 0x8003_0005, 0x8007_0005, 0x8007_0013: throw CocoaError(.fileWriteNoPermission)
            default:
                if status < 0 { throw WindowsImageDecoderError.windowsImagingFailure(status) }
            }
        }
        func start(_ width: Int, _ height: Int) throws {
            guard width <= Int(UInt32.max) / 8 / rows, height <= Int(UInt32.max) else {
                throw RenderError.invalidImage
            }
            let resolution = recipe.pixelsPerInch(width: width, height: height)
            if kind == 0, let camera = camera ?? (dated ? CameraEXIF() : nil) {
                exif = camera.segment(width: width, height: height, colorSpace: recipe.colorSpace,
                                      catalog: catalog, version: version, gray: gray, resolution: resolution)
            }
            try check(WindowsFile.withCodecPath(url) { path in
                profile.withUnsafeBytes { bytes in
                    jnl_writer_create(path, kind, UInt32(width), UInt32(height), Int32(recipe.bitDepth.rawValue),
                                      gray ? 1 : 0, Float(recipe.jpegQuality), Double(resolution ?? 72), bytes.bindMemory(to: UInt8.self).baseAddress,
                                      UInt32(bytes.count), &writer)
                }
            })
        }
        func write(_ data: Data, _ count: Int) throws {
            try check(data.withUnsafeBytes {
                jnl_writer_write(writer, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(count))
            })
        }
        do {
            defer { jnl_writer_close(writer) }
            try render(start, write, rows)
            try check(jnl_writer_commit(writer))
        }
        try Task.checkCancellation()
        let packet = catalog.map { XMP.packet($0, version: version) }
        guard recipe.isFlatMaster || packet != nil || !exif.isEmpty || kind == 2 else { return true }
        let written = try XMP.embed(packet ?? Data(), at: url, kind: kind, exif: exif, dates: catalog,
                                    fields: [(270, recipe.imageDescription), (315, catalog?.creator), (33432, catalog?.rights)])
        if recipe.isFlatMaster && !written { throw RenderError.invalidImage }
        return written
    }
}
