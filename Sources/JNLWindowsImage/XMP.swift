import Foundation
import JNLStudio

/// Match ImagePipeline.xmpPacket. JPEG capture tags occupy their own APP1.
enum XMP {
    static func packet(_ metadata: ExportMetadata, version: String?) -> Data {
        Data("""
        <?xpacket begin="\u{feff}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        \(metadata.xmpPacket(version: version))
        <?xpacket end="w"?>
        """.utf8)
    }

    // WIC's query writer does not preserve language alternatives and bags
    // uniformly across codecs. Add a standards-based packet without recoding.
    static func embed(_ packet: Data, at url: URL, kind: Int32, exif: Data, dates: ExportMetadata? = nil, fields: [(tag: UInt16, text: String?)] = []) throws -> Bool {
        // On Windows the URL initializer can report a missing file beyond
        // MAX_PATH. The path initializer opens it. Keep the throwing form
        // for its diagnostic if the file really is unavailable.
        #if os(Windows)
        let path = WindowsFile.accessPath(url)
        #else
        let path = url.path
        #endif
        let file = try FileHandle(forUpdatingAtPath: path) ?? FileHandle(forUpdating: url)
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
            // Artist and Copyright are text with a closing zero.
            var added: [(tag: UInt16, type: UInt16, data: Data)] = packet.isEmpty ? [] : [(700, 1, packet)]
            for field in fields {
                if let text = field.text, !text.isEmpty { added.append((field.tag, 2, Data(text.utf8) + Data([0]))) }
            }
            var place = (end+1) & ~1
            guard place < UInt32.max - 128 else { return false }
            if let directory = dates?.dateDirectory(at: UInt32(place)) {
                added.append((34665, 4, bytes(UInt32(place))))
                try write(place, directory)
                place += UInt64(directory.count)
            }
            guard Int(n) + added.count <= Int(UInt16.max) else { return false }
            let entries = try read(offset + 2, 12 * Int(n) + 4)
            // Sorted by tag, and never two of a kind.
            var table = [(tag: UInt16, entry: Data)]()
            for position in stride(from: 0, to: Int(n) * 12, by: 12) {
                let entry = Data(entries[position..<position + 12])
                let tag = entry.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }
                if !added.contains(where: { $0.tag == tag }) { table.append((tag, entry)) }
            }
            for field in added {
                var entry = bytes(field.tag) + bytes(field.type) + bytes(UInt32(field.type == 4 ? 1 : field.data.count))
                if field.data.count <= 4 {
                    entry.append(field.data + Data(count: 4 - field.data.count))
                } else {
                    guard place + UInt64(field.data.count) + 65_536 * 12 < UInt32.max else { return false }
                    entry.append(bytes(UInt32(place)))
                    try write(place, field.data)
                    place = (place + UInt64(field.data.count) + 1) & ~1
                }
                table.append((field.tag, entry))
            }
            table.sort { $0.tag < $1.tag }
            let directory = place
            try write(directory, table.reduce(into: bytes(UInt16(table.count))) { $0.append($1.entry) } + entries.suffix(4))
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
