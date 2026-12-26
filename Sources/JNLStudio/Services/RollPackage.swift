import Foundation
import JNLCore

/// Errors raised while reading or writing a `.jnlroll` package.
package enum RollPackageError: Error, Equatable, Sendable {
    case invalidArchive
    case unsupportedVersion(Int)
    case unsafePath
    case duplicateEntry
    case entryTooLarge
    case archiveTooLarge
    case checksumMismatch
    case missingManifest
    case cancelled
}

/// The small, documented manifest at the root of every roll package.
package struct RollPackageManifest: Codable, Equatable, Sendable {
    package static let currentVersion = 1
    package let format: String
    package let version: Int
    package let rollID: UUID
    package let rollName: String
    package let createdAt: Date
    package let includesOriginals: Bool
    package let entries: [Entry]

    package struct Entry: Codable, Equatable, Sendable {
        package let path: String
        package let bytes: Int
        package let checksum: String

        package init(path: String, bytes: Int, checksum: String) {
            self.path = path
            self.bytes = bytes
            self.checksum = checksum
        }
    }

    package init(roll: FilmRoll, includesOriginals: Bool, entries: [Entry]) {
        format = "jnlroll"
        version = Self.currentVersion
        rollID = roll.id
        rollName = String(roll.name.prefix(200))
        createdAt = roll.createdAt
        self.includesOriginals = includesOriginals
        self.entries = entries
    }
}

/// The decoded contents of a package. `roll` has new IDs only when the caller
/// asks for them, and all source URLs are relative until it is linked to a
/// folder. This keeps an archive portable and free of user paths.
package struct RollPackageContents: Sendable {
    package let manifest: RollPackageManifest
    package var roll: FilmRoll
    package let looks: [ColorLook]
    package let originals: [String: Data]

    package init(manifest: RollPackageManifest, roll: FilmRoll, looks: [ColorLook], originals: [String: Data]) {
        self.manifest = manifest
        self.roll = roll
        self.looks = looks
        self.originals = originals
    }
}

/// A deliberately simple ZIP container. Entries are stored without deflate so
/// extraction has a fixed memory bound and cannot be used as a decompression
/// bomb. The manifest and each payload carry a checksum as a second guard.
package enum RollPackage {
    package static let extensionName = "jnlroll"
    package static let maxArchiveBytes = 512 * 1024 * 1024
    package static let maxEntryBytes = 128 * 1024 * 1024
    package static let maxEntries = 4_096

    package typealias Progress = @Sendable (Double) -> Void
    package typealias IsCancelled = @Sendable () -> Bool

    package static func write(
        roll input: FilmRoll,
        looks: [ColorLook] = [],
        to destination: URL,
        includeOriginals: Bool = false,
        progress: @escaping Progress = { _ in },
        isCancelled: @escaping IsCancelled = { false }
    ) throws {
        guard destination.pathExtension.lowercased() == extensionName else { throw RollPackageError.invalidArchive }
        try checkCancelled(isCancelled)
        let base = input.sourceFolder?.standardizedFileURL
            ?? input.assets.first?.url.deletingLastPathComponent().standardizedFileURL
        var roll = input
        roll.sourceFolder = nil
        roll.assets = input.assets.map { asset in
            var copy = asset
            copy.url = URL(string: relativePath(asset.url, from: base)) ?? URL(fileURLWithPath: relativePath(asset.url, from: base))
            return copy
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let rollData = try encoder.encode(roll)
        var files: [(String, Data)] = [("roll.json", rollData)]
        var usedLookIDs = Set<UUID>()
        for asset in input.assets {
            if let id = asset.adjustments.colorLookID { usedLookIDs.insert(id) }
            for snapshot in asset.snapshots ?? [] { if let id = snapshot.adjustments.colorLookID { usedLookIDs.insert(id) } }
        }
        for look in looks where usedLookIDs.contains(look.id) {
            try checkCancelled(isCancelled)
            files.append(("looks/\(look.id.uuidString).json", try encoder.encode(look)))
        }
        if includeOriginals {
            for asset in input.assets {
                try checkCancelled(isCancelled)
                let path = "originals/" + relativePath(asset.url, from: base)
                guard safe(path), let values = try? asset.url.resourceValues(forKeys: [.fileSizeKey]),
                      let size = values.fileSize, size <= maxEntryBytes else { throw RollPackageError.entryTooLarge }
                files.append((path, try Data(contentsOf: asset.url)))
                progress(Double(files.count) / Double(max(1, input.assets.count + 2)))
            }
        }
        let entries = files.map { RollPackageManifest.Entry(path: $0.0, bytes: $0.1.count, checksum: checksum($0.1)) }
        let manifest = RollPackageManifest(roll: input, includesOriginals: includeOriginals, entries: entries)
        files.insert(("manifest.json", try encoder.encode(manifest)), at: 0)
        try checkCancelled(isCancelled)
        try writeZip(files, to: destination, progress: progress, isCancelled: isCancelled)
        progress(1)
    }

    package static func read(
        from url: URL,
        sourceFolder: URL? = nil,
        remapIDs: Bool = true,
        progress: @escaping Progress = { _ in },
        isCancelled: @escaping IsCancelled = { false }
    ) throws -> RollPackageContents {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size >= 22, size <= maxArchiveBytes else { throw RollPackageError.archiveTooLarge }
        let data = try Data(contentsOf: url)
        let files = try readZip(data, progress: progress, isCancelled: isCancelled)
        guard let manifestData = files["manifest.json"] else { throw RollPackageError.missingManifest }
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(RollPackageManifest.self, from: manifestData)
        guard manifest.format == "jnlroll" else { throw RollPackageError.invalidArchive }
        guard manifest.version <= RollPackageManifest.currentVersion else { throw RollPackageError.unsupportedVersion(manifest.version) }
        for entry in manifest.entries {
            guard let payload = files[entry.path], payload.count == entry.bytes, checksum(payload) == entry.checksum else {
                throw RollPackageError.checksumMismatch
            }
        }
        guard let rollData = files["roll.json"] else { throw RollPackageError.invalidArchive }
        var roll = try decoder.decode(FilmRoll.self, from: rollData)
        guard roll.sourceFolder == nil, roll.assets.allSatisfy({ !$0.url.path.hasPrefix("/") && safe($0.url.path) }) else {
            throw RollPackageError.unsafePath
        }
        if let sourceFolder {
            roll.sourceFolder = sourceFolder.standardizedFileURL
            for index in roll.assets.indices {
                let relative = roll.assets[index].url.path
                roll.assets[index].url = sourceFolder.appendingPathComponent(relative)
            }
        }
        if remapIDs {
            let oldRollID = roll.id
            let newRollID = UUID()
            roll = remap(roll, rollID: oldRollID, newRollID: newRollID)
        }
        var looks = [ColorLook]()
        for entry in manifest.entries where entry.path.hasPrefix("looks/") {
            if let payload = files[entry.path], let look = try? decoder.decode(ColorLook.self, from: payload) { looks.append(look) }
        }
        let originals = files.filter { $0.key.hasPrefix("originals/") }
        return RollPackageContents(manifest: manifest, roll: roll, looks: looks, originals: originals)
    }

    private static func remap(_ roll: FilmRoll, rollID: UUID, newRollID: UUID) -> FilmRoll {
        // Asset IDs are intentionally changed on import so importing a package
        // never silently collides with a roll already in the library.
        var result = roll
        result = FilmRoll(id: newRollID, name: roll.name, createdAt: roll.createdAt, sourceFolder: roll.sourceFolder,
                          filmStock: roll.filmStock, filmCamera: roll.filmCamera, filmLens: roll.filmLens,
                          ratedISO: roll.ratedISO, rollNotes: roll.rollNotes, processing: roll.processing,
                          rawOrientationPolicy: roll.rawOrientationPolicy, flatFieldProfile: roll.flatFieldProfile,
                          assets: [])
        result.kind = roll.kind
        var idMap = [UUID: UUID]()
        for asset in roll.assets {
            var copy = asset
            let id = UUID(); idMap[asset.id] = id; copy = replacingID(copy, with: id)
            result.assets.append(copy)
        }
        for index in result.assets.indices {
            if let source = result.assets[index].sourceAssetID { result.assets[index].sourceAssetID = idMap[source] }
            if let copy = result.assets[index].copyOf { result.assets[index].copyOf = idMap[copy] }
        }
        return result
    }

    private static func replacingID(_ asset: FilmAsset, with id: UUID) -> FilmAsset {
        var copy = asset
        // FilmAsset's ID is immutable. Re-encode only that object through its
        // stable Codable representation, which also preserves future fields.
        guard var object = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(asset))) as? [String: Any] else { return copy }
        object["id"] = id.uuidString
        if let data = try? JSONSerialization.data(withJSONObject: object), let decoded = try? JSONDecoder().decode(FilmAsset.self, from: data) { copy = decoded }
        return copy
    }

    private static func relativePath(_ url: URL, from base: URL?) -> String {
        let path = url.standardizedFileURL.path
        if let base {
            let root = base.standardizedFileURL.path
            if path == root { return url.lastPathComponent }
            if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        }
        return url.lastPathComponent
    }

    private static func safe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":" ) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { $0 != "" && $0 != "." && $0 != ".." }
    }

    private static func checkCancelled(_ isCancelled: IsCancelled) throws {
        if isCancelled() || Task.isCancelled { throw RollPackageError.cancelled }
    }

    private struct ZipEntry { let name: String; let data: Data }

    private static func writeZip(_ files: [(String, Data)], to destination: URL, progress: Progress, isCancelled: IsCancelled) throws {
        guard files.count <= maxEntries, files.allSatisfy({ safe($0.0) && $0.1.count <= maxEntryBytes }) else { throw RollPackageError.entryTooLarge }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".jnlroll-\(UUID().uuidString).part")
        var output = Data(); var central = Data(); var offset: UInt32 = 0
        for (index, file) in files.enumerated() {
            try checkCancelled(isCancelled)
            let bytes = Array(file.1); let crc = crc32(bytes)
            appendUInt32(0x04034b50, to: &output); appendUInt16(20, to: &output); appendUInt16(0, to: &output)
            appendUInt16(0, to: &output); appendUInt16(0, to: &output); appendUInt16(0, to: &output)
            appendUInt32(crc, to: &output); appendUInt32(UInt32(bytes.count), to: &output); appendUInt32(UInt32(bytes.count), to: &output)
            appendUInt16(UInt16(file.0.utf8.count), to: &output); appendUInt16(0, to: &output); output.append(contentsOf: file.0.utf8); output.append(contentsOf: bytes)
            appendUInt32(0x02014b50, to: &central); appendUInt16(20, to: &central); appendUInt16(20, to: &central); appendUInt16(0, to: &central)
            appendUInt16(0, to: &central); appendUInt16(0, to: &central); appendUInt16(0, to: &central); appendUInt32(crc, to: &central)
            appendUInt32(UInt32(bytes.count), to: &central); appendUInt32(UInt32(bytes.count), to: &central); appendUInt16(UInt16(file.0.utf8.count), to: &central)
            appendUInt16(0, to: &central); appendUInt16(0, to: &central); appendUInt16(0, to: &central); appendUInt16(0, to: &central); appendUInt32(0, to: &central); appendUInt32(offset, to: &central)
            central.append(contentsOf: file.0.utf8); offset = UInt32(output.count); progress(Double(index + 1) / Double(files.count))
        }
        let centralOffset = UInt32(output.count); output.append(central)
        appendUInt32(0x06054b50, to: &output); appendUInt16(0, to: &output); appendUInt16(0, to: &output); appendUInt16(UInt16(files.count), to: &output); appendUInt16(UInt16(files.count), to: &output); appendUInt32(UInt32(central.count), to: &output); appendUInt32(centralOffset, to: &output); appendUInt16(0, to: &output)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try output.write(to: temporary, options: .atomic)
        guard !FileManager.default.fileExists(atPath: destination.path),
              FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            try? FileManager.default.removeItem(at: temporary); throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func readZip(_ data: Data, progress: Progress, isCancelled: IsCancelled) throws -> [String: Data] {
        guard data.count <= maxArchiveBytes else { throw RollPackageError.archiveTooLarge }
        var offset = 0; var entries = [String: Data](); var total = 0
        while offset + 4 <= data.count {
            try checkCancelled(isCancelled)
            let signature = readUInt32(data, offset)
            if signature == 0x04034b50 {
                guard offset + 30 <= data.count else { throw RollPackageError.invalidArchive }
                let method = readUInt16(data, offset + 8), compressed = Int(readUInt32(data, offset + 18)), uncompressed = Int(readUInt32(data, offset + 22)), nameLength = Int(readUInt16(data, offset + 26)), extraLength = Int(readUInt16(data, offset + 28))
                guard method == 0, compressed == uncompressed, compressed <= maxEntryBytes, uncompressed <= maxEntryBytes, offset + 30 + nameLength + extraLength + compressed <= data.count else { throw RollPackageError.entryTooLarge }
                let name = String(decoding: data[(offset + 30)..<(offset + 30 + nameLength)], as: UTF8.self)
                guard safe(name), entries[name] == nil else { throw entries[name] == nil ? RollPackageError.unsafePath : RollPackageError.duplicateEntry }
                let bodyStart = offset + 30 + nameLength + extraLength; let body = Data(data[bodyStart..<(bodyStart + compressed)])
                guard crc32(Array(body)) == readUInt32(data, offset + 14) else { throw RollPackageError.checksumMismatch }
                total += body.count; guard total <= maxArchiveBytes else { throw RollPackageError.archiveTooLarge }; entries[name] = body; offset = bodyStart + compressed; progress(Double(offset) / Double(data.count))
            } else if signature == 0x02014b50 || signature == 0x06054b50 { break }
            else { throw RollPackageError.invalidArchive }
        }
        return entries
    }

    private static func checksum(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf29ce484222325 ^ UInt64(data.count)
        data.withUnsafeBytes { bytes in
            for byte in bytes { hash ^= UInt64(byte); hash &*= 0x100000001b3 }
        }
        return String(format: "%016llx", hash)
    }
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb8_8320 &* (crc & 1)) } }
        return ~crc
    }
    private static func appendUInt16(_ value: UInt16, to data: inout Data) { var value = value.littleEndian; data.append(Data(bytes: &value, count: 2)) }
    private static func appendUInt32(_ value: UInt32, to data: inout Data) { var value = value.littleEndian; data.append(Data(bytes: &value, count: 4)) }
    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 { data[offset..<offset + 2].withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian }
    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 { data[offset..<offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian }
}
