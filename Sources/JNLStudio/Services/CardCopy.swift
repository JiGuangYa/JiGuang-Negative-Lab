import Foundation
import JNLCore

/// Card input is read-only. A DCIM tree on a fixed disk also works (for
/// example, a disk image from a card reader), with its tree as the boundary.
struct CardSource: Sendable {
    let roots: Set<URL>
    let devices: Set<UInt64>
    let files: [URL]
    let sizes: [URL: Int64]
    let bytes: Int64

    static func inspect(_ files: [URL]) throws -> Self? {
        var roots = Set<URL>(), devices = Set<UInt64>()
        let folders = Dictionary(grouping: files) { $0.deletingLastPathComponent() }
        for folder in folders.keys {
            try Task.checkCancellation()
            if let disk = VerifiedStorage.cardVolume(folder) {
                roots.insert(disk)
                devices.insert(try VerifiedStorage.volume(folder))
            } else {
                var part = folder
                while part.pathComponents.count > 1 {
                    if part.lastPathComponent.lowercased() == "dcim" {
                        roots.insert(part.deletingLastPathComponent())
                        break
                    }
                    let above = part.deletingLastPathComponent()
                    guard above.path.count < part.path.count else { break }
                    part = above
                }
            }
        }
        guard !roots.isEmpty else { return nil }
        // A file picker may have selected just one of a camera's RAW/JPEG pair.
        var paired = Set(files)
        for (folder, selected) in folders {
            try Task.checkCancellation()
            let raw = Set(selected.filter(StudioGeometry.isRAW).map(stem))
            let jpeg = Set(selected.filter(isJPEG).map(stem))
            guard !raw.isEmpty || !jpeg.isEmpty else { continue }
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                if (isJPEG(file) && raw.contains(stem(file))) || (StudioGeometry.isRAW(file) && jpeg.contains(stem(file))) {
                    paired.insert(file)
                }
            }
        }
        var total: Int64 = 0, sizes = [URL: Int64]()
        for file in paired {
            try Task.checkCancellation()
            let size = try CardCopy.size(file)
            guard size > 0, total <= Int64.max - size else { throw CocoaError(.fileReadCorruptFile) }
            sizes[file] = size
            total += size
        }
        let ordered = paired.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return Self(roots: roots, devices: devices, files: ordered, sizes: sizes, bytes: total)
    }

    private static func stem(_ file: URL) -> String { file.deletingPathExtension().lastPathComponent.lowercased() }
    private static func isJPEG(_ file: URL) -> Bool { ["jpeg", "jpg"].contains(file.pathExtension.lowercased()) }

    func allows(_ folder: URL) throws -> Bool {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let device = try VerifiedStorage.volume(folder)
        // A junction or another mount point can lead back to the same physical card.
        guard !devices.contains(device) else { return false }
        for root in roots {
            let base = root.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            if path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/") { return false }
        }
        return true
    }
}

struct CardCopy: Sendable {
    let folder: URL
    let device: UInt64
    private let sizes: [URL: Int64]

    init(source: CardSource, parent: URL, name: String) throws {
        let safe = ExportFilenameTemplate.sanitizedComponent(name)
        let parent = parent.resolvingSymlinksInPath().standardizedFileURL
        guard try source.allows(parent) else { throw CocoaError(.fileWriteNoPermission) }
        sizes = source.sizes
        device = try VerifiedStorage.volume(parent)
        folder = parent.appendingPathComponent(safe.isEmpty ? "JNL" : safe, isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard try source.allows(folder) else { throw CocoaError(.fileWriteNoPermission) }
        try checkFolder()
    }

    func checkFolder() throws {
        guard try FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory,
              try VerifiedStorage.volume(folder) == device else { throw CocoaError(.fileWriteNoPermission) }
    }

    static func size(_ url: URL) throws -> Int64 {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular, let bytes = values[.size] as? NSNumber
        else { throw CocoaError(.fileReadUnknown) }
        return bytes.int64Value
    }

    /// Compare every byte, including EOF, rather than a sampled fingerprint.
    /// Two bounded buffers suffice even for a multi-gigabyte scan.
    static func identical(_ source: URL, _ copy: URL, bytes: Int64,
                          afterBlock: () throws -> Void = {}) throws -> Bool {
        try Task.checkCancellation()
        guard bytes > 0, try size(copy) == bytes,
              let left = SourceFileRevision(source), left.size == bytes,
              let right = SourceFileRevision(copy), right.size == bytes else { return false }
        let original = try FileHandle(forReadingFrom: source)
        defer { try? original.close() }
        let disk = try FileHandle(forReadingFrom: copy)
        defer { try? disk.close() }
        var remaining = bytes
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, 1024 * 1024))
            guard let block = try original.read(upToCount: count), !block.isEmpty,
                  try disk.read(upToCount: block.count) == block else { return false }
            remaining -= Int64(block.count)
            try afterBlock()
        }
        let more = try original.read(upToCount: 1)
        let extra = try disk.read(upToCount: 1)
        try Task.checkCancellation()
        return more?.isEmpty != false && extra?.isEmpty != false
            && SourceFileRevision(source) == left && SourceFileRevision(copy) == right
    }

    func copy(_ source: URL, beforeVerify: (URL) throws -> Void = { _ in }) throws -> URL {
        try Task.checkCancellation()
        try checkFolder()
        let bytes = try Self.size(source)
        guard bytes > 0, sizes[source] == bytes else { throw CocoaError(.fileReadCorruptFile) }
        var target = folder.appendingPathComponent(source.lastPathComponent), number = 1
        while FileManager.default.fileExists(atPath: target.path) {
            try Task.checkCancellation()
            if try Self.identical(source, target, bytes: bytes) { return target }
            number += 1
            let stem = source.deletingPathExtension().lastPathComponent
            target = folder.appendingPathComponent("\(stem) \(number)").appendingPathExtension(source.pathExtension)
        }

        let part = folder.appendingPathComponent(".jnl-\(UUID().uuidString).part")
        try Data().write(to: part, options: .withoutOverwriting)
        defer { if (try? checkFolder()) != nil { try? FileManager.default.removeItem(at: part) } }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: part)
        do {
            var total: Int64 = 0
            while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: block)
                total += Int64(block.count)
            }
            guard total == bytes else { throw CocoaError(.fileReadCorruptFile) }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try beforeVerify(part)
        guard try Self.identical(source, part, bytes: bytes) else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        try checkFolder()
        try VerifiedStorage.publish(part, to: target, replace: false)
        return target
    }
}
