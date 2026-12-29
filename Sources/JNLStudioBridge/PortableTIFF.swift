import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// Baseline uncompressed TIFF. Write the IFD last, once the stream has
/// supplied the complete height, and backpatch its offset in the header.
package struct PortableTIFF: ScanEncoder {
    package init() {}

    package func encode(to file: URL, recipe: ExportRecipe, metadata: ExportMetadata?,
                        rows: (_ consume: (Int, RenderedPixels) throws -> Void) throws -> Void) throws -> Bool {
        guard recipe.format == .tiff, !recipe.isLinearDNG else { throw RenderError.invalidSettings }
        let metadata = recipe.embedded(metadata)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data([73, 73, 42, 0, 0, 0, 0, 0]))
        var width = 0, height = 0
        let bits = recipe.bitDepth.rawValue
        let gray = recipe.grayscale == true
        let channels = gray ? 1 : 3
        let pixelBytes = bits / 8 * channels
        try rows { y, tile in
            guard y == height, tile.width > 0, width == 0 || width == tile.width,
                  tile.bitDepth == recipe.bitDepth, tile.colorSpace == recipe.colorSpace,
                  tile.width <= (Int(UInt32.max) - 65536) / (height + tile.height) / pixelBytes
            else { throw RenderError.invalidImage }
            width = tile.width
            height += tile.height
            var packed = Data(count: width * tile.height * pixelBytes)
            packed.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                tile.data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    for i in 0..<(width * tile.height) {
                        dest.baseAddress!.advanced(by: i * pixelBytes).copyMemory(
                            from: src.baseAddress!.advanced(by: i * bits / 2), byteCount: pixelBytes)
                    }
                }
            }
            try handle.write(contentsOf: packed)
        }
        guard height > 0 else { throw RenderError.invalidImage }
        let count = width * height * pixelBytes
        if count % 2 != 0 { try handle.write(contentsOf: Data([0])) }
        let depths = count + 8 + count % 2
        if !gray { try handle.write(contentsOf: Data([UInt8(bits), 0, UInt8(bits), 0, UInt8(bits), 0])) }
        let profile = depths + (gray ? 0 : 6)
        let icc = recipe.outputProfile
        try handle.write(contentsOf: icc)
        let xmp = metadata.map { Data(Self.xmpPacket(for: $0).utf8) } ?? Data()
        try handle.write(contentsOf: xmp)
        if xmp.count % 2 != 0 { try handle.write(contentsOf: Data([0])) }
        // Artist and Copyright: text with a closing zero, inside the entry when short.
        func field(_ text: String?) throws -> (count: Int, value: Int)? {
            guard let text, !text.isEmpty else { return nil }
            let bytes = Data(text.utf8) + Data([0])
            if bytes.count <= 4 { return (bytes.count, bytes.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }) }
            let place = Int(try handle.offset())
            try handle.write(contentsOf: bytes.count % 2 == 0 ? bytes : bytes + Data([0]))
            return (bytes.count, place)
        }
        let resolution = recipe.pixelsPerInch(width: width, height: height)
        let density = Int(try handle.offset())
        if let resolution {
            let value = withUnsafeBytes(of: UInt32(resolution).littleEndian) { Data($0) } + Data([1, 0, 0, 0])
            try handle.write(contentsOf: value + value)
        }
        let description = try field(recipe.imageDescription)
        let artist = try field(metadata?.creator), copyright = try field(metadata?.rights)
        let dates = try handle.offset()
        guard dates < UInt32.max - 128 else { throw RenderError.invalidImage }
        let exif = metadata?.dateDirectory(at: UInt32(dates))
        if let exif { try handle.write(contentsOf: exif) }
        let offset = try handle.offset()
        guard offset < UInt32.max else { throw RenderError.invalidImage }
        var directory = Data()
        func number(_ value: Int, _ bytes: Int = 4) {
            for i in 0..<bytes { directory.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        func tag(_ id: Int, _ kind: Int, _ length: Int, _ value: Int) {
            number(id, 2)
            number(kind, 2)
            number(length)
            number(value)
        }
        let base = (exif == nil ? 11 : 12) + (description == nil ? 0 : 1)
        number(base + (resolution == nil ? 0 : 3) + (xmp.isEmpty ? 0 : 1) + (artist == nil ? 0 : 1) + (copyright == nil ? 0 : 1), 2)
        tag(256, 4, 1, width)
        tag(257, 4, 1, height)
        tag(258, 3, channels, gray ? bits : depths)
        tag(259, 3, 1, 1)
        tag(262, 3, 1, gray ? 1 : 2)
        if let description { tag(270, 2, description.count, description.value) }
        tag(273, 4, 1, 8)
        tag(277, 3, 1, channels)
        tag(278, 4, 1, height)
        tag(279, 4, 1, count)
        if resolution != nil {
            tag(282, 5, 1, density)
            tag(283, 5, 1, density + 8)
        }
        tag(284, 3, 1, 1)
        if resolution != nil { tag(296, 3, 1, 2) }
        if let artist { tag(315, 2, artist.count, artist.value) }
        if !xmp.isEmpty { tag(700, 1, xmp.count, profile + icc.count) }
        if let copyright { tag(33432, 2, copyright.count, copyright.value) }
        if exif != nil { tag(34665, 4, 1, Int(dates)) }
        tag(34675, 7, icc.count, profile)
        number(0)
        try handle.write(contentsOf: directory)
        try handle.seek(toOffset: 4)
        directory.removeAll()
        number(Int(offset))
        try handle.write(contentsOf: directory)
        try handle.synchronize()
        return true
    }

    package static func xmpPacket(for metadata: ExportMetadata) -> String {
        metadata.xmpPacket(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }
}
