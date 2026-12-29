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
}
#endif
