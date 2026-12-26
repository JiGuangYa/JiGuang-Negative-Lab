import Testing
import JNLCore

struct DustViewTests {
    @Test func bothPolaritiesFollowSensitivity() {
        let line: [UInt8] = [100, 100, 110, 100, 100, 100, 100, 90, 100, 100]
        let pixels: [UInt8] = line.flatMap { [$0, $0, $0, UInt8(255)] } + [0, 0, 0, 0, 1, 2, 3, 4]
        func view(_ sensitivity: Double) -> [UInt8] {
            pixels.withUnsafeBytes { DustView.overlay(rgba: $0, width: 11, height: 1, rowBytes: 48, sensitivity: sensitivity) }
        }
        let result = view(1)
        #expect(result[8] == 70 && result[28] == 70)
        #expect(result[8] > view(0)[8])
        #expect(result[4] == 0 && result[7] == 255)
        #expect(result[32] == 0 && result[43] == 0)
        let huge = [UInt8]().withUnsafeBytes { DustView.overlay(rgba: $0, width: Int.max, height: 1, rowBytes: 0, sensitivity: 1) }
        #expect(huge.isEmpty)
    }
}
