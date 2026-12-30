import CJNLAVIF
import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// Windows' AVIF path is the same pinned libavif/libaom build used by macOS.
/// WIC remains the independent reader and the JPEG/TIFF/PNG writer.
package enum AVIFEncoder {
    @discardableResult
    package static func export(
        _ input: RenderRequest, to url: URL, recipe: ExportRecipe, metadata: ExportMetadata?, version: String?
    ) throws -> Bool {
        let bits = recipe.resolvedAVIFBitDepth
        var request = input
        // The portable renderer has an 8/16-bit surface contract. AVIF's 10-bit
        // profile quantizes the 16-bit surface in the native codec wrapper.
        if bits == 10 {
            var renderRecipe = recipe
            renderRecipe.bitDepth = .sixteen
            request.target = .export(renderRecipe)
        } else {
            request.target = .export(recipe)
        }
        var width = 0, height = 0
        var pixels = Data()
        let info = try Renderer.streamExport(request, tileRows: 64) { first, tile in
            try Task.checkCancellation()
            guard first == height, tile.width > 0, tile.height > 0 else {
                throw RenderError.invalidImage
            }
            if first == 0 {
                width = tile.width
            }
            guard tile.width == width else { throw RenderError.invalidImage }
            height += tile.height
            guard width <= 16_384, height <= 16_384, Int64(width) * Int64(height) <= 100_000_000 else {
                throw RenderError.invalidImage
            }
            pixels.append(tile.data)
        }
        guard info.fullSize.width == width, info.fullSize.height == height else {
            throw RenderError.invalidImage
        }
        return try writePixels(pixels, width: width, height: height, bits: bits,
                               to: url, recipe: recipe, metadata: metadata, version: version)
    }

    @discardableResult
    package static func writePixels(
        _ pixels: Data, width: Int, height: Int, bits: Int,
        to url: URL, recipe: ExportRecipe, metadata: ExportMetadata?, version: String?
    ) throws -> Bool {
        let bytesPerPixel = bits == 10 ? 8 : 4
        guard width > 0, height > 0, width <= 16_384, height <= 16_384,
              Int64(width) * Int64(height) <= 100_000_000,
              pixels.count == width * height * bytesPerPixel else {
            throw RenderError.invalidImage
        }
        let profile = recipe.outputProfile
        let xmp = metadata.map { Data($0.xmpPacket(version: version).utf8) } ?? Data()
        var output: UnsafeMutablePointer<UInt8>?
        var outputLength = 0
        let status = pixels.withUnsafeBytes { pixels in
            profile.withUnsafeBytes { profile in
                xmp.withUnsafeBytes { xmp in
                    jnl_avif_encode_rgba(
                        pixels.bindMemory(to: UInt8.self).baseAddress,
                        UInt32(width), UInt32(height), Int32(bits), recipe.grayscale == true ? 1 : 0,
                        Float(recipe.jpegQuality),
                        profile.bindMemory(to: UInt8.self).baseAddress, profile.count,
                        nil, 0,
                        xmp.bindMemory(to: UInt8.self).baseAddress, xmp.count,
                        &output, &outputLength
                    )
                }
            }
        }
        guard status == 0, let output, outputLength > 0 else {
            if let output { jnl_avif_free(output) }
            throw WindowsImageDecoderError.invalidDecodedBuffer
        }
        defer { jnl_avif_free(output) }
        try Task.checkCancellation()
        try Data(bytes: output, count: outputLength).write(to: url, options: .atomic)
        return true
    }
}
