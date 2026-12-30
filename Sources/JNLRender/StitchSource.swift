import Foundation
import JNLCore

public extension Renderer {
    static func lightPlane(_ request: RenderRequest, channel: Int, in file: URL) throws -> SameViewPlane {
        guard request.sourceCrop == nil else { throw SameViewProblem.partial }
        let scan = try Scan(request)
        let writer = try LightPlaneWriter(width: scan.width, height: scan.height, channel: channel, file: file)
        for top in stride(from: 0, to: scan.height, by: 128) {
            let count = min(128, scan.height - top)
            let strip = try parallelRows(scan.width, count) { x, y in Pixel(scan.read(x, scan.height - 1 - top - y), 1) }
            let mask = request.source.clippingMask?[(top * scan.width)..<((top + count) * scan.width)]
            try strip.withUnsafeBytes { try writer.append($0.bindMemory(to: Float.self), sensorMask: mask) }
        }
        return try writer.finish()
    }

    /// The scan after the flat field, at full size and untouched otherwise,
    /// in strips from the top.
    static func stitchShot(_ request: RenderRequest, in file: URL) throws -> StitchShot {
        let scan = try Scan(request)
        let writer = try StitchShotWriter(width: scan.width, height: scan.height, file: file)
        let rows = 512
        for top in stride(from: 0, to: scan.height, by: rows) {
            let count = min(rows, scan.height - top)
            let strip = try parallelRows(scan.width, count) { x, y in Pixel(scan.read(x, scan.height - 1 - top - y), 1) }
            try strip.withUnsafeBytes { try writer.append($0.bindMemory(to: Float.self)) }
        }
        return try writer.finish()
    }

    /// Full float32 scene-linear RGB for exposure-bracket merging. The
    /// clipping mask is carried into the writer so saturated highlights can be
    /// excluded without guessing from display white.
    static func exposureBracketShot(_ request: RenderRequest, in file: URL) throws -> ExposureBracketShot {
        guard request.sourceCrop == nil else { throw ExposureBracketProblem.partial }
        let scan = try Scan(request)
        let writer = try ExposureBracketShotWriter(width: scan.width, height: scan.height, file: file)
        for top in stride(from: 0, to: scan.height, by: 128) {
            let count = min(128, scan.height - top)
            let strip = try parallelRows(scan.width, count) { x, y in Pixel(scan.read(x, scan.height - 1 - top - y), 1) }
            let mask = request.source.clippingMask?[(top * scan.width)..<((top + count) * scan.width)]
            try strip.withUnsafeBytes { try writer.append($0.bindMemory(to: Float.self), sensorMask: mask) }
        }
        return try writer.finish()
    }
}
