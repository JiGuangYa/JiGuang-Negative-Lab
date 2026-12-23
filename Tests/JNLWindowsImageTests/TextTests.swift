import JNLCore
import JNLWindowsImage
import Testing

@Suite struct WindowsTextTests {
    @Test func captionsAreSmoothAndMeasured() throws {
        let text = WindowsTextRasterizer()
        let plain = try #require(text.mask("Kodak Portra 400", size: 24, emphasized: false))
        let strong = try #require(text.mask("Kodak Portra 400", size: 24, emphasized: true))
        #expect(plain.width > 120 && plain.width < 300 && (24...40).contains(plain.height))
        #expect(plain.ascent < plain.height && strong.width > plain.width)
        // Real greys, not a one-bit mask, also at sizes GDI leaves jagged.
        #expect(plain.coverage.contains { (40...215).contains($0) } && plain.coverage.contains(255))
        let large = try #require(text.mask("Aa", size: 400, emphasized: false))
        #expect(large.coverage.contains { (40...215).contains($0) })
        // Chinese roll names use the linked interface font.
        let chinese = try #require(text.mask("镰仓海岸", size: 32, emphasized: true))
        #expect(chinese.width >= 110 && chinese.coverage.contains(255))
        #expect(text.mask("", size: 24, emphasized: false) == nil && text.mask("A", size: .nan, emphasized: false) == nil)
        let fitted = try #require(text.mask("Kodak Portra 400", size: 24, emphasized: false, fitting: 60))
        #expect(fitted.width <= 60 && fitted.width > 50)
    }
}
