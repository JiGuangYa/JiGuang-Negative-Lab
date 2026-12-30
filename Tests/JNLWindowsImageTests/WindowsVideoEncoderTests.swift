#if os(Windows)
import CJNLWindowsImage
import Foundation
import JNLCore
import JNLStudio
import JNLWindowsImage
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

    @Test("WindowsVideoEncoder leaves no partial file on failure, cancel, or empty stream")
    func leavesNoPartialFileOnFailureCancelOrEmpty() async throws {
        var settings = SlideshowVideoSettings()
        settings.width = 64; settings.height = 48; settings.frameRate = 24; settings.secondsPerFrame = 1
        let frame0 = PrintRaster(width: 64, height: 48, color: .init(red: 0.2, green: 0.4, blue: 0.6))

        let emptyURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-win-empty-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: emptyURL) }
        let emptyStream = AsyncThrowingStream<SlideshowVideoFrame, Error> { $0.finish() }
        await #expect(throws: Error.self) {
            try await WindowsVideoEncoder().encode(emptyStream, settings: settings, to: emptyURL, progress: { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: emptyURL.path))

        struct MidStreamFailure: Error {}
        let failedURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-win-fail-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: failedURL) }
        let failingStream = AsyncThrowingStream<SlideshowVideoFrame, Error> { continuation in
            continuation.yield(.init(raster: frame0, presentationTime: 0, duration: 25))
            continuation.finish(throwing: MidStreamFailure())
        }
        await #expect(throws: Error.self) {
            try await WindowsVideoEncoder().encode(failingStream, settings: settings, to: failedURL, progress: { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: failedURL.path))

        let cancelURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-win-cancel-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: cancelURL) }
        let (cancelStream, continuation) = AsyncThrowingStream<SlideshowVideoFrame, Error>.makeStream()
        let task = Task {
            try await WindowsVideoEncoder().encode(cancelStream, settings: settings, to: cancelURL, progress: { _ in })
        }
        continuation.yield(.init(raster: frame0, presentationTime: 0, duration: 25))
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        continuation.finish()
        await #expect(throws: Error.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: cancelURL.path))
    }
}
#endif
