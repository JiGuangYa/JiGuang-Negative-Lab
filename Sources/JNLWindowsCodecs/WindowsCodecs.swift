import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsImage

/// Preserve the existing on-disk queue diagnostic while new alerts carry
/// structured arguments, including the decoder's unmodified detail.
private struct SourceFailure: StudioMessageError {
    let url: URL
    let underlying: Error

    var notice: StudioMessage {
        if underlying as? WindowsImageDecoderError == .imageTooLarge {
            return StudioMessage("source.tooLarge", "%@", url.lastPathComponent)
        }
        return StudioMessage("source.decode", "%@ %@", url.lastPathComponent, underlying.localizedDescription)
    }

    var errorDescription: String? {
        if underlying as? WindowsImageDecoderError == .imageTooLarge {
            return "source.tooLarge|\(url.lastPathComponent)"
        }
        return "source.decode|\(url.lastPathComponent)|\(underlying.localizedDescription)"
    }
}

/// WIC, Little CMS and LibRaw decoding to top-first linear Float32 sRGB, with
/// the infrared plane, RAW orientation and capture metadata of the original.
package struct WindowsScanDecoder: ScanHeaderReader {
    package init() {}

    package var largestScan: Int? { WindowsImageDecoder.largestScan }

    package func metadata(for url: URL) throws -> ImageMetadata {
        try WindowsImageDecoder.metadata(for: url)
    }

    package func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        try decode(url, orientation: orientation, maxDimension: maxDimension, legacyDNGPreview: false)
    }

    package func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?,
                        legacyDNGPreview: Bool) throws -> DecodedScan {
        // Exercise the first remembered preview before the web workspace is ready.
        let env = ProcessInfo.processInfo.environment
        if env["JNL_E2E"] == "1", env["JNL_DEFAULTS_SUITE"] != nil, env["JNL_E2E_PROVIDER"] == "slowDecode",
           maxDimension != 240 { Thread.sleep(forTimeInterval: 63) }
        // Saved assets pass their own orientation: nil keeps a legacy RAW's
        // double orientation, new imports carry .sensor.
        do {
            let (image, metadata) = try WindowsImageDecoder.decode(
                url: url, maxDimension: maxDimension, rawSourceOrientation: orientation,
                legacyDNGPreview: legacyDNGPreview)
            return DecodedScan(image, metadata: metadata, input: StudioGeometry.isRAW(url)
                ? .raw(lensCorrection: false, preview: true) : .scan)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SourceFailure(url: url, underlying: error)
        }
    }
}

/// Streams the export through WIC into the file the queue reserved, with an
/// embedded ICC profile, catalog XMP and, for JPEG, the original's capture EXIF.
package struct WindowsScanExporter: ScanExporter {
    let version: String

    package init(version: String) { self.version = version }

    package func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                        metadata: ExportMetadata?, sourceURL: URL) throws -> Bool {
        try WindowsImageEncoder.export(request, to: file, recipe: recipe, metadata: metadata,
                                       version: version, sourceURL: sourceURL)
    }

    package func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) throws {
        try WindowsImageEncoder.writeSequence(pixels, to: file, recipe: recipe)
    }

    package func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        try WindowsImageEncoder.jpeg(raster, quality: quality)
    }
}

extension WindowsScanDecoder: ExportProofDecoder {
    package func proof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, LinearImage) {
        try WindowsImageDecoder.proof(jpeg, x: x, y: y)
    }
}
