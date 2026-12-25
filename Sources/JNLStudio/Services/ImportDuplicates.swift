import Foundation

enum ImportDuplicates {
    /// Only sample sizes present on both sides. A virtual copy costs no extra reads.
    static func find(in files: [URL], originals: [URL]) -> Set<URL> {
        let known = Set(originals.map(\.standardizedFileURL))
        guard !known.isEmpty else { return [] }
        var duplicates = Set<URL>()
        var candidates: [Int: [URL]] = [:]
        for url in Set(files) {
            if Task.isCancelled { return duplicates }
            if known.contains(url.standardizedFileURL) { duplicates.insert(url) }
            else if let size = size(url) { candidates[size, default: []].append(url) }
        }
        guard !candidates.isEmpty else { return duplicates }
        var hashes: [Int: Set<Int>] = [:]
        for url in known {
            if Task.isCancelled { return duplicates }
            guard let bytes = size(url), candidates[bytes] != nil, let hash = try? sample(url, bytes) else { continue }
            hashes[bytes, default: []].insert(hash)
        }
        for (bytes, urls) in candidates {
            guard let stored = hashes[bytes] else { continue }
            for url in urls {
                if Task.isCancelled { return duplicates }
                if let hash = try? sample(url, bytes), stored.contains(hash) { duplicates.insert(url) }
            }
        }
        return duplicates
    }

    private static func size(_ url: URL) -> Int? {
        try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    private static func sample(_ url: URL, _ size: Int) throws -> Int? {
        let length = 64 * 1024
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = Hasher()
        // Uncompressed scans often share a size and identical clipped borders.
        let blocks = size <= length * 16 ? 1 : 16
        let count = blocks == 1 ? size : length
        for index in 0..<blocks {
            if index > 0 {
                let span = size - length
                let offset = span / 15 * index + (span % 15 * index) / 15
                try file.seek(toOffset: UInt64(offset))
            }
            guard let data = try file.read(upToCount: count), data.count == count else { return nil }
            data.withUnsafeBytes { hash.combine(bytes: $0) }
        }
        return hash.finalize()
    }
}
