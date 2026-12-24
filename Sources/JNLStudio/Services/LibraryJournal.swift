import Foundation

/// Edits made since the last complete library.json, one line per save.
///
/// The library itself stays a complete file that every version of JNL can
/// open. Each line names the exact bytes of the library it continues. When
/// that file is replaced, by a newer snapshot, an older app or a backup put
/// back by hand, the lines no longer match and are ignored.
///
/// A line is "checksum base number json\n". The checksum covers everything
/// after it, so a line cut short by a crash ends the replay.
struct LibraryJournal {
    struct Change: Codable {
        var order: [UUID]
        var rolls: [FilmRoll]
    }

    let url: URL
    private var base: String?
    private var limit: UInt64 = 0
    private var length: UInt64 = 0
    private(set) var count = 0

    init(library: URL) {
        url = Self.location(for: library)
    }

    static func location(for library: URL) -> URL {
        library.deletingPathExtension().appendingPathExtension("journal")
    }

    /// Continue from a library that has just been written.
    mutating func start(after library: Data, rolls: [FilmRoll]) {
        stop()
        guard Set(rolls.map(\.id)).count == rolls.count else { return }
        base = Self.checksum(library)
        limit = UInt64(library.count / 2)
    }

    /// The next save writes the whole library. Lines on disk stay valid.
    mutating func stop() {
        base = nil
        length = 0
        count = 0
    }

    /// False when the change has to go into a complete library instead.
    mutating func append(from old: [FilmRoll], to new: [FilmRoll]) -> Bool {
        guard let base else { return false }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = new.map(\.id)
        guard Set(order).count == order.count else { return false }
        let change = Change(order: order, rolls: new.filter { before[$0.id] != $0 })
        do {
            var body = Data("\(base) \(count) ".utf8)
            body.append(try JSONEncoder().encode(change))
            guard length + UInt64(body.count) < limit else { return false }
            var line = Data((Self.checksum(body) + " ").utf8)
            line.append(body)
            line.append(10)
            // Replace whatever an earlier library left behind.
            if count == 0 { try line.write(to: url, options: .atomic) }
            let file = try FileHandle(forUpdating: url)
            defer { try? file.close() }
            // Never continue a file that somebody else has touched.
            guard try file.seekToEnd() == (count == 0 ? UInt64(line.count) : length) else { return false }
            if count > 0 { try file.write(contentsOf: line) }
            try file.synchronize()
            length += UInt64(line.count)
            count += 1
            return true
        } catch {
            // The file may end in half a line. Nothing may follow it.
            stop()
            return false
        }
    }

    /// The rolls of `library` with every change that was saved after it.
    /// Throws when a change is intact but unreadable, as for the library.
    static func replay(_ rolls: [FilmRoll], of library: Data, from url: URL) throws -> (rolls: [FilmRoll], count: Int) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (rolls, 0) }
        let data = try Data(contentsOf: url)
        let base = checksum(library)
        var rolls = rolls, count = 0
        for line in data.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            let prefix = Data("\(base) \(count) ".utf8)
            guard line.count > 17 + prefix.count, line[line.startIndex + 16] == 32 else { break }
            let body = Data(line.dropFirst(17))
            guard line.prefix(16).elementsEqual(checksum(body).utf8), body.starts(with: prefix) else { break }
            let change = try JSONDecoder().decode(Change.self, from: body.dropFirst(prefix.count))
            var known = Dictionary(rolls.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for roll in change.rolls { known[roll.id] = roll }
            rolls = try change.order.map { id in
                guard let roll = known[id] else { throw CocoaError(.fileReadCorruptFile) }
                return roll
            }
            count += 1
        }
        return (rolls, count)
    }

    /// Detects accidents such as torn lines and replaced files, nothing more.
    static func checksum(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(data.count)
        func mix(_ word: UInt64) {
            hash = (hash ^ word) &* 0x9e37_79b9_7f4a_7c15
            hash ^= hash >> 32
        }
        data.withUnsafeBytes { bytes in
            let words = bytes.count / 8
            for i in 0..<words { mix(bytes.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) }
            for i in (words * 8)..<bytes.count { mix(UInt64(bytes[i])) }
        }
        let text = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - text.count) + text
    }
}
