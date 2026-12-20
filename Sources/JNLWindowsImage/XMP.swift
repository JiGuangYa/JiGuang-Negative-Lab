import Foundation
import JNLStudio

/// Match ImagePipeline.xmpPacket. JPEG capture tags occupy their own APP1.
enum XMP {
    static func packet(_ metadata: ExportMetadata, version: String?) -> Data {
        func escaped(_ value: String) -> String {
            String(value.unicodeScalars.filter { $0.value >= 32 || [9, 10, 13].contains($0.value) })
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let name = "JiGuang Negative Lab" + (version.map { " \($0)" } ?? "")
        var attributes = "xmp:Rating=\"\(min(5, max(0, metadata.rating)))\" xmp:CreatorTool=\"\(escaped(name))\""
        if let label = metadata.colorLabelName { attributes += " xmp:Label=\"\(label)\"" }
        func text(_ key: String, _ value: String) -> String {
            if value.isEmpty { return "" }
            return "<dc:\(key)><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(value))</rdf:li></rdf:Alt></dc:\(key)>"
        }
        let keywords = metadata.keywords.map { "<rdf:li>\(escaped($0))</rdf:li>" }.joined()
        return Data("""
        <?xpacket begin="\u{feff}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:xmp="http://ns.adobe.com/xap/1.0/" \(attributes)>\
        \(text("title", metadata.title))\(text("description", metadata.summary))\
        <dc:subject><rdf:Bag>\(keywords)</rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)
    }

    // WIC's query writer does not preserve language alternatives and bags
    // uniformly across codecs. Add a standards-based packet without recoding.
    static func embed(_ packet: Data, at url: URL, kind: Int32, exif: Data) throws -> Bool {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: count), data.count == count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return data
        }
        func write(_ offset: UInt64, _ data: Data) throws {
            try file.seek(toOffset: offset)
            try file.write(contentsOf: data)
        }
        func bytes<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n) { Data($0) } }
        if kind == 1 {
            // Append a replacement classic TIFF directory. All original strip
            // and ICC offsets stay valid. Change the header pointer last.
            let header = try read(0, 8)
            guard header.prefix(4) == Data([73,73,42,0]), end + UInt64(packet.count) + 2 < UInt32.max else { return false }
            let offset = UInt64(header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
            let n = try read(offset, 2).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }
            guard n < UInt16.max else { return false }
            var entries = try read(offset + 2, 12 * Int(n) + 4)
            var position = 0
            while position < Int(n)*12 {
                let tag = entries.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: position, as: UInt16.self) }
                if tag >= 700 { break }
                position += 12
            }
            let start = (end+1) & ~1
            let directory = (start + UInt64(packet.count) + 1) & ~1
            var entry = bytes(UInt16(700)) + bytes(UInt16(1))
            entry.append(bytes(UInt32(packet.count)))
            entry.append(bytes(UInt32(start)))
            entries.insert(contentsOf: entry, at: position)
            try write(start, packet)
            try write(directory, bytes(n+1) + entries)
            try write(4, bytes(UInt32(directory)))
            return true
        }

        let offset: UInt64
        var remove: UInt64 = 0
        var chunk: Data
        var complete = true
        if kind == 0 {
            offset = 2
            chunk = exif
            if !packet.isEmpty {
                let app = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + packet
                if app.count <= 65533 {
                    chunk.append(Data([255, 225]) + bytes(UInt16(app.count+2).bigEndian) + app)
                } else {
                    complete = false
                }
            }
            if chunk.isEmpty { return complete }
        } else {
            offset = 33 // PNG signature and IHDR
            // WIC derives redundant gAMA/cHRM values from the profile's
            // D50 PCS. ColorSync can reject an otherwise intact P3 iCCP
            // because those are not native D65 chromaticities. Keep iCCP.
            let head = try read(offset, 68)
            if head[4..<8] == Data("gAMA".utf8), head[20..<24] == Data("cHRM".utf8),
               head[64..<68] == Data("iCCP".utf8) { remove = 60 }
            if packet.isEmpty {
                guard remove > 0 else { return true }
                var cursor = offset + remove
                while cursor < end {
                    try Task.checkCancellation()
                    let n = min(1 << 20, end - cursor)
                    try write(cursor-remove, read(cursor, Int(n)))
                    cursor += n
                }
                try file.truncate(atOffset: end-remove)
                return true
            }
            let text = Data("iTXtXML:com.adobe.xmp\0\0\0\0\0".utf8) + packet
            var crc = UInt32.max
            for byte in text {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
            }
            chunk = bytes(UInt32(text.count-4).bigEndian) + text + bytes((~crc).bigEndian)
        }
        var cursor = end
        while cursor > offset + remove {
            try Task.checkCancellation()
            let length = min(1 << 20, cursor-offset-remove)
            cursor -= length
            try write(cursor + UInt64(chunk.count) - remove, read(cursor, Int(length)))
        }
        try write(offset, chunk)
        return complete
    }
}
