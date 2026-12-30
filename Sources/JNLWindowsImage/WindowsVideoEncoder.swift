#if os(Windows)
import CJNLWindowsImage
import Foundation
import JNLCore
import JNLStudio

/// Windows 11 inbox Media Foundation H.264 sink writer. The C++ adapter keeps
/// all COM and Media Foundation types out of shared Swift modules.
package final class WindowsVideoEncoder: @unchecked Sendable, StudioVideoEncoder {
    package init() {}

    package func encode(
        _ frames: AsyncThrowingStream<SlideshowVideoFrame, Error>,
        settings: SlideshowVideoSettings,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let output = settings.normalized
        var writer: OpaquePointer?
        let status = WindowsFile.withCodecPath(destination) { path in
            jnl_video_create(path, UInt32(output.width), UInt32(output.height), UInt32(output.frameRate), &writer)
        }
        guard status >= 0, let writer else {
            throw SlideshowVideoError.failed("Media Foundation could not start (0x\(String(UInt32(bitPattern: status), radix: 16)))")
        }
        var closed = false
        var committed = false
        func closeWriter() {
            if !closed {
                jnl_video_close(writer)
                closed = true
            }
        }
        defer {
            closeWriter()
            if !committed {
                try? FileManager.default.removeItem(atPath: WindowsFile.accessPath(destination))
            }
        }
        var last: Int64 = -1
        var frameCount = 0
        for try await frame in frames {
            try Task.checkCancellation()
            guard frame.raster.width == output.width, frame.raster.height == output.height,
                  frame.presentationTime > last else { throw SlideshowVideoError.invalidOutput }
            last = frame.presentationTime
            let result = frame.raster.rgba.withUnsafeBufferPointer {
                jnl_video_write(writer, $0.baseAddress, UInt32($0.count), frame.presentationTime, frame.duration)
            }
            guard result >= 0 else {
                throw SlideshowVideoError.failed("Media Foundation rejected a frame (0x\(String(UInt32(bitPattern: result), radix: 16)))")
            }
            frameCount += 1
            // The shared timeline remains authoritative. This callback is
            // intentionally monotonic even when the encoder has no count.
            progress(min(0.99, max(0, Double(frame.presentationTime) / 600.0 / max(1, output.secondsPerFrame * 2))))
        }
        try Task.checkCancellation()
        guard frameCount > 0 else { throw SlideshowVideoError.invalidOutput }
        let result = jnl_video_commit(writer)
        guard result >= 0 else {
            throw SlideshowVideoError.failed("Media Foundation could not finalize (0x\(String(UInt32(bitPattern: result), radix: 16)))")
        }
        try Task.checkCancellation()
        committed = true
        closeWriter()
        progress(1)
    }
}

#endif
