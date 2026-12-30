#if canImport(CJNLAVIF)
import CJNLAVIF
import CoreImage
import Foundation
import JNLCore
import JNLStudio

/// The only AVIF implementation used by the Mac host. libavif and libaom are
/// statically linked through CJNLAVIF, so this adapter never asks ImageIO or a
/// machine-local codec to encode user data.
enum AVIFEncoder {
    static func write(
        _ image: CIImage,
        context: CIContext,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?,
        colorSpace: CGColorSpace
    ) throws -> Bool {
        try Task.checkCancellation()
        let bits = recipe.resolvedAVIFBitDepth
        let gray = recipe.grayscale == true
        let format: CIFormat = gray ? (bits == 10 ? .L16 : .L8) : (bits == 10 ? .RGBA16 : .RGBA8)
        guard let cg = context.createCGImage(image, from: image.extent, format: format,
                                             colorSpace: colorSpace, deferred: false),
              let provider = cg.dataProvider,
              let raw = provider.data else { throw ImagePipelineError.renderFailed }
        let width = cg.width, height = cg.height
        let bytesPerSample = bits == 10 ? 2 : 1
        let sourceChannels = gray ? 1 : 4
        let sourceRowBytes = width * sourceChannels * bytesPerSample
        let rowBytes = width * 4 * bytesPerSample
        guard cg.bytesPerRow >= sourceRowBytes, CFDataGetLength(raw) >= cg.bytesPerRow * height else {
            throw ImagePipelineError.renderFailed
        }
        var pixels = Data(count: rowBytes * height)
        try pixels.withUnsafeMutableBytes { destination in
            guard let target = destination.baseAddress else { throw ImagePipelineError.renderFailed }
            let source = CFDataGetBytePtr(raw)!
            for y in 0..<height {
                if y.isMultiple(of: 64) { try Task.checkCancellation() }
                let sourceRow = source + y * cg.bytesPerRow
                let targetRow = target.advanced(by: y * rowBytes)
                if gray {
                    for x in 0..<width {
                        let sample = sourceRow.advanced(by: x * bytesPerSample)
                        let pixel = targetRow.advanced(by: x * 4 * bytesPerSample)
                        for channel in 0..<3 {
                            pixel.advanced(by: channel * bytesPerSample)
                                .copyMemory(from: sample, byteCount: bytesPerSample)
                        }
                        if bits == 10 {
                            pixel.advanced(by: 3 * bytesPerSample)
                                .assumingMemoryBound(to: UInt16.self).pointee = UInt16.max
                        } else {
                            pixel.advanced(by: 3).assumingMemoryBound(to: UInt8.self).pointee = 255
                        }
                    }
                } else {
                    targetRow.copyMemory(from: sourceRow, byteCount: rowBytes)
                }
            }
        }
        // Grayscale AVIF encodes neutral YUV 4:4:4 for WIC compatibility, so
        // attach the matching 3-channel sRGB profile (identical TRC to ICCProfile.gray).
        let profile = gray ? ICCProfile.data(for: .sRGB) : recipe.outputProfile
        let xmp = metadata.map {
            Data($0.xmpPacket(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).utf8)
        } ?? Data()
        var output: UnsafeMutablePointer<UInt8>?
        var outputLength = 0
        let status = pixels.withUnsafeBytes { pixels in
            profile.withUnsafeBytes { profile in
                xmp.withUnsafeBytes { xmp in
                    jnl_avif_encode_rgba(
                        pixels.bindMemory(to: UInt8.self).baseAddress,
                        UInt32(width), UInt32(height), Int32(bits), gray ? 1 : 0, Float(recipe.jpegQuality),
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
            throw ImagePipelineError.renderFailed
        }
        defer { jnl_avif_free(output) }
        try Task.checkCancellation()
        let data = Data(bytes: output, count: outputLength)
        try data.write(to: destination, options: .atomic)
        return true
    }
}

#else
import Foundation
import JNLCore
import JNLStudio
final class AVIFEncoder {
    static func write(_ image: Any, context: Any, to destination: URL, recipe: ExportRecipe, metadata: ExportMetadata?, colorSpace: Any) throws -> Bool { throw ImagePipelineError.renderFailed }
}
#endif
