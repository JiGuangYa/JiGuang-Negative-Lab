import CJNLWindowsImage
import Foundation
import JNLCore
import JNLRender
import JNLStudio

package struct CameraDecodeError: LocalizedError {
    let code: Int32
    package var errorDescription: String? { String(cString: jnl_raw_error(code)) }
}

extension WindowsImageDecoder {
    static func withScan<T>(_ url: URL, limit: Int?, _ body: (inout JNLScan, Bool) throws -> T) throws -> T {
        try Task.checkCancellation()
        let raw = StudioGeometry.isRAW(url)
        var scan = JNLScan()
        defer {
            if raw { jnl_raw_close(&scan) } else { jnl_scan_close(&scan) }
        }
        let size = limit.map { UInt32(clamping: max(1, $0)) } ?? 0
        let result = WindowsFile.withCodecPath(url) {
            raw ? jnl_raw_open($0, size, &scan) : jnl_scan_open($0, size, &scan)
        }
        if result != 0 {
            if raw { throw CameraDecodeError(code: result) }
            throw WindowsImageDecoderError.windowsImagingFailure(result)
        }
        return try body(&scan, raw)
    }

    // WIC can materialize an entire TIFF strip even for a thumbnail.
    // LibRaw allocates the sensor plane before half-size processing.
    // Bound the original as well as the destination, before allocating
    // Swift buffers. Leave headroom for simultaneous preview, detail
    // and export, especially on machines without a paging file.
    private static var budget: UInt64 { min(ProcessInfo.processInfo.physicalMemory / 5, 1536 * 1024 * 1024) }

    /// Pixels of a scan without an infrared plane.
    package static var largestScan: Int { Int(budget / 16) }

    /// Header-only path for imports and relinking. Never demosaics or loads a full scan.
    package static func metadata(for url: URL) throws -> ImageMetadata {
        try withScan(url, limit: nil) { scan, _ in scan.metadata }
    }

    /// Pass the asset's optional orientation explicitly when opening a saved
    /// RAW. nil reproduces the legacy double orientation. New imports use sensor.
    package static func decode(
        url: URL, maxDimension: Int?, rawSourceOrientation: RAWSourceOrientation? = .sensor,
        legacyDNGPreview: Bool = false
    ) throws -> (LinearImage, ImageMetadata) {
        try withScan(url, limit: maxDimension) { scan, raw in
            let width = Int(scan.width), height = Int(scan.height)
            guard width > 0, height > 0, width <= Int.max / 16 / height else {
                throw WindowsImageDecoderError.invalidDecodedBuffer
            }
            let count = width * height
            let native = UInt64(scan.nativeWidth) * UInt64(scan.nativeHeight)
            guard max(native, UInt64(count)) <= budget / (scan.infrared == 0 ? 16 : 20) else {
                throw WindowsImageDecoderError.imageTooLarge
            }
            var infrared = [Float](repeating: 0, count: scan.infrared == 0 ? 0 : count)
            var clipping = [UInt8](repeating: 0, count: raw ? count : 0)
            let pixels = try [SIMD4<Float>](unsafeUninitializedCapacity: count) { pixels, initialized in
                let result = pixels.withMemoryRebound(to: Float.self) { buffer -> Int32 in
                    if raw {
                        return clipping.withUnsafeMutableBufferPointer { mask in
                            jnl_raw_read(&scan, buffer.baseAddress, mask.baseAddress,
                                         rawSourceOrientation == nil ? 1 : 0, legacyDNGPreview ? 1 : 0)
                        }
                    }
                    return infrared.withUnsafeMutableBufferPointer { plane in
                        jnl_scan_read(&scan, buffer.baseAddress, plane.isEmpty ? nil : plane.baseAddress)
                    }
                }
                if result != 0 {
                    if raw { throw CameraDecodeError(code: result) }
                    throw WindowsImageDecoderError.windowsImagingFailure(result)
                }
                initialized = count
            }
            try Task.checkCancellation()
            let clippingMode: ScanClippingMode = raw ? .sensor : .display
            return (try LinearImage(width: width, height: height, pixels: pixels,
                                    infrared: infrared.isEmpty ? nil : infrared,
                                    clippingMode: clippingMode,
                                    clippingMask: clipping.isEmpty ? nil : clipping), scan.metadata)
        }
    }

    package static func configure(
        _ request: inout RenderRequest, for url: URL, metadata: ImageMetadata,
        rawSourceOrientation: RAWSourceOrientation?, preview: Bool
    ) {
        let raw = StudioGeometry.isRAW(url)
        let rotated = raw && (5...8).contains(metadata.sourceOrientation)
        request.nativePixelWidth = rotated ? metadata.pixelHeight : metadata.pixelWidth
        request.nativePixelHeight = rotated ? metadata.pixelWidth : metadata.pixelHeight
        request.scanSession = metadata.densityScanSession
        request.captureSignature = metadata.flatFieldCaptureSignature
        request.healInput = raw ? .raw(lensCorrection: false, preview: preview) : .scan
        request.rawSourceOrientation = raw ? rawSourceOrientation : nil
        request.rawOrientationFlag = raw ? metadata.sourceOrientation : nil
    }
}

private extension JNLScan {
    var metadata: ImageMetadata {
        func text<T>(_ bytes: T) -> String? {
            let value = withUnsafeBytes(of: bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        func positive(_ n: Double) -> Double? { n.isFinite && n > 0 ? n : nil }
        let captured = text(date).flatMap { value -> Date? in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .gmt
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            return formatter.date(from: value)
        }
        return ImageMetadata(
            pixelWidth: Int(nativeWidth), pixelHeight: Int(nativeHeight),
            camera: [text(make), text(model)].compactMap { $0 }.joined(separator: " "),
            lens: text(lens) ?? "未知镜头", cameraSerial: text(serial), lensSerial: text(lensSerial),
            focalLengthMM: positive(focal), apertureFNumber: positive(aperture),
            exposureTimeSeconds: positive(shutter), isoSpeed: positive(iso),
            sourceOrientation: Int(orientation), capturedAt: captured, mayHaveInfraredChannel: infrared != 0)
    }
}

extension WindowsImageDecoder {
    /// Only the requested, non-resampled rectangle is converted to linear
    /// sRGB. Keep the stream and all of its COM objects on this thread.
    package static func proof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, LinearImage) {
        guard !jpeg.isEmpty, let count = UInt32(exactly: jpeg.count) else {
            throw WindowsImageDecoderError.invalidDecodedBuffer
        }
        return try jpeg.withUnsafeBytes { bytes in
            var scan = JNLScan()
            defer { jnl_scan_close(&scan) }
            let opened = jnl_proof_open(bytes.bindMemory(to: UInt8.self).baseAddress, count, &scan)
            guard opened == 0 else { throw WindowsImageDecoderError.windowsImagingFailure(opened) }
            let crop = try ExportProofCrop(width: Int(scan.width), height: Int(scan.height), x: x, y: y)
            var pixels = [SIMD4<Float>](repeating: .zero, count: crop.width * crop.height)
            let result = pixels.withUnsafeMutableBytes {
                jnl_proof_read(&scan, UInt32(crop.left), UInt32(crop.top), UInt32(crop.width), UInt32(crop.height),
                               $0.bindMemory(to: Float.self).baseAddress)
            }
            guard result == 0 else { throw WindowsImageDecoderError.windowsImagingFailure(result) }
            return try (crop, LinearImage(width: crop.width, height: crop.height, pixels: pixels))
        }
    }
}
