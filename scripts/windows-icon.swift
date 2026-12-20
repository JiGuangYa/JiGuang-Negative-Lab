// Run with swift scripts/windows-icon.swift from the repository root on macOS.
import Foundation
import ImageIO
import UniformTypeIdentifiers

let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: "Support/JNLIcon.icns") as CFURL, nil)!
let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
var directory = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var images = Data()
for size in sizes {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: size
    ]
    let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)!
    precondition(image.width == size && image.height == size)
    let png = NSMutableData()
    let encoder = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(encoder, image, nil)
    precondition(CGImageDestinationFinalize(encoder))
    let side = UInt8(truncatingIfNeeded: size) // ICO represents 256 with zero.
    directory.append(contentsOf: [side, side, 0, 0, 1, 0, 32, 0])
    for field in [png.length, 6 + sizes.count * 16 + images.count] {
        withUnsafeBytes(of: UInt32(field).littleEndian) { directory.append(contentsOf: $0) }
    }
    images.append(png as Data)
}
try (directory + images).write(to: URL(fileURLWithPath: "packaging/windows/JNL.ico"))
