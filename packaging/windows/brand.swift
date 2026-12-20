// Run from the checkout root with swift packaging/windows/brand.swift.
// Render Inno's 2x wizard strips directly from JNL's shipping icon.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: "Support/JNLIcon.icns") as CFURL, nil)!
let icon = CGImageSourceCreateThumbnailAtIndex(source, 0, [
    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512
] as CFDictionary)!
for (name, width, height) in [("Wizard", 328, 628), ("Mark", 110, 110)] {
    let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    if width == height {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(icon, in: CGRect(x: 0, y: 0, width: width, height: height))
    } else {
        let gradient = CGGradient(colorsSpace: rgb, colors: [
            CGColor(red: 0.05, green: 0.06, blue: 0.11, alpha: 1),
            CGColor(red: 0.23, green: 0.16, blue: 0.20, alpha: 1),
            CGColor(red: 0.91, green: 0.53, blue: 0.32, alpha: 1)
        ] as CFArray, locations: [0, 0.62, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 210, y: 628),
                                   end: CGPoint(x: 48, y: 0), options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
        context.setFillColor(CGColor(gray: 1, alpha: 0.23))
        for x in [14, 298] {
            for y in stride(from: 10, through: 610, by: 32) {
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 16, height: 12),
                                       cornerWidth: 3, cornerHeight: 3, transform: nil))
                context.fillPath()
            }
        }
        context.draw(icon, in: CGRect(x: 38, y: 238, width: 252, height: 252))
    }
    let path = URL(fileURLWithPath: "packaging/windows/\(name).bmp")
    let file = CGImageDestinationCreateWithURL(path as CFURL, UTType.bmp.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(file))
}
