import AVFoundation
import CoreVideo
import Foundation
import JNLCore
import JNLStudio

/// H.264 through the inbox AVFoundation/VideoToolbox encoder. The stream is
/// consumed one frame at a time so a long roll never builds a second movie in
/// memory.
final class AVFoundationVideoEncoder: @unchecked Sendable, StudioVideoEncoder {
    func encode(
        _ frames: AsyncThrowingStream<SlideshowVideoFrame, Error>,
        settings: SlideshowVideoSettings,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let output = settings.normalized
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: output.width,
            AVVideoHeightKey: output.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(500_000, output.width * output.height * 4),
                AVVideoExpectedSourceFrameRateKey: output.frameRate,
                AVVideoMaxKeyFrameIntervalKey: output.frameRate,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: output.width,
            kCVPixelBufferHeightKey as String: output.height,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw SlideshowVideoError.failed("AVAssetWriter rejected video input") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? SlideshowVideoError.failed("AVAssetWriter could not start") }
        writer.startSession(atSourceTime: .zero)
        var lastTime: Int64 = -1
        var lastEndTime: Int64 = 0
        var frameCount = 0
        do {
            for try await frame in frames {
                try Task.checkCancellation()
                guard frame.raster.width == output.width, frame.raster.height == output.height,
                      frame.presentationTime > lastTime else { throw SlideshowVideoError.invalidOutput }
                lastTime = frame.presentationTime
                lastEndTime = frame.presentationTime + max(1, frame.duration)
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard let pixel = makePixelBuffer(frame.raster, width: output.width, height: output.height) else {
                    throw SlideshowVideoError.invalidOutput
                }
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: frame.presentationTime, timescale: 600)) else {
                    throw writer.error ?? SlideshowVideoError.failed("AVAssetWriter rejected a frame")
                }
                frameCount += 1
            }
            try Task.checkCancellation()
            guard frameCount > 0 else { throw SlideshowVideoError.invalidOutput }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: lastEndTime, timescale: 600))
            let writerBox = UncheckedWriter(writer)
            try await withTaskCancellationHandler {
                try await finish(writerBox.writer)
            } onCancel: {
                writerBox.writer.cancelWriting()
            }
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? SlideshowVideoError.invalidOutput }
            progress(1)
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func makePixelBuffer(_ raster: PrintRaster, width: Int, height: Int) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &pixel)
        guard status == kCVReturnSuccess, let pixel else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        raster.rgba.withUnsafeBufferPointer { source in
            guard let source = source.baseAddress else { return }
            for y in 0..<height {
                let destination = base + y * stride
                let row = source + y * width * 4
                for x in 0..<width {
                    let s = x * 4, d = x * 4
                    destination[d] = row[s + 2]
                    destination[d + 1] = row[s + 1]
                    destination[d + 2] = row[s]
                    destination[d + 3] = 255
                }
            }
        }
        return pixel
    }

    private struct UncheckedWriter: @unchecked Sendable {
        let writer: AVAssetWriter
        init(_ writer: AVAssetWriter) { self.writer = writer }
    }

    private func finish(_ writer: AVAssetWriter) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.finishWriting {
                if let error = writer.error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}
