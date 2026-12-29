import Foundation

/// A small review for the window. The bridge never accepts a list of files or
/// a destination from a recovery command, only the id of the offered attempt.
package struct InterruptedImport: Codable, Equatable, Sendable {
    package let id: UUID
    package let count: Int
    package let first: String
    package let destination: String
    package let separateRolls: Bool?
    package let canResume: Bool
}

extension LibraryStorageLocations {
    var importRequest: URL { library.appendingPathExtension("import") }
}

/// No edits, security bookmarks, temporary filenames or credentials. The
/// first imported asset takes the attempt id, so even a deliberate re-import
/// can be recognized after the library was committed but before cleanup.
struct ImportRequest: Codable, Sendable {
    struct Header: Codable, Sendable {
        let width: Int
        let height: Int
        let orientation: Int
        let captured: Date?

        init(_ metadata: ImageMetadata) {
            width = metadata.pixelWidth
            height = metadata.pixelHeight
            orientation = metadata.sourceOrientation
            captured = metadata.capturedAt
        }

        var isValid: Bool {
            width > 0 && height > 0 && !width.multipliedReportingOverflow(by: height).overflow
        }

        var metadata: ImageMetadata {
            ImageMetadata(pixelWidth: width, pixelHeight: height, sourceOrientation: orientation, capturedAt: captured)
        }
    }

    struct Item: Codable, Sendable {
        let url: URL
        /// nil only for an explicit link that was already offline.
        let revision: SourceFileRevision?
        var header: Header?

        static func capture(_ files: [URL], offline: Set<URL> = []) throws -> [Self] {
            try files.map { url in
                try Task.checkCancellation()
                let item = Item(url: url, revision: SourceFileRevision(url))
                guard item.revision != nil || offline.contains(url), item.isCurrent else { throw Failure.source(url) }
                return item
            }
        }

        var isCurrent: Bool {
            if let revision {
                return SourceFileRevision(url) == revision && FileManager.default.isReadableFile(atPath: url.path)
            }
            return !FileManager.default.fileExists(atPath: url.path)
        }
    }

    struct Card: Codable, Sendable {
        let items: [Item]
        let parent: URL
        let second: URL?
    }

    var version = 1
    let id: UUID
    let owner: URL
    let lock: OriginalIdentity
    let base: String
    let target: UUID?
    let folder: URL
    var items: [Item]
    var card: Card?
    var reference = false
    var split: Bool?
    /// A trash-only operation creates no new first asset.
    var restoredOnly: [UUID]?

    /// Structural changes invalidate old choices. Pending ratings, adjustments
    /// and other edits stay live and are merged only at publication.
    static func signature(_ rolls: [FilmRoll]) -> String {
        var data = Data()
        for roll in rolls {
            data.append(contentsOf: roll.id.uuidString.utf8)
            data.append(roll.removedAt == nil ? 0 : 1)
            for photo in roll.assets {
                data.append(contentsOf: photo.id.uuidString.utf8)
                data.append(contentsOf: photo.url.absoluteString.utf8)
                data.append(photo.trashedAt == nil ? 0 : 1)
            }
        }
        return LibraryJournal.checksum(data)
    }

    func checkFiles() throws {
        for item in items + (card?.items ?? []) {
            try Task.checkCancellation()
            guard item.isCurrent else { throw Failure.source(item.url) }
        }
    }

    enum Failure: Error {
        case source(URL)
        case record
    }
}

/// The lock and the version of the one known sibling guard creation, updates
/// and removal. In particular, no path decoded from the request is removed.
struct ImportFile: Sendable {
    var request: ImportRequest
    var revision: SourceFileRevision?

    private static let maximum = 64 * 1024 * 1024
    private static let prefix = "JNL-Import-1 "

    private static func valid(_ file: URL) -> Bool {
        file.isFileURL && file.baseURL == nil && !file.path.isEmpty && !file.path.utf8.contains(0)
            && StudioGeometry.supportedExtensions.contains(file.pathExtension.lowercased())
    }

    static func load(_ library: URL, writer: LibraryWriter) throws -> Self? {
        let path = library.appendingPathExtension("import")
        guard FileManager.default.fileExists(atPath: path.path), writer.ownsImports() else { return nil }
        guard let revision = SourceFileRevision(path), revision.size <= maximum,
              (try? OriginalIdentity(path)) != nil else { throw ImportRequest.Failure.record }
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: Int(revision.size) + 1), data.count == revision.size,
              let end = data.firstIndex(of: 10), end == prefix.utf8.count + 16 else { throw ImportRequest.Failure.record }
        let body = data.suffix(from: end + 1)
        let header = prefix + LibraryJournal.checksum(body)
        let retired = data.first == 0
        guard (retired || data.first == header.utf8.first),
              data[1..<end].elementsEqual(header.utf8.dropFirst()) else { throw ImportRequest.Failure.record }
        let value = try JSONDecoder().decode(ImportRequest.self, from: body)
        guard value.version == 1, value.owner == library,
              value.lock == (try OriginalIdentity(library.appendingPathExtension("lock"))),
              value.folder.isFileURL, !value.items.isEmpty, !value.base.isEmpty,
              value.items.allSatisfy({ valid($0.url) && ($0.header == nil || ($0.header?.isValid == true && $0.revision != nil)) }),
              value.card?.items.allSatisfy({ valid($0.url) && $0.revision != nil }) != false,
              value.card?.parent.isFileURL != false, value.card?.second?.isFileURL != false,
              revision == SourceFileRevision(path), writer.ownsImports()
        else { throw ImportRequest.Failure.record }
        let file = ImportFile(request: value, revision: revision)
        if retired {
            if file.owns(path, writer: writer) { try? VerifiedStorage.removeFile(path) }
            return nil
        }
        return file
    }

    func owns(_ path: URL, writer: LibraryWriter) -> Bool {
        guard writer.ownsImports(), let revision, (try? OriginalIdentity(path)) != nil else { return false }
        return revision == SourceFileRevision(path)
    }

    func save(_ path: URL, writer: LibraryWriter, beforeVerify: (URL) throws -> Void = { _ in }) throws -> SourceFileRevision {
        try Task.checkCancellation()
        let body = try JSONEncoder().encode(request)
        var data = Data((Self.prefix + LibraryJournal.checksum(body) + "\n").utf8)
        data.append(body)
        guard data.count <= Self.maximum, writer.ownsImports() else { throw ImportRequest.Failure.record }
        try VerifiedStorage.write(data, to: path, replace: revision != nil, beforeVerify: beforeVerify, allowed: {
            !Task.isCancelled && (revision == nil ? writer.ownsImports() : owns(path, writer: writer))
        })
        guard let stamp = SourceFileRevision(path) else { throw ImportRequest.Failure.record }
        return stamp
    }

    func remove(_ path: URL, writer: LibraryWriter) throws {
        let identity = try OriginalIdentity(path)
        guard owns(path, writer: writer) else { throw ImportRequest.Failure.record }
        do { try VerifiedStorage.removeFile(path) }
        catch {
            guard owns(path, writer: writer) else { throw error }
            try identity.retireRequest(at: path)
        }
    }
}
