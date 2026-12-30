import Foundation

/// An uncompressed 16-bit TIFF in linear light, with an ICC
/// profile that describes its primaries.
public final class LinearTIFF {
    public struct Info: Sendable {
        public var make: String?
        public var model: String?
        public var software: String?
        public var description: String?
        /// `yyyy:MM:dd HH:mm:ss`
        public var date: String?

        public init(make: String? = nil, model: String? = nil, software: String? = nil, description: String? = nil, date: String? = nil) {
            self.make = make
            self.model = model
            self.software = software
            self.description = description
            self.date = date
        }
    }

    private let width: Int, height: Int, info: Info
    private let handle: FileHandle
    private let profile: Data
    private var rows = 0

    public init(width: Int, height: Int, file: URL, info: Info = .init(), linearSRGB: Bool = false, exclusive: Bool = false) throws {
        guard width > 0, height > 0, width <= (Int(UInt32.max) - 1_000_000) / 6 / height else { throw StitchProblem.tooLarge }
        self.width = width
        self.height = height
        self.info = info
        profile = linearSRGB ? ICCProfile.linearSRGB : ICCProfile.linearWide
        try Data([73, 73, 42, 0, 0, 0, 0, 0]).write(to: file, options: exclusive ? .withoutOverwriting : [])
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
    }

    deinit { try? handle.close() }

    /// Whole rows, three values per pixel.
    public func append(_ values: [UInt16]) throws {
        let count = values.count / (width * 3)
        guard values.count == count * width * 3, rows + count <= height else { throw StitchProblem.unreadable }
        try values.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        rows += count
    }

    public func finish() throws {
        guard rows == height else { throw StitchProblem.unreadable }
        // The offset of each value that does not fit into its entry.
        let start = 8 + width * height * 6
        var extra = Data()
        func bytes(_ value: Int, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        func place(_ data: Data) -> Int {
            let at = start + extra.count
            extra += data
            if data.count % 2 != 0 { extra.append(0) }
            return at
        }
        var entries: [(id: Int, kind: Int, count: Int, value: Data)] = []
        func number(_ id: Int, _ value: Int, long: Bool = true) { entries.append((id, long ? 4 : 3, 1, bytes(value, 4))) }
        func text(_ id: Int, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            let data = Data(text.utf8) + Data([0])
            entries.append((id, 2, data.count, data.count <= 4 ? data + Data(count: 4 - data.count) : bytes(place(data), 4)))
        }
        number(256, width)
        number(257, height)
        entries.append((258, 3, 3, bytes(place(bytes(16, 2) + bytes(16, 2) + bytes(16, 2)), 4)))
        number(259, 1, long: false)
        number(262, 2, long: false)
        text(270, info.description)
        text(271, info.make)
        text(272, info.model)
        // A reader that wants a few rows should not have to load all of them.
        let strip = 64, strips = (height + strip - 1) / strip, row = width * 6
        func table(_ values: [Int]) -> Data {
            values.count == 1 ? bytes(values[0], 4) : bytes(place(values.reduce(into: Data()) { $0 += bytes($1, 4) }), 4)
        }
        entries.append((273, 4, strips, table((0..<strips).map { 8 + $0 * strip * row })))
        number(274, 1, long: false)
        number(277, 3, long: false)
        number(278, strip)
        entries.append((279, 4, strips, table((0..<strips).map { min(strip, height - $0 * strip) * row })))
        number(284, 1, long: false)
        text(305, info.software)
        text(306, info.date)
        if let date = info.date, date.utf8.count == 19 {
            let at = start + extra.count
            _ = place(bytes(1, 2) + bytes(36867, 2) + bytes(2, 2) + bytes(20, 4) + bytes(at + 18, 4) + bytes(0, 4) + Data(date.utf8) + Data([0]))
            number(34665, at)
        }
        entries.append((34675, 7, profile.count, bytes(place(profile), 4)))
        entries.sort { $0.id < $1.id }
        let directory = start + extra.count
        extra += bytes(entries.count, 2)
        for entry in entries { extra += bytes(entry.id, 2) + bytes(entry.kind, 2) + bytes(entry.count, 4) + entry.value }
        extra += bytes(0, 4)
        try handle.write(contentsOf: extra)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: bytes(directory, 4))
        try handle.synchronize()
        try handle.close()
    }
}
