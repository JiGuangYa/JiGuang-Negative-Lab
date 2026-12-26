import Foundation
import JNLCore

public extension Renderer {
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
}
