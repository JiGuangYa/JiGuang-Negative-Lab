import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsImage

/// The shared store forwards localizedDescription in both the selection
/// failure and the request error. Resolve the key in the web catalog, where
/// the selected language is known. Windows file names cannot contain '|'.
private struct SourceFailure: LocalizedError {
    let url: URL
    let underlying: Error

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

    package func metadata(for url: URL) throws -> ImageMetadata {
        try WindowsImageDecoder.metadata(for: url)
    }

    package func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        // Exercise the first remembered preview before the web workspace is ready.
        let env = ProcessInfo.processInfo.environment
        if env["JNL_E2E"] == "1", env["JNL_DEFAULTS_SUITE"] != nil, env["JNL_E2E_PROVIDER"] == "slowDecode",
           maxDimension != 240 { Thread.sleep(forTimeInterval: 63) }
        // Saved assets pass their own orientation: nil keeps a legacy RAW's
        // double orientation, new imports carry .sensor.
        do {
            let (image, metadata) = try WindowsImageDecoder.decode(
                url: url, maxDimension: maxDimension, rawSourceOrientation: orientation)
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
}
