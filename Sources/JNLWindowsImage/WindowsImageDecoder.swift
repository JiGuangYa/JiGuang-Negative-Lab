import CJNLWindowsImage
import Foundation
import JNLCore

public enum WindowsImageDecoderError: LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case windowsImagingFailure(Int32)
    case invalidDecodedBuffer
    case imageTooLarge

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .windowsImagingFailure(let code):
            let hexadecimal = String(format: "0x%08X", UInt32(bitPattern: code))
            return "Windows Imaging Component failed with HRESULT \(hexadecimal)"
        case .imageTooLarge:
            return "Image exceeds the safe working memory limit"
        case .invalidDecodedBuffer:
            return "Windows Imaging Component returned an invalid RGBA buffer"
        }
    }
}

public enum WindowsImageDecoder {
    public static let builtInExtensions: Set<String> = [
        "bmp", "dds", "gif", "ico", "jfif", "jpeg", "jpg", "jxr",
        "png", "tif", "tiff", "wdp"
    ]

    public static let extensionCodecCandidates: Set<String> = [
        "arw", "cr2", "cr3", "dng", "heic", "heif", "nef", "orf",
        "raf", "rw2", "webp", "nrw", "pef", "avif"
    ]

    public static func decode(url: URL) throws -> RGBA8Image {
        try decode(path: url.path)
    }

    public static func decode(path: String) throws -> RGBA8Image {
        var decodedPixels: UnsafeMutablePointer<UInt8>?
        var width: UInt32 = 0
        var height: UInt32 = 0
        var length = 0

        let result = path.withCString { pathPointer in
            jnl_wic_decode_rgba8(
                pathPointer,
                &decodedPixels,
                &width,
                &height,
                &length
            )
        }
        guard result == 0 else {
            throw WindowsImageDecoderError.windowsImagingFailure(result)
        }
        guard let decodedPixels,
              width > 0,
              height > 0,
              length == Int(width) * Int(height) * 4
        else {
            if let decodedPixels {
                jnl_wic_free(decodedPixels)
            }
            throw WindowsImageDecoderError.invalidDecodedBuffer
        }
        defer { jnl_wic_free(decodedPixels) }

        return try RGBA8Image(
            width: Int(width),
            height: Int(height),
            pixels: Array(UnsafeBufferPointer(start: decodedPixels, count: length))
        )
    }
}
