#if os(macOS)
import AVFoundation
import Foundation
import JNLCore
import JNLStudio
@testable import JNLApp
import Testing

@Suite(.serialized)
struct AVFoundationVideoEncoderTests {
    @Test("AVFoundation writes and independently decodes a silent two-frame movie")
    func nativeEncoderAndReader() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        var settings = SlideshowVideoSettings()
        settings.width = 64; settings.height = 48; settings.frameRate = 2; settings.secondsPerFrame = 1
        let frame0 = PrintRaster(width: 64, height: 48, color: .init(red: 0.1, green: 0.2, blue: 0.8))
        let frame1 = PrintRaster(width: 64, height: 48, color: .init(red: 0.8, green: 0.7, blue: 0.1))
        let stream = AsyncThrowingStream<SlideshowVideoFrame, Error> { continuation in
            continuation.yield(.init(raster: frame0, presentationTime: 0, duration: 300))
            continuation.yield(.init(raster: frame1, presentationTime: 300, duration: 300))
            continuation.finish()
        }
        try await AVFoundationVideoEncoder().encode(stream, settings: settings, to: file, progress: { _ in })
        let asset = AVAsset(url: file)
        let tracks = asset.tracks(withMediaType: .video)
        #expect(tracks.count == 1)
        #expect(asset.tracks(withMediaType: .audio).isEmpty)
        #expect(tracks.first?.naturalSize.width == 64)
        #expect(tracks.first?.naturalSize.height == 48)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try #require(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        try reader.start()
        var count = 0
        while output.copyNextSampleBuffer() != nil { count += 1 }
        #expect(count == 2)
    }

    @Test("AVFoundation leaves no partial file when cancelled, failing, or empty")
    func leavesNoPartialFileOnFailureCancelOrEmpty() async throws {
        var settings = SlideshowVideoSettings()
        settings.width = 64; settings.height = 48; settings.frameRate = 24; settings.secondsPerFrame = 1
        let frame0 = PrintRaster(width: 64, height: 48, color: .init(red: 0.2, green: 0.4, blue: 0.6))

        // 1. Empty (0-frame) stream must throw and leave no output file.
        let emptyURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-video-empty-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: emptyURL) }
        let emptyStream = AsyncThrowingStream<SlideshowVideoFrame, Error> { $0.finish() }
        await #expect(throws: Error.self) {
            try await AVFoundationVideoEncoder().encode(emptyStream, settings: settings, to: emptyURL, progress: { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: emptyURL.path), "0-frame stream must not leave an empty MP4")

        // 2. Mid-stream error must leave no partial file.
        struct MidStreamFailure: Error {}
        let failedURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-video-fail-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: failedURL) }
        let failingStream = AsyncThrowingStream<SlideshowVideoFrame, Error> { continuation in
            continuation.yield(.init(raster: frame0, presentationTime: 0, duration: 25))
            continuation.finish(throwing: MidStreamFailure())
        }
        await #expect(throws: Error.self) {
            try await AVFoundationVideoEncoder().encode(failingStream, settings: settings, to: failedURL, progress: { _ in })
        }
        #expect(!FileManager.default.fileExists(atPath: failedURL.path), "failed encode must not leave a partial MP4")

        // 3. Cancelled encode must leave no partial file.
        let cancelURL = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-video-cancel-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: cancelURL) }
        let (cancelStream, continuation) = AsyncThrowingStream<SlideshowVideoFrame, Error>.makeStream()
        let task = Task {
            try await AVFoundationVideoEncoder().encode(cancelStream, settings: settings, to: cancelURL, progress: { _ in })
        }
        continuation.yield(.init(raster: frame0, presentationTime: 0, duration: 25))
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        continuation.finish()
        await #expect(throws: Error.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: cancelURL.path), "cancelled encode must not leave a partial MP4")
    }
}
#endif
