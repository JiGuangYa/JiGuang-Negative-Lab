import Foundation
import JNLCore

package enum RollPackageError: Error, Equatable, Sendable {
    /// Not a roll package, or one that breaks the format.
    case damaged
    /// Written by a newer JNL.
    case newer
    /// An original changed or vanished while it was read, or is too large.
    case original(String)
    case empty
}

/// An ordinary ZIP file whose entries are stored as they are. Nothing is ever
/// unpacked, so an entry cannot grow, and files pass through in small pieces.
enum StoredZip {
    static let entryLimit = 20_000
    static let pathLimit = 1_024
    static let pieceSize = 1 << 20
    private static let directoryLimit = 32 << 20
    private static let full = UInt64(UInt32.max)

    struct Entry: Equatable, Sendable {
        let path: String
        let bytes: Int64
        let crc: UInt32
        /// Where the content begins in the file.
        fileprivate(set) var start: Int64
    }

    /// Paths that mean the same on macOS and Windows, below the folder they
    /// are written into.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= pathLimit else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { safeName(String($0)) == String($0) }
    }

    /// The name with everything replaced that Windows cannot store.
    static func safeName(_ name: String) -> String {
        let bad = Set("<>:\"/\\|?*".unicodeScalars)
        var scalars = String.UnicodeScalarView()
        for scalar in name.precomposedStringWithCanonicalMapping.unicodeScalars {
            let refused = bad.contains(scalar) || scalar.value < 32 || scalar.value == 127
            scalars.append(refused ? "_" : scalar)
        }
        var result = String(scalars)
        while let last = result.last, last == "." || last == " " { result.removeLast() }
        if result.first == "." { result = "_" + result.dropFirst() }
        let stem = result.prefix { $0 != "." }.uppercased()
        let devices: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        let isPort = stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) && stem.last?.isNumber == true
        if devices.contains(stem) || isPort { result = "_" + result }
        return result.isEmpty ? "_" : result
    }

    /// Keeps an extracted component below the Windows component limit while
    /// retaining a useful extension. Normal names are returned byte-for-byte.
    static func boundedName(_ name: String) -> String {
        let clean = safeName(name), limit = 180
        guard clean.utf8.count > limit else { return clean }
        let suffix = URL(fileURLWithPath: clean).pathExtension
        let tail = suffix.isEmpty ? "" : "." + suffix
        let room = max(1, limit - tail.utf8.count)
        var prefix = ""
        for scalar in clean.unicodeScalars {
            guard prefix.utf8.count + String(scalar).utf8.count <= room else { break }
            prefix.unicodeScalars.append(scalar)
        }
        return safeName(prefix + tail)
    }

    /// On macOS each piece read stays in memory until its pool is emptied.
    private static func released<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    // MARK: Writing

    final class Writer {
        private let file: FileHandle
        private var directory = Data()
        private var count = 0
        private var offset: UInt64 = 0

        init(_ url: URL) throws {
            try Data().write(to: url, options: .withoutOverwriting)
            file = try FileHandle(forWritingTo: url)
        }

        func add(_ path: String, _ data: Data) throws -> String {
            var rest: Data? = data
            return try add(path, bytes: Int64(data.count)) { defer { rest = nil }; return rest }
        }

        /// `next` gives the content in pieces, nil at its end. Returns the
        /// SHA-256 of what was written.
        func add(_ path: String, bytes: Int64, next: () throws -> Data?) throws -> String {
            guard StoredZip.isSafe(path), count < StoredZip.entryLimit else { throw RollPackageError.original(path) }
            guard bytes >= 0, UInt64(bytes) < StoredZip.full else { throw RollPackageError.original(path) }
            let name = Data(path.utf8), start = offset
            func common(_ crc: UInt32) -> Data {
                var data = Data()
                data.put16(0x0800) // Names are UTF-8.
                data.put16(0) // Stored.
                data.put16(0)
                data.put16(0x21) // 1 January 1980: the manifest has the real dates.
                data.put32(crc)
                data.put32(UInt32(bytes))
                data.put32(UInt32(bytes))
                data.put16(UInt16(name.count))
                return data
            }
            var header = Data()
            header.put32(0x0403_4b50)
            header.put16(20)
            header += common(0)
            header.put16(0)
            header += name
            try write(header)
            var crc = CRC32Digest(), sha = SHA256Digest(), written: Int64 = 0
            while try StoredZip.released({
                guard let piece = try next(), !piece.isEmpty else { return false }
                written += Int64(piece.count)
                guard written <= bytes else { throw RollPackageError.original(path) }
                crc.update(piece)
                sha.update(piece)
                try write(piece)
                return true
            }) {}
            guard written == bytes else { throw RollPackageError.original(path) }
            var checksum = Data()
            checksum.put32(crc.value)
            try file.seek(toOffset: start + 14)
            try file.write(contentsOf: checksum)
            try file.seek(toOffset: offset)

            let far = start >= StoredZip.full
            directory.put32(0x0201_4b50)
            directory.put16(far ? 45 : 20)
            directory.put16(far ? 45 : 20)
            directory += common(crc.value)
            directory.put16(far ? 12 : 0)
            directory += Data(count: 10) // No comment, disk 0, no attributes.
            directory.put32(far ? UInt32.max : UInt32(start))
            directory += name
            if far {
                directory.put16(1)
                directory.put16(8)
                directory.put64(start)
            }
            count += 1
            return sha.hex()
        }

        func finish() throws {
            let start = offset, size = UInt64(directory.count)
            try write(directory)
            var end = Data()
            if start >= StoredZip.full {
                let record = offset
                end.put32(0x0606_4b50)
                end.put64(44)
                end.put16(45)
                end.put16(45)
                end.put32(0)
                end.put32(0)
                end.put64(UInt64(count))
                end.put64(UInt64(count))
                end.put64(size)
                end.put64(start)
                end.put32(0x0706_4b50)
                end.put32(0)
                end.put64(record)
                end.put32(1)
            }
            end.put32(0x0605_4b50)
            end.put32(0)
            end.put16(UInt16(count))
            end.put16(UInt16(count))
            end.put32(UInt32(size))
            end.put32(UInt32(min(start, StoredZip.full)))
            end.put16(0)
            try write(end)
            try file.synchronize()
            try file.close()
        }

        func abandon() { try? file.close() }

        private func write(_ data: Data) throws {
            try Task.checkCancellation()
            try file.write(contentsOf: data)
            offset += UInt64(data.count)
        }
    }

    // MARK: Reading

    /// Entries of a file from anywhere. Everything it says is checked: names,
    /// lengths, and that no two entries share a byte.
    static func entries(of file: FileHandle) throws -> [Entry] {
        let length = try file.seekToEnd()
        guard length >= 22 else { throw RollPackageError.damaged }
        let tail = try read(file, at: length - min(length, 22 + 65_535), Int(min(length, 22 + 65_535)))
        var found: Int?
        for position in stride(from: tail.count - 22, through: 0, by: -1)
        where tail.get32(position) == 0x0605_4b50 && position + 22 + Int(tail.get16(position + 20)) == tail.count {
            found = position
            break
        }
        guard let found else { throw RollPackageError.damaged }
        var end = length - UInt64(tail.count) + UInt64(found)
        var count = UInt64(tail.get16(found + 10))
        var size = UInt64(tail.get32(found + 12)), start = UInt64(tail.get32(found + 16))
        if start == full || size == full || count == 0xffff {
            guard end >= 20 else { throw RollPackageError.damaged }
            let locator = try read(file, at: end - 20, 20)
            let record = locator.get64(8)
            guard locator.get32(0) == 0x0706_4b50, end >= 76, record <= end - 76 else { throw RollPackageError.damaged }
            let info = try read(file, at: record, 56)
            guard info.get32(0) == 0x0606_4b50 else { throw RollPackageError.damaged }
            count = info.get64(32)
            size = info.get64(40)
            start = info.get64(48)
            end = record
        }
        guard count <= UInt64(entryLimit), size <= UInt64(directoryLimit), start <= end, size <= end - start
        else { throw RollPackageError.damaged }

        let directory = try read(file, at: start, Int(size))
        var entries: [Entry] = [], names = Set<String>(), at = 0
        for _ in 0..<Int(count) {
            try Task.checkCancellation()
            guard at + 46 <= directory.count, directory.get32(at) == 0x0201_4b50 else { throw RollPackageError.damaged }
            let madeBy = directory.get16(at + 4)
            let flags = directory.get16(at + 8), method = directory.get16(at + 10)
            let externalAttributes = directory.get32(at + 38)
            let nameLength = Int(directory.get16(at + 28)), extraLength = Int(directory.get16(at + 30))
            let next = at + 46 + nameLength + extraLength + Int(directory.get16(at + 32))
            // Bit 11 is the UTF-8 name flag. Reject encryption, data
            // descriptors, and every other feature this stored format does
            // not understand. A ZIP symlink is executable metadata, even
            // though its payload looks like an ordinary file.
            let unixType = (externalAttributes >> 16) & 0xf000
            let isUnixSymlink = madeBy >> 8 == 3 && unixType == 0xa000
            let isWindowsReparsePoint = externalAttributes & 0x400 != 0
            guard next <= directory.count, flags & ~0x0800 == 0, method == 0,
                  !isUnixSymlink, !isWindowsReparsePoint else { throw RollPackageError.damaged }
            var sizes = [UInt64(directory.get32(at + 24)), UInt64(directory.get32(at + 20)), UInt64(directory.get32(at + 42))]
            // Fields that did not fit stand in the ZIP64 extra field, in this order.
            var extra = at + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let kind = directory.get16(extra), stop = extra + 4 + Int(directory.get16(extra + 2))
                guard stop <= extraEnd else { throw RollPackageError.damaged }
                if kind == 1 {
                    var field = extra + 4
                    for index in sizes.indices where sizes[index] == full {
                        guard field + 8 <= stop else { throw RollPackageError.damaged }
                        sizes[index] = directory.get64(field)
                        field += 8
                    }
                }
                extra = stop
            }
            let bytes = sizes[0], offset = sizes[2]
            let nameData = directory.subdata(in: at + 46..<at + 46 + nameLength)
            guard let path = String(data: nameData, encoding: .utf8), sizes[1] == bytes,
                  bytes < full,
                  offset <= start, start - offset >= 30, bytes <= start - offset - 30 else { throw RollPackageError.damaged }
            let crc = directory.get32(at + 16)
            at = next
            // Another tool may have added the folders themselves.
            if path.hasSuffix("/"), bytes == 0 { continue }
            guard isSafe(path), names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted
            else { throw RollPackageError.damaged }
            entries.append(Entry(path: path, bytes: Int64(bytes), crc: crc, start: Int64(offset)))
        }

        for index in entries.indices {
            try Task.checkCancellation()
            let offset = UInt64(entries[index].start)
            let header = try read(file, at: offset, 30)
            let skip = 30 + UInt64(header.get16(26)) + UInt64(header.get16(28))
            let nameLength = Int(header.get16(26))
            let localName = try read(file, at: offset + 30, nameLength)
            guard header.get32(0) == 0x0403_4b50 else { throw RollPackageError.damaged }
            guard header.get16(4) >= 20 else { throw RollPackageError.damaged }
            guard header.get16(6) & ~0x0800 == 0 else { throw RollPackageError.damaged }
            guard header.get16(8) == 0 else { throw RollPackageError.damaged }
            guard header.get16(26) == entries[index].path.utf8.count else { throw RollPackageError.damaged }
            guard localName == Data(entries[index].path.utf8) else { throw RollPackageError.damaged }
            guard header.get32(14) == entries[index].crc else { throw RollPackageError.damaged }
            guard header.get32(18) == UInt32(entries[index].bytes) else { throw RollPackageError.damaged }
            guard header.get32(22) == UInt32(entries[index].bytes) else { throw RollPackageError.damaged }
            guard skip <= start - offset else { throw RollPackageError.damaged }
            guard UInt64(entries[index].bytes) <= start - offset - skip else { throw RollPackageError.damaged }
            entries[index].start = Int64(offset + skip)
        }
        var taken: Int64 = 0
        for entry in entries.sorted(by: { ($0.start, $0.bytes) < ($1.start, $1.bytes) }) {
            guard entry.start >= taken else { throw RollPackageError.damaged }
            taken = entry.start + entry.bytes
        }
        return entries
    }

    /// Hands over the content in pieces and returns its SHA-256.
    static func read(_ entry: Entry, of file: FileHandle, _ body: (Data) throws -> Void) throws -> String {
        try file.seek(toOffset: UInt64(entry.start))
        var rest = entry.bytes, crc = CRC32Digest(), sha = SHA256Digest()
        while rest > 0 {
            try released {
                try Task.checkCancellation()
                guard let piece = try file.read(upToCount: Int(min(rest, Int64(pieceSize)))), !piece.isEmpty
                else { throw RollPackageError.damaged }
                crc.update(piece)
                sha.update(piece)
                try body(piece)
                rest -= Int64(piece.count)
            }
        }
        guard crc.value == entry.crc else { throw RollPackageError.damaged }
        return sha.hex()
    }

    private static func read(_ file: FileHandle, at offset: UInt64, _ count: Int) throws -> Data {
        try file.seek(toOffset: offset)
        var data = Data()
        while data.count < count {
            guard let piece = try file.read(upToCount: count - data.count), !piece.isEmpty else { throw RollPackageError.damaged }
            data += piece
        }
        return data
    }
}

private extension Data {
    mutating func put16(_ value: UInt16) { for shift in [0, 8] { append(UInt8(truncatingIfNeeded: value >> shift)) } }
    mutating func put32(_ value: UInt32) { for shift in [0, 8, 16, 24] { append(UInt8(truncatingIfNeeded: value >> shift)) } }
    mutating func put64(_ value: UInt64) {
        put32(UInt32(truncatingIfNeeded: value))
        put32(UInt32(truncatingIfNeeded: value >> 32))
    }
    /// All of these read data that starts at index 0.
    func get16(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    func get32(_ at: Int) -> UInt32 { UInt32(get16(at)) | UInt32(get16(at + 2)) << 16 }
    func get64(_ at: Int) -> UInt64 { UInt64(get32(at)) | UInt64(get32(at + 4)) << 32 }
}
