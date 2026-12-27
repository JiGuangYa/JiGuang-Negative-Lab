import Foundation
import JNLCore

/// One roll in one file, see docs/jnlroll-format.md: what is known about it,
/// how its photos are developed, the LUTs they use and, when wanted, the
/// originals. It names no folder of the computer it was made on.
package struct RollPackage: Sendable {
    package static let fileExtension = "jnlroll"
    static let originals = "originals/"
    private static let version = 1
    private static let documentLimit: Int64 = 128 << 20
    private static let looksLimit: Int64 = 256 << 20

    struct Manifest: Codable, Sendable {
        struct Entry: Codable, Sendable {
            let path: String
            let bytes: Int64
            let sha256: String
            /// When an original was last changed.
            var modified: Date?
        }
        let format: String
        let version: Int
        let name: String
        let created: Date
        let photos: Int
        let entries: [Entry]
    }

    /// Only this is needed to find out whether the rest can be read.
    private struct Header: Codable { let format: String; let version: Int }

    private struct Document: Codable {
        var roll: FilmRoll
        /// Photo by photo the name of its original, with subfolders.
        let files: [String: String]
    }

    /// Reports the files done, how many there are and the next one.
    typealias Progress = @Sendable (Int, Int, String) -> Void

    let url: URL
    let roll: FilmRoll
    let looks: [ColorLook]
    /// The original of each photo, below the folder it is looked for in.
    let files: [UUID: String]
    /// The originals that are in the package.
    let contained: [String: (entry: StoredZip.Entry, sha256: String, modified: Date?)]
    var bytes: Int64 { contained.values.reduce(0) { $0 + $1.entry.bytes } }

    // MARK: Writing

    /// Each original once, under a name that both systems can store.
    static func names(for roll: FilmRoll) -> [URL: String] {
        let folder = roll.sourceFolder.map { $0.standardizedFileURL.pathComponents } ?? []
        var result: [URL: String] = [:], taken = Set<String>()
        for url in roll.assets.map(\.url) where result[url] == nil {
            let parts = url.standardizedFileURL.pathComponents
            let inside = !folder.isEmpty && parts.count > folder.count && Array(parts.prefix(folder.count)) == folder
            let own = (inside ? Array(parts.dropFirst(folder.count)) : [url.lastPathComponent]).map(StoredZip.boundedName)
            var path = own.joined(separator: "/"), number = 2
            if path.utf8.count > 700 { path = StoredZip.boundedName(url.lastPathComponent) }
            let first = path
            while !taken.insert(path.lowercased()).inserted {
                path = "\(number)/\(first)"
                number += 1
            }
            result[url] = path
        }
        return result
    }

    static func usedLooks(_ asset: FilmAsset) -> Set<UUID> {
        var result = Set((asset.snapshots ?? []).compactMap(\.adjustments.colorLookID))
        for id in [asset.adjustments.colorLookID, asset.otherDevelopment?.adjustments.colorLookID] {
            if let id { result.insert(id) }
        }
        return result
    }

    /// Writes next to files that are there, never over them.
    static func write(_ source: FilmRoll, looks: [ColorLook], originals: Set<URL>, in folder: URL,
                      progress: Progress = { _, _, _ in }) throws -> URL {
        var roll = source
        roll.assets.removeAll { $0.trashedAt != nil }
        guard !roll.assets.isEmpty else { throw RollPackageError.empty }
        let names = names(for: roll)
        var files: [String: String] = [:], used = Set<UUID>()
        for index in roll.assets.indices {
            files[roll.assets[index].id.uuidString] = names[roll.assets[index].url]
            roll.assets[index].url = URL(string: "file:///original")!
            // Names a file on this computer.
            roll.assets[index].lastExport = nil
            used.formUnion(usedLooks(roll.assets[index]))
        }
        roll.sourceFolder = nil
        roll.removedAt = nil

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let stage = folder.appendingPathComponent(".jnl-\(UUID().uuidString).part")
        defer {
            try? FileManager.default.removeItem(at: stage)
        }
        let zip = try StoredZip.Writer(stage)
        defer { zip.abandon() }
        var entries: [Manifest.Entry] = []
        func add(_ path: String, _ data: Data) throws {
            entries.append(.init(path: path, bytes: Int64(data.count), sha256: try zip.add(path, data)))
        }
        try add("roll.json", encoder.encode(Document(roll: roll, files: files)))
        for look in looks where used.contains(look.id) { try add("looks/\(look.id.uuidString).json", encoder.encode(look)) }
        let wanted = names.filter { originals.contains($0.key) }.sorted { $0.value < $1.value }
        for (index, original) in wanted.enumerated() {
            let name = original.key.lastPathComponent
            progress(index, wanted.count, name)
            do {
                let file = original.key.resolvingSymlinksInPath()
                let bytes = try CardCopy.size(file)
                let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                let path = Self.originals + original.value
                let sha = try zip.add(path, bytes: bytes) { try input.read(upToCount: StoredZip.pieceSize) }
                let afterBytes = try CardCopy.size(file)
                let afterModified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
                guard afterBytes == bytes, afterModified == modified else { throw RollPackageError.original(name) }
                entries.append(.init(path: path, bytes: bytes, sha256: sha, modified: modified))
            } catch RollPackageError.original {
                throw RollPackageError.original(name)
            }
        }
        progress(wanted.count, wanted.count, "")
        let manifest = Manifest(format: fileExtension, version: version, name: roll.name, created: .now,
                                photos: roll.assets.count, entries: entries)
        _ = try zip.add("manifest.json", encoder.encode(manifest))
        try zip.finish()
        try Task.checkCancellation()
        return try publish(stage, as: fileName(roll.name), in: folder)
    }

    static func fileName(_ name: String) -> String {
        let clean = ExportFilenameTemplate.sanitizedComponent(name)
        return clean.isEmpty ? "Roll" : StoredZip.safeName(String(clean.prefix(80)))
    }

    private static func publish(_ stage: URL, as name: String, in folder: URL) throws -> URL {
        let files = FileManager.default
        for number in 1...999 {
            let target = folder.appendingPathComponent(number == 1 ? name : "\(name) \(number)").appendingPathExtension(fileExtension)
            guard !files.fileExists(atPath: target.path) else { continue }
            do {
                try VerifiedStorage.publish(stage, to: target, replace: false)
                return target
            } catch {
                if files.fileExists(atPath: target.path) { continue }
                // Some memory cards and network drives have no exclusive
                // rename. This move refuses a file that is there as well.
                try files.moveItem(at: stage, to: target)
                return target
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    // MARK: Reading

    /// Reads all but the originals, and believes nothing it has not checked.
    init(reading url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let zipEntries = try StoredZip.entries(of: file)
        let entries = Dictionary(uniqueKeysWithValues: zipEntries.map { ($0.path, $0) })
        func content(_ path: String, limit: Int64) throws -> (data: Data, sha256: String) {
            guard let entry = entries[path], entry.bytes <= limit else { throw RollPackageError.damaged }
            var data = Data(capacity: Int(entry.bytes))
            let sha = try StoredZip.read(entry, of: file) { data += $0 }
            return (data, sha)
        }
        func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
            do { return try JSONDecoder().decode(type, from: data) } catch { throw RollPackageError.damaged }
        }
        let head = try content("manifest.json", limit: 16 << 20).data
        let header = try decode(Header.self, head)
        guard header.format == Self.fileExtension, header.version >= 1 else { throw RollPackageError.damaged }
        guard header.version <= Self.version else { throw RollPackageError.newer }
        let manifest = try decode(Manifest.self, head)
        let hexadecimal = Set("0123456789abcdef".utf8)
        guard manifest.name.utf8.count <= 1_024, manifest.created.timeIntervalSince1970.isFinite,
              manifest.entries.count <= StoredZip.entryLimit else { throw RollPackageError.damaged }
        var listed: [String: Manifest.Entry] = [:]
        for item in manifest.entries {
            guard StoredZip.isSafe(item.path), item.path != "manifest.json",
                  item.path == "roll.json" || item.path.hasPrefix("looks/") || item.path.hasPrefix(Self.originals),
                  item.bytes >= 0, item.bytes < (1 << 32), item.sha256.utf8.count == 64,
                  item.sha256.utf8.allSatisfy(hexadecimal.contains),
                  item.modified?.timeIntervalSince1970.isFinite ?? true,
                  listed.updateValue(item, forKey: item.path) == nil,
                  entries[item.path]?.bytes == item.bytes
            else { throw RollPackageError.damaged }
        }
        // Every non-manifest ZIP entry must be described exactly once. This
        // keeps an attacker from hiding unchecked payloads in the archive.
        guard entries.count == listed.count + 1, entries["manifest.json"] != nil,
              zipEntries.filter({ $0.path != "manifest.json" }).allSatisfy({ listed[$0.path] != nil }),
              listed["roll.json"] != nil else { throw RollPackageError.damaged }
        func checked(_ path: String, limit: Int64) throws -> Data {
            let (data, sha) = try content(path, limit: limit)
            guard listed[path]?.sha256 == sha else { throw RollPackageError.damaged }
            return data
        }
        let document = try decode(Document.self, checked("roll.json", limit: Self.documentLimit))
        let assetIDs = Set(document.roll.assets.map(\.id))
        guard manifest.photos == document.roll.assets.count, !document.roll.assets.isEmpty,
              assetIDs.count == document.roll.assets.count,
              document.files.count == assetIDs.count,
              Set(document.files.keys) == Set(assetIDs.map(\.uuidString))
        else { throw RollPackageError.damaged }

        var looks: [ColorLook] = [], room = Self.looksLimit
        for path in listed.keys.sorted() where path.hasPrefix("looks/") {
            room -= listed[path]!.bytes
            guard room >= 0 else { throw RollPackageError.damaged }
            looks.append(try decode(ColorLook.self, checked(path, limit: Self.looksLimit)))
        }
        guard Set(looks.map(\.id)).count == looks.count else { throw RollPackageError.damaged }

        var files: [UUID: String] = [:], contained: [String: (entry: StoredZip.Entry, sha256: String, modified: Date?)] = [:]
        for asset in document.roll.assets {
            guard let path = document.files[asset.id.uuidString], StoredZip.isSafe(path) else { throw RollPackageError.damaged }
            files[asset.id] = path
            // Pictures only: nothing that could be started is ever unpacked.
            if let item = listed[Self.originals + path], let entry = entries[item.path],
               StudioGeometry.supportedExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
                contained[path] = (entry, item.sha256, item.modified)
            }
        }
        self.files = files
        self.contained = contained
        self.looks = looks
        var roll = document.roll
        roll.sourceFolder = nil
        roll.removedAt = nil
        _ = roll.upgradeSavedData()
        if roll.flatFieldProfile?.isValid == false { roll.flatFieldProfile = nil }
        self.roll = roll
    }

    /// Unpacks the originals into a new folder, all of them or none.
    func extract(into folder: URL, progress: Progress = { _, _, _ in }) throws -> [String: URL] {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            // Never let an existing or newly-arrived symlink redirect an
            // extracted path outside the folder the user chose. Creating all
            // components one by one also avoids FileManager following a
            // symlink when `withIntermediateDirectories` is true.
            func createDirectoryWithoutSymlink(_ directory: URL) throws {
                let root = folder.standardizedFileURL
                let destination = directory.standardizedFileURL
                let rootComponents = root.pathComponents
                let destinationComponents = destination.pathComponents
                guard destinationComponents.starts(with: rootComponents) else { throw RollPackageError.damaged }
                let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
                    throw RollPackageError.damaged
                }
                var current = root
                for component in destinationComponents.dropFirst(rootComponents.count) {
                    current.appendPathComponent(component, isDirectory: true)
                    let values = try? current.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if values?.isSymbolicLink == true { throw RollPackageError.damaged }
                    if values?.isDirectory == true { continue }
                    try manager.createDirectory(at: current, withIntermediateDirectories: false)
                }
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var result: [String: URL] = [:]
            for (path, item) in contained.sorted(by: { $0.key < $1.key }) {
                let target = folder.appendingPathComponent(path)
                progress(result.count, contained.count, target.lastPathComponent)
                try createDirectoryWithoutSymlink(target.deletingLastPathComponent())
                let targetValues = try? target.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard targetValues?.isSymbolicLink != true else { throw RollPackageError.damaged }
                try Data().write(to: target, options: .withoutOverwriting)
                let output = try FileHandle(forWritingTo: target)
                do {
                    let sha = try StoredZip.read(item.entry, of: file) { try output.write(contentsOf: $0) }
                    guard sha == item.sha256 else { throw RollPackageError.damaged }
                    try output.synchronize()
                    try output.close()
                } catch {
                    try? output.close()
                    throw error
                }
                if let modified = item.modified { try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: target.path) }
                result[path] = target
            }
            progress(result.count, contained.count, "")
            return result
        } catch {
            // The folder was made here, so all of it is ours.
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}
