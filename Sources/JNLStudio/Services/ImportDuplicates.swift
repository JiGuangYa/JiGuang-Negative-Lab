import Foundation

enum ImportDuplicates {
    /// Only sample sizes present on both sides. A virtual copy costs no extra reads.
    static func find(in files: [URL], originals: [URL]) -> Set<URL> {
        Set(matches(in: files, originals: originals).keys)
    }

    /// Incoming URL to the actual library original, for the review list.
    /// The sample is only an ephemeral bucket key, never evidence of equality.
    static func matches(in files: [URL], originals: [URL]) -> [URL: URL] {
        let known = Set(originals.map(\.standardizedFileURL))
        guard !known.isEmpty else { return [:] }
        var duplicates: [URL: URL] = [:]
        var candidates: [Int: [URL]] = [:]
        for url in Set(files) {
            if Task.isCancelled { return duplicates }
            if known.contains(url.standardizedFileURL) { duplicates[url] = url.standardizedFileURL }
            else if let size = size(url) { candidates[size, default: []].append(url) }
        }
        guard !candidates.isEmpty else { return duplicates }
        var hashes: [Int: [Int: [URL]]] = [:]
        var seen = Set<URL>()
        for url in originals where seen.insert(url.standardizedFileURL).inserted {
            if Task.isCancelled { return duplicates }
            guard let bytes = size(url), candidates[bytes] != nil, let hash = try? sample(url, bytes) else { continue }
            hashes[bytes, default: [:]][hash, default: []].append(url)
        }
        for (bytes, urls) in candidates {
            guard let stored = hashes[bytes] else { continue }
            for url in urls {
                if Task.isCancelled { return duplicates }
                guard let hash = try? sample(url, bytes), let bucket = stored[hash] else { continue }
                for candidate in bucket {
                    if Task.isCancelled { return duplicates }
                    if (try? CardCopy.identical(url, candidate, bytes: Int64(bytes))) == true {
                        duplicates[url] = candidate
                        break
                    }
                }
            }
        }
        return duplicates
    }

    private static func size(_ url: URL) -> Int? {
        guard let bytes = SourceFileRevision(url)?.size, bytes > 0 else { return nil }
        return Int(exactly: bytes)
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
            try Task.checkCancellation()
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
