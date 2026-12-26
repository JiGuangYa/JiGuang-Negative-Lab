import Foundation
import Testing
@testable import JNLCore

struct ClippingAnalysisTests {
    private func overlay(_ pixels: [[UInt8]], width: Int, rowBytes: Int? = nil) -> (pixels: [UInt8], summary: ClippingSummary) {
        let stride = rowBytes ?? width * 4
        var bytes = [UInt8]()
        for row in 0..<(pixels.count / width) {
            var line = pixels[row * width..<(row + 1) * width].flatMap { $0 }
            line += [UInt8](repeating: 99, count: stride - line.count)
            bytes += line
        }
        return bytes.withUnsafeBytes {
            ClippingAnalysis.overlay(rgba: $0, width: width, height: pixels.count / width, rowBytes: stride)
        }
    }

    @Test func zonesSeparateASingleChannelFromLostDetail() {
        #expect(ClippingAnalysis.zone(red: 255, green: 254, blue: 254) == .highlight)
        #expect(ClippingAnalysis.zone(red: 255, green: 180, blue: 90) == .highlightChannel)
        #expect(ClippingAnalysis.zone(red: 253, green: 253, blue: 253) == .none)
        #expect(ClippingAnalysis.zone(red: 0, green: 1, blue: 0) == .shadow)
        #expect(ClippingAnalysis.zone(red: 0, green: 40, blue: 30) == .shadowChannel)
        #expect(ClippingAnalysis.zone(red: 2, green: 2, blue: 2) == .none)
        // Saturated pigment touches both ends; the highlight wins.
        #expect(ClippingAnalysis.zone(red: 255, green: 0, blue: 0) == .highlightChannel)
    }

    @Test func overlayIgnoresPaddingAndTransparentSurrounds() {
        let white: [UInt8] = [255, 255, 255, 255], black: [UInt8] = [0, 0, 0, 255]
        let gray: [UInt8] = [128, 128, 128, 255], empty: [UInt8] = [0, 0, 0, 0]
        let result = overlay([white, gray, black, empty, [255, 90, 90, 255], gray], width: 3, rowBytes: 20)
        #expect(result.pixels.count == 24)
        #expect(result.pixels[3] == ClippingAnalysis.fullOpacity)
        #expect(result.pixels[0] > result.pixels[2])
        #expect(Array(result.pixels[4..<8]) == [0, 0, 0, 0])
        #expect(result.pixels[10] > result.pixels[8])
        #expect(Array(result.pixels[12..<16]) == [0, 0, 0, 0])
        #expect(result.pixels[19] == ClippingAnalysis.channelOpacity)
        // Associated alpha never exceeds its own coverage.
        for i in stride(from: 0, to: 24, by: 4) { #expect(result.pixels[i..<i + 3].allSatisfy { $0 <= result.pixels[i + 3] }) }
        #expect(result.summary == ClippingSummary(highlights: 0.4, blownHighlights: 0.2, shadows: 0.2, blockedShadows: 0.2))
    }

    @Test func malformedBuffersProduceNoWarning() {
        let bytes = [UInt8](repeating: 255, count: 12)
        let summary = bytes.withUnsafeBytes { ClippingAnalysis.summary(rgba: $0, width: 4, height: 4, rowBytes: 16) }
        #expect(summary == .none)
        let huge = [UInt8]().withUnsafeBytes { ClippingAnalysis.overlay(rgba: $0, width: Int.max, height: 1, rowBytes: 0) }
        #expect(huge.pixels.isEmpty && huge.summary == .none)
    }

    @Test func percentagesKeepTracesVisible() {
        #expect([0, 0.0004, 0.0123, 0.4567].map(ClippingSummary.percentage) == ["0%", "<0.1%", "1.2%", "46%"])
    }
}
