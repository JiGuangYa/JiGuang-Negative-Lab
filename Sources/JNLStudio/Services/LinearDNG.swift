// This product includes DNG technology under license by Adobe.
import Foundation
import JNLCore

/// One uncompressed LinearRaw IFD. The negative is already demosaiced and
/// oriented. The RGB samples are linear scan light before JNL development.
/// No sensor mosaic, source EXIF, display ICC or density curve belongs here.
package enum LinearDNG {
    static let model = "JNL Linear Negative"

    /// The queue owns this exclusive staging file and its cleanup. Both
    /// renderers deliver top-down RGBA16 LE, scaled by 1/2 before quantizing.
    package static func write(
        to file: URL, source: URL? = nil, recipe: ExportRecipe, metadata: ExportMetadata?, version: String? = nil,
        rows: (_ append: (_ first: Int, _ width: Int, _ height: Int, _ rgba: Data) throws -> Void) throws -> Void
    ) throws -> Bool {
        try Task.checkCancellation()
        guard recipe.isLinearDNG else { throw ImagePipelineError.renderFailed }
        // Only a reserved, regular staging file can receive an image.
        // Also protect a camera DNG if an adapter is called directly.
        guard OriginalIdentity.isRegularFile(file) else { throw CocoaError(.fileWriteNoPermission) }
        if let source, let original = SourceFileRevision(source), let target = SourceFileRevision(file),
           original.device == target.device, original.inode == target.inode {
            throw CocoaError(.fileWriteFileExists)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data([73, 73, 42, 0, 0, 0, 0, 0]))
        var width = 0, height = 0
        try rows { first, w, count, rgba in
            try Task.checkCancellation()
            // The pinned LibRaw reader rejects sides outside this range.
            guard (22...64_000).contains(w), count <= 64_000 - height,
                  count <= (Int(UInt32.max) - 8) / 6 / w - height else { throw ImagePipelineError.negativeSize }
            guard first == height, w == width || width == 0, count > 0, rgba.count == w * count * 8
            else { throw ImagePipelineError.renderFailed }
            width = w
            height += count
            var rgb = Data(count: w * count * 6)
            rgb.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                rgba.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    for i in 0..<(w * count) {
                        dest.baseAddress!.advanced(by: i * 6).copyMemory(from: src.baseAddress!.advanced(by: i * 8), byteCount: 6)
                    }
                }
            }
            try handle.write(contentsOf: rgb)
        }
        try Task.checkCancellation()
        guard height >= 22 else { throw ImagePipelineError.negativeSize }
        let bytes = width * height * 6
        var ifd = Directory(offset: 8 + bytes)
        let tags = recipe.embedded(metadata)
        let ppi = recipe.pixelsPerInch(width: width, height: height) ?? 72
        ifd.longs(254, [0])
        ifd.longs(256, [width])
        ifd.longs(257, [height])
        ifd.shorts(258, [16, 16, 16])
        ifd.shorts(259, [1])
        ifd.shorts(262, [34892]) // LinearRaw
        ifd.text(270, "Linear negative scan. Linear sRGB, D65. RGB16 * 2 / 65535 = scan light before inversion.")
        ifd.text(271, "JNL")
        ifd.text(272, "Linear Negative")
        ifd.longs(273, [8])
        ifd.shorts(274, [1])
        ifd.shorts(277, [3])
        ifd.longs(278, [height])
        ifd.longs(279, [bytes])
        ifd.rationals(282, [ppi])
        ifd.rationals(283, [ppi])
        ifd.shorts(284, [1])
        ifd.shorts(296, [2])
        ifd.text(305, ExportMetadata.creator)
        ifd.text(315, tags?.creator)
        ifd.shorts(339, [1, 1, 1])
        if let tags { ifd.field(700, 1, Data(tags.xmpPacket(version: version).utf8)) }
        ifd.text(33432, tags?.rights)
        guard ifd.position < Int(UInt32.max) - 128 else { throw ImagePipelineError.negativeSize }
        if let dates = tags?.dateDirectory(at: UInt32(ifd.position)) {
            ifd.longs(34665, [ifd.position])
            ifd.payload += dates
        }
        ifd.field(50706, 1, Data([1, 4, 0, 0]))
        ifd.field(50707, 1, Data([1, 1, 0, 0]))
        ifd.text(50708, model)
        ifd.shorts(50713, [1, 1])
        ifd.shorts(50714, [0, 0, 0])
        ifd.longs(50717, [65535, 65535, 65535])
        ifd.longs(50719, [0, 0])
        ifd.longs(50720, [width, height])
        // ColorMatrix1 maps XYZ under D65 to the stored channel basis,
        // in row order. ICC's D50-adapted primary columns are not this matrix.
        ifd.rationals(50721, [
            3_240_454, -1_537_139, -498_531,
            -969_266, 1_876_011, 41_556,
            55_643, -204_026, 1_057_225
        ], denominator: 1_000_000, signed: true)
        ifd.rationals(50728, [1, 1, 1]) // AsShotNeutral
        ifd.rationals(50730, [1], signed: true) // BaselineExposure recovers the reserved stop
        ifd.shorts(50778, [21]) // CalibrationIlluminant1, D65
        ifd.longs(50829, [0, 0, height, width])
        try ifd.finish(handle)
        try handle.synchronize()
        try Task.checkCancellation()
        return true
    }

    private struct Directory {
        let offset: Int
        var payload = Data()
        var entries = Data()
        var position: Int { offset + payload.count }

        func bytes(_ value: Int, _ count: Int = 4) -> Data {
            Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }

        mutating func field(_ tag: Int, _ type: Int, _ data: Data, stride: Int = 1) {
            entries += bytes(tag, 2) + bytes(type, 2) + bytes(data.count / stride)
            if data.count <= 4 {
                entries += data + Data(count: 4 - data.count)
            } else {
                entries += bytes(position)
                payload += data
                if data.count % 2 != 0 { payload.append(0) }
            }
        }

        mutating func text(_ tag: Int, _ value: String?) {
            if let value, !value.isEmpty { field(tag, 2, Data(value.utf8) + Data([0])) }
        }

        mutating func shorts(_ tag: Int, _ values: [Int]) {
            field(tag, 3, Data(values.flatMap { bytes($0, 2) }), stride: 2)
        }

        mutating func longs(_ tag: Int, _ values: [Int]) {
            field(tag, 4, Data(values.flatMap { bytes($0) }), stride: 4)
        }

        mutating func rationals(_ tag: Int, _ values: [Int], denominator: Int = 1, signed: Bool = false) {
            field(tag, signed ? 10 : 5, Data(values.flatMap { bytes($0) + bytes(denominator) }), stride: 8)
        }

        func finish(_ handle: FileHandle) throws {
            guard position + entries.count + 6 <= Int(UInt32.max) else { throw ImagePipelineError.negativeSize }
            try handle.write(contentsOf: payload)
            try handle.write(contentsOf: bytes(entries.count / 12, 2) + entries + bytes(0))
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: bytes(position))
        }
    }
}
