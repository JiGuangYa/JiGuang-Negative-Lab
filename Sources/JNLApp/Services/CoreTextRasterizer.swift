import CoreGraphics
import CoreText
import Foundation
import JNLCore

/// Captions in the system font. The development host uses this file too.
struct CoreTextRasterizer: TextRasterizer {
    func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
        guard size.isFinite, size > 0, size <= 2_000, !text.isEmpty,
              let font = CTFontCreateUIFontForLanguage(emphasized ? .emphasizedSystem : .system, size, nil)
        else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let width = Int(advance.rounded(.up)), above = Int(ascent.rounded(.up)), below = Int(descent.rounded(.up))
        guard width > 0, width <= 32_768, above + below > 0 else { return nil }
        let height = above + below
        var coverage = [UInt8](repeating: 0, count: width * height)
        let drawn = coverage.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.setShouldSmoothFonts(false)
            context.textPosition = CGPoint(x: 0, y: below)
            CTLineDraw(line, context)
            return true
        }
        return drawn ? TextMask(width: width, height: height, ascent: above, coverage: coverage) : nil
    }
}
