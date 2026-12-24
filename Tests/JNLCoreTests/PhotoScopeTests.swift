import Testing
import JNLCore

struct PhotoScopeTests {
    @Test func plotsPositionChannelsAndChroma() {
        let pixels: [UInt8] = [0, 0, 0, 255, 255, 0, 0, 255, 255, 255, 255, 0, 99, 99, 99, 99]
        func plot(_ scope: PhotoScope, _ x: Int, _ y: Int, _ c: Int = 0) -> UInt8 {
            pixels.withUnsafeBytes {
                scope.plot(rgba: $0, width: 3, height: 1, rowBytes: 16)[(288 * y + x) * 4 + c]
            }
        }
        #expect(plot(.waveform, 0, 95) == 76)
        #expect(plot(.waveform, 96, 75) == 76)
        #expect(plot(.waveform, 192, 0) < 76)
        #expect(plot(.parade, 32, 0) == 76)
        #expect(plot(.parade, 128, 95, 1) == 76)
        #expect(plot(.parade, 224, 95, 2) == 76)
        #expect(plot(.vectorscope, 144, 48) == 76)
        #expect(plot(.vectorscope, 134, 4) == 76)
    }
}
