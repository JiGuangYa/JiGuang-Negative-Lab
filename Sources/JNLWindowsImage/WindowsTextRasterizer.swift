import CJNLWindowsImage
import JNLCore

/// Captions in Segoe UI, for gallery margins and contact sheets.
package struct WindowsTextRasterizer: TextRasterizer {
    package init() {}

    package func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var width: UInt32 = 0, height: UInt32 = 0, ascent: UInt32 = 0
        let line = Array(text.utf16)
        let status = line.withUnsafeBufferPointer {
            jnl_text_mask($0.baseAddress, UInt32($0.count), size, emphasized ? 1 : 0, &bytes, &width, &height, &ascent)
        }
        guard status >= 0, let bytes else { return nil }
        defer { jnl_text_free(bytes) }
        let coverage = Array(UnsafeBufferPointer(start: bytes, count: Int(width) * Int(height)))
        return TextMask(width: Int(width), height: Int(height), ascent: Int(ascent), coverage: coverage)
    }
}
