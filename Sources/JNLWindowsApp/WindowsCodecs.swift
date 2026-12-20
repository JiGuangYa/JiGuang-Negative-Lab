import CJNLJPEG
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsImage

struct WindowsScanDecoder: ScanDecoder {
    private static let linear = (0...255).map { RGBColor.decode(Float($0) / 255) }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        let scan = try WindowsImageDecoder.decode(url: url)
        let table = Self.linear
        let pixels = scan.pixels.withUnsafeBufferPointer { src in
            (0..<(scan.width * scan.height)).map { index -> SIMD4<Float> in
                let i = index * 4
                return SIMD4(table[Int(src[i])], table[Int(src[i+1])], table[Int(src[i+2])], 1)
            }
        }
        let image = try LinearImage(width: scan.width, height: scan.height, pixels: pixels)
        return DecodedScan(image, metadata: .init(pixelWidth: image.width, pixelHeight: image.height))
    }
}

func compressJPEG(_ width: Int, _ height: Int, _ rgba: Data, _ quality: Double) throws -> Data {
    var bytes: UnsafeMutablePointer<UInt8>?
    var length: UInt32 = 0
    defer { jnl_jpeg_free(bytes) }
    let result = rgba.withUnsafeBytes {
        jnl_jpeg($0.bindMemory(to: UInt8.self).baseAddress, UInt32(width), UInt32(height), Float(quality), &bytes, &length)
    }
    try check(result, "Encode JPEG")
    guard let bytes else { throw RenderError.invalidImage }
    return Data(bytes: bytes, count: Int(length))
}
