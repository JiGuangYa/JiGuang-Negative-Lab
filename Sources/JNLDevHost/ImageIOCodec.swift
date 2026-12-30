import CoreGraphics
import Foundation
import ImageIO
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge

struct ImageIODecoder: ScanDecoder {
    let infraredPlane: URL?

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        // Exercise the first remembered preview before the web workspace is ready.
        let env = ProcessInfo.processInfo.environment
        if env["JNL_E2E"] == "1", env["JNL_DEFAULTS_SUITE"] != nil, env["JNL_E2E_PROVIDER"] == "slowDecode",
           maxDimension != 240 { Thread.sleep(forTimeInterval: 2) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImagePipelineError.unsupportedImage(url) }
        let flags: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: orientation != .sensor,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension ?? max(width, height),
            kCGImageSourceShouldAllowFloat: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, flags as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw ImagePipelineError.unsupportedImage(url)
        }
        var pixels = [SIMD4<Float>](repeating: .zero, count: image.width * image.height)
        let format = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        try pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 32, bytesPerRow: image.width * 16, space: space, bitmapInfo: format)
            else { throw ImagePipelineError.renderFailed }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        for i in pixels.indices where pixels[i].w > 0 && pixels[i].w != 1 {
            pixels[i] /= pixels[i].w
        }
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let orientationFlag = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let swapped = (5...8).contains(orientationFlag)
        var metadata = ImageMetadata(pixelWidth: swapped ? height : width, pixelHeight: swapped ? width : height,
            camera: tiff?[kCGImagePropertyTIFFModel] as? String ?? "未知相机",
            lens: exif?[kCGImagePropertyExifLensModel] as? String ?? "未知镜头",
            focalLengthMM: exif?[kCGImagePropertyExifFocalLength] as? Double,
            apertureFNumber: exif?[kCGImagePropertyExifFNumber] as? Double,
            exposureTimeSeconds: exif?[kCGImagePropertyExifExposureTime] as? Double,
            isoSpeed: (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first,
            sourceOrientation: orientationFlag)
        // ImageIO supplies the visible channels. In an isolated dust test,
        // supply the scanner's additional channel from a matching byte plane.
        let infrared = try infraredPlane.map { try Data(contentsOf: $0).map { Float($0) / 255 } }
        metadata.mayHaveInfraredChannel = infrared != nil
        return try DecodedScan(LinearImage(width: image.width, height: image.height, pixels: pixels, infrared: infrared),
                               metadata: metadata)
    }
}

func compressJPEG(_ width: Int, _ height: Int, _ rgba: Data, _ quality: Double) throws -> Data {
    let bytes = NSMutableData()
    let gray = rgba.count == width * height
    guard let provider = CGDataProvider(data: rgba as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: gray ? 8 : 32,
              bytesPerRow: gray ? width : width * 4, space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGBitmapInfo(rawValue: (gray ? CGImageAlphaInfo.none : .noneSkipLast).rawValue), provider: provider,
              decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)
    else { throw RenderError.invalidImage }
    CGImageDestinationAddImage(destination, image,
                               [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw RenderError.invalidFile }
    return bytes as Data
}

extension ImageIODecoder: ExportProofDecoder {
    func proof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, LinearImage) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { throw ExportProofFailure.failed }
        let crop = try ExportProofCrop(width: image.width, height: image.height, x: x, y: y)
        let region = CGRect(x: crop.left, y: crop.top, width: crop.width, height: crop.height)
        guard let tile = image.cropping(to: region) else { throw ExportProofFailure.failed }
        var pixels = [SIMD4<Float>](repeating: .zero, count: crop.width * crop.height)
        let format = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        try pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 32, bytesPerRow: crop.width * 16, space: space, bitmapInfo: format)
            else { throw ExportProofFailure.failed }
            context.draw(tile, in: CGRect(origin: .zero, size: region.size))
        }
        return try (crop, LinearImage(width: crop.width, height: crop.height, pixels: pixels))
    }
}
