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
        guard recipe.format == .tiff else { throw RenderError.invalidSettings }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data([73, 73, 42, 0, 0, 0, 0, 0]))
        var width = 0, height = 0
        let bits = recipe.bitDepth.rawValue
        let rgbBytes = bits / 8 * 3
        try rows { y, tile in
            guard y == height, tile.width > 0, width == 0 || width == tile.width,
                  tile.bitDepth == recipe.bitDepth, tile.colorSpace == recipe.colorSpace,
                  tile.width <= (Int(UInt32.max) - 65536) / (height + tile.height) / rgbBytes
            else { throw RenderError.invalidImage }
            width = tile.width
            height += tile.height
            var packed = Data(count: width * tile.height * rgbBytes)
            packed.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                tile.data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    for i in 0..<(width * tile.height) {
                        dest.baseAddress!.advanced(by: i * rgbBytes).copyMemory(
                            from: src.baseAddress!.advanced(by: i * bits / 2), byteCount: rgbBytes)
                    }
                }
            }
            try handle.write(contentsOf: packed)
        }
        guard height > 0 else { throw RenderError.invalidImage }
        let count = width * height * rgbBytes
        if count % 2 != 0 { try handle.write(contentsOf: Data([0])) }
        let depths = count + 8 + count % 2
        try handle.write(contentsOf: Data([UInt8(bits), 0, UInt8(bits), 0, UInt8(bits), 0]))
        let icc = ICCProfile.data(for: recipe.colorSpace)
        try handle.write(contentsOf: icc)
        let xmp = metadata.map { Data(Self.xmpPacket(for: $0).utf8) } ?? Data()
        try handle.write(contentsOf: xmp)
        if xmp.count % 2 != 0 { try handle.write(contentsOf: Data([0])) }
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
        number(xmp.isEmpty ? 11 : 12, 2)
        tag(256, 4, 1, width)
        tag(257, 4, 1, height)
        tag(258, 3, 3, depths)
        tag(259, 3, 1, 1)
        tag(262, 3, 1, 2)
        tag(273, 4, 1, 8)
        tag(277, 3, 1, 3)
        tag(278, 4, 1, height)
        tag(279, 4, 1, count)
        tag(284, 3, 1, 1)
        if !xmp.isEmpty { tag(700, 1, xmp.count, depths + 6 + icc.count) }
        tag(34675, 7, icc.count, depths + 6)
        number(0)
        try handle.write(contentsOf: directory)
        try handle.seek(toOffset: 4)
        directory.removeAll()
        number(Int(offset))
        try handle.write(contentsOf: directory)
        try handle.synchronize()
        return true
    }

    /// A standard XMP packet: language-alternative title and description and
    /// a keyword bag, as Lightroom, Bridge and Photos expect.
    package static func xmpPacket(for metadata: ExportMetadata) -> String {
        func escaped(_ value: String) -> String {
            value
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        var attributes = [
            "xmp:Rating=\"\(min(5, max(0, metadata.rating)))\"",
            "xmp:CreatorTool=\"\(escaped("JiGuang Negative Lab" + (version.map { " \($0)" } ?? "")))\""
        ]
        if let label = metadata.colorLabelName {
            attributes.append("xmp:Label=\"\(label)\"")
        }
        var elements: [String] = []
        if !metadata.title.isEmpty {
            elements.append("<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(metadata.title))</rdf:li></rdf:Alt></dc:title>")
        }
        if !metadata.summary.isEmpty {
            elements.append("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(metadata.summary))</rdf:li></rdf:Alt></dc:description>")
        }
        let keywords = metadata.keywords.map { "<rdf:li>\(escaped($0))</rdf:li>" }.joined()
        elements.append("<dc:subject><rdf:Bag>\(keywords)</rdf:Bag></dc:subject>")
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:xmp="http://ns.adobe.com/xap/1.0/" \(attributes.joined(separator: " "))>\
        \(elements.joined())</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }
}
