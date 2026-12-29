#if os(Windows)
import CJNLWindowsImage
import Foundation
import Testing

@Suite(.serialized)
struct WindowsVideoEncoderTests {
    @Test("Media Foundation writes a silent two-frame H.264 movie")
    func nativeEncoderWritesSyntheticFrames() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let width = 64, height = 48
        var writer: OpaquePointer?
        let path = Array(file.path.utf16) + [0]
        let status = path.withUnsafeBufferPointer {
            jnl_video_create($0.baseAddress, UInt32(width), UInt32(height), 2, &writer)
        }
        #expect(status >= 0)
        guard status >= 0, let writer else { return }
        defer { jnl_video_close(writer) }
        for frame in 0..<2 {
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            for index in 0..<(width * height) {
                rgba[index * 4] = frame == 0 ? 30 : 220
                rgba[index * 4 + 1] = frame == 0 ? 80 : 180
                rgba[index * 4 + 2] = frame == 0 ? 200 : 40
            }
            let result = rgba.withUnsafeBufferPointer {
                jnl_video_write(writer, $0.baseAddress, UInt32($0.count), Int64(frame * 300), 300)
            }
            #expect(result >= 0)
        }
        #expect(jnl_video_commit(writer) >= 0)
        var audio: Int32 = -1, decoded: Int32 = 0
        let probe = path.withUnsafeBufferPointer {
            jnl_video_probe($0.baseAddress, UInt32(width), UInt32(height), 2, &audio, &decoded)
        }
        #expect(probe == 0)
        #expect(audio == 0)
        #expect(decoded == 2)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        #expect(size > 64)
    }
}
#endif
