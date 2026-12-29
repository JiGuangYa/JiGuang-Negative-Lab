import Foundation
import JNLCore

/// One snapshot of the live model, including edits not yet folded into
/// library.json. Encoding this value never races a later side-file save.
struct ArchiveSnapshot: Sendable {
    var rolls: [FilmRoll]
    var presets: [DevelopmentPreset] = []
    var templates: [FilmStripTemplate] = []
    var looks: [ColorLook] = []
    var albums: [SmartAlbum] = []
    var photoAlbums: [PhotoAlbum] = []
    var rigs = ScanRigCatalog()
    var queue = ExportQueueDocument()

    func files() throws -> [String: Data] {
        let encoder = JSONEncoder()
        return try [
            "library.json": encoder.encode(rolls),
            "presets.json": encoder.encode(DevelopmentPresetDocument(presets: presets)),
            "film-strip-templates.json": encoder.encode(FilmStripTemplateDocument(templates: templates)),
            "color-looks.json": encoder.encode(ColorLookDocument(looks: looks)),
            "smart-albums.json": encoder.encode(SmartAlbumDocument(albums: albums)),
            LibraryArchive.photoAlbums: encoder.encode(PhotoAlbumDocument(albums: photoAlbums)),
            "scan-rigs.json": encoder.encode(rigs),
            "export-queue.json": encoder.encode(queue)
        ]
    }
}

extension LibraryStorageLocations {
    var archiveFiles: [String: URL] {
        ["library.json": library, "presets.json": developmentPresets, "film-strip-templates.json": filmStripTemplates,
         "color-looks.json": colorLooks, "smart-albums.json": smartAlbums, "scan-rigs.json": scanRigs,
         "export-queue.json": exportQueue, LibraryArchive.photoAlbums: photoAlbums]
    }

    var pendingArchive: URL {
        library.deletingLastPathComponent().appendingPathComponent(library.lastPathComponent + ".restore", isDirectory: true)
    }
}

struct LibraryArchive: Sendable {
    struct Marker: Codable, Sendable {
        let version: Int
        let id: UUID
        let owner: UUID
        let date: Date
        let checksums: [String: String]
    }

    private static let markerName = "JNL-Backup.json"
    /// Backups from before these albums lack the file. Restoring one leaves
    /// the albums that are there.
    static let photoAlbums = "photo-albums.json"
    let marker: Marker
    var files: [String: Data]

    init(snapshot: ArchiveSnapshot, owner: UUID, date: Date = .now) throws {
        self.init(files: try snapshot.files(), owner: owner, date: date)
    }

    init(files: [String: Data], owner: UUID, date: Date, id: UUID = UUID()) {
        self.files = files
        marker = Marker(version: 1, id: id, owner: owner, date: date, checksums: files.mapValues(LibraryJournal.checksum))
    }

    /// A second restore of the same archive needs its own recovery copy.
    func stage(at storage: LibraryStorageLocations, allowed: () -> Bool) throws {
        let transaction = Self(files: files, owner: marker.owner, date: marker.date)
        try transaction.save(in: storage.library.deletingLastPathComponent(), as: storage.pendingArchive, allowed: allowed)
    }

    private static func loadMarker(_ url: URL) throws -> Marker {
        let manager = FileManager.default
        guard try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory,
              try manager.attributesOfItem(atPath: url.appendingPathComponent(markerName).path)[.type] as? FileAttributeType == .typeRegular
        else { throw CocoaError(.fileReadCorruptFile) }
        let marker = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: url.appendingPathComponent(markerName)))
        guard marker.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return marker
    }

    /// The manifest never supplies a path. Only known names are opened.
    init(reading url: URL) throws {
        marker = try Self.loadMarker(url)
        files = [:]
        let names = ["library.json", "presets.json", "film-strip-templates.json", "color-looks.json", "smart-albums.json", "scan-rigs.json", "export-queue.json"]
            + (marker.checksums[Self.photoAlbums] == nil ? [] : [Self.photoAlbums])
        for name in names {
            try Task.checkCancellation()
            let file = url.appendingPathComponent(name)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
            let data = try Data(contentsOf: file)
            guard marker.checksums[name] == LibraryJournal.checksum(data) else { throw CocoaError(.fileReadCorruptFile) }
            files[name] = data
        }
        try validateContents()
    }

    func validateContents() throws {
        let decoder = JSONDecoder()
        let rolls = try decoder.decode([FilmRoll].self, from: files["library.json"]!)
        let looks = try decoder.decode(ColorLookDocument.self, from: files["color-looks.json"]!)
        let presets = try decoder.decode(DevelopmentPresetDocument.self, from: files["presets.json"]!)
        let templates = try decoder.decode(FilmStripTemplateDocument.self, from: files["film-strip-templates.json"]!)
        let albums = try decoder.decode(SmartAlbumDocument.self, from: files["smart-albums.json"]!)
        let photoAlbums = try files[Self.photoAlbums].map { try decoder.decode(PhotoAlbumDocument.self, from: $0) }
        let rigs = try decoder.decode(ScanRigCatalog.self, from: files["scan-rigs.json"]!)
        let queue = try decoder.decode(ExportQueueDocument.self, from: files["export-queue.json"]!)
        let ids = rolls.flatMap { $0.assets.map(\.id) }
        guard Set(queue.jobs.map(\.id)).count == queue.jobs.count,
              Set(rolls.map(\.id)).count == rolls.count, Set(ids).count == ids.count,
              looks.schemaVersion <= ColorLookDocument.currentSchemaVersion, looks.damagedLookCount == 0,
              presets.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion,
              templates.schemaVersion <= FilmStripTemplateDocument.currentSchemaVersion,
              albums.schemaVersion <= SmartAlbumDocument.currentSchemaVersion,
              (photoAlbums?.schemaVersion ?? 0) <= PhotoAlbumDocument.currentSchemaVersion,
              rigs.isReadable,
              queue.schemaVersion <= ExportQueueDocument.currentSchemaVersion else { throw CocoaError(.fileReadCorruptFile) }
    }

    private var name: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HHmmss"
        return "JNL \(format.string(from: marker.date)) \(marker.id.uuidString.prefix(8))"
    }

    /// A disconnected drive must never result in macOS creating a new
    /// directory under /Volumes. The parent must exist already.
    @discardableResult
    func save(in folder: URL, as destination: URL? = nil, validate: Bool = true,
              beforeVerify: (URL) throws -> Void = { _ in }, allowed: () -> Bool = { true }) throws -> URL {
        let manager = FileManager.default
        let stage = folder.appendingPathComponent(".jnl-\(UUID().uuidString).part", isDirectory: true)
        let target = destination ?? folder.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: stage) }
        for (name, data) in files {
            try Task.checkCancellation()
            try VerifiedStorage.write(data, to: stage.appendingPathComponent(name), replace: false,
                                      beforeVerify: beforeVerify, allowed: allowed)
        }
        try VerifiedStorage.write(JSONEncoder().encode(marker), to: stage.appendingPathComponent(Self.markerName), replace: false)
        if validate { _ = try Self(reading: stage) }
        try Task.checkCancellation()
        guard allowed() else { throw CocoaError(.fileWriteNoPermission) }
        try VerifiedStorage.publish(stage, to: target, replace: false)
        if destination == nil { rotate(in: folder, keeping: target, allowed: allowed) }
        return target
    }

    private func rotate(in folder: URL, keeping latest: URL, allowed: () -> Bool) {
        let manager = FileManager.default
        let children = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let copies = children.compactMap { url -> BackupGeneration? in
            guard url.lastPathComponent.hasPrefix("JNL "),
                  (try? manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory,
                  let info = try? Self.loadMarker(url), info.owner == marker.owner,
                  url.lastPathComponent.hasSuffix(String(info.id.uuidString.prefix(8))) else { return nil }
            return BackupGeneration(url: url, date: info.date, bytes: 0)
        }
        for url in BackupGeneration.expired(copies, now: marker.date, monthly: true) where url != latest {
            // Never recursively remove a folder where somebody added files.
            guard allowed(), let contents = try? manager.contentsOfDirectory(atPath: url.path),
                  Set(contents) == Set(files.keys).union([Self.markerName]),
                  let archive = try? Self(reading: url), archive.marker.owner == marker.owner, allowed() else { continue }
            for name in contents { try? manager.removeItem(at: url.appendingPathComponent(name)) }
            if (try? manager.contentsOfDirectory(atPath: url.path))?.isEmpty == true { try? manager.removeItem(at: url) }
        }
    }

    /// Install on startup under the library lock, before loading *any* side
    /// file. If interrupted, replay the exact same verified package next
    /// time. Never overwrite the first recovery copy with a mixed state.
    static func install(at storage: LibraryStorageLocations, allowed: () -> Bool,
                        afterPublication: (String) throws -> Void = { _ in }) throws {
        let ready = storage.pendingArchive, manager = FileManager.default
        let archive = try Self(reading: ready)
        let folder = HistoryBackup(library: storage.library).folder
        let prior = folder.appendingPathComponent("Before-\(archive.marker.id.uuidString)", isDirectory: true)
        let journal = LibraryJournal.location(for: storage.library)
        guard allowed() else { throw CocoaError(.fileWriteNoPermission) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if !manager.fileExists(atPath: prior.path) {
            var originals = try ArchiveSnapshot(rolls: []).files()
            for (key, url) in storage.archiveFiles where manager.fileExists(atPath: url.path) {
                originals[key] = try Data(contentsOf: url)
            }
            if manager.fileExists(atPath: journal.path) {
                let base = originals["library.json"]!
                originals["library.journal"] = try Data(contentsOf: journal)
                if let saved = try? JSONDecoder().decode([FilmRoll].self, from: base),
                   let replay = try? LibraryJournal.replay(saved, of: base, from: journal), replay.count > 0 {
                    originals["library.base.json"] = base
                    originals["library.json"] = try JSONEncoder().encode(replay.rolls)
                }
            }
            // The very reason for recovery may be a damaged original. Keep
            // its bytes even if a normal archive reader would reject them.
            let copy = Self(files: originals, owner: archive.marker.owner, date: .now, id: archive.marker.id)
            try copy.save(in: folder, as: prior, validate: false, allowed: allowed)
        }
        let preserved = try loadMarker(prior)
        guard preserved.id == archive.marker.id else { throw CocoaError(.fileReadCorruptFile) }
        for name in Array(storage.archiveFiles.keys) + ["library.journal", "library.base.json"] {
            if let checksum = preserved.checksums[name] {
                let data = try Data(contentsOf: prior.appendingPathComponent(name))
                guard LibraryJournal.checksum(data) == checksum else { throw CocoaError(.fileReadCorruptFile) }
            } else if storage.archiveFiles[name] != nil, name != Self.photoAlbums { throw CocoaError(.fileReadCorruptFile) }
        }
        var contents = archive.files
        // Never automatically run a queued write from a different machine.
        var queue = try JSONDecoder().decode(ExportQueueDocument.self, from: contents["export-queue.json"]!)
        for index in queue.jobs.indices where !queue.jobs[index].status.isFinished {
            queue.jobs[index].status = .cancelled
            queue.jobs[index].cancellationRequested = false
        }
        contents["export-queue.json"] = try JSONEncoder().encode(queue)
        for key in storage.archiveFiles.keys.sorted() where key != "library.json" && contents[key] != nil {
            guard allowed() else { throw CocoaError(.fileWriteNoPermission) }
            try manager.createDirectory(at: storage.archiveFiles[key]!.deletingLastPathComponent(), withIntermediateDirectories: true)
            try VerifiedStorage.write(contents[key]!, to: storage.archiveFiles[key]!, allowed: allowed)
            try afterPublication(key)
        }
        try VerifiedStorage.write(contents["library.json"]!, to: storage.library, allowed: allowed)
        guard allowed() else { throw CocoaError(.fileWriteNoPermission) }
        if manager.fileExists(atPath: journal.path) {
            guard try manager.attributesOfItem(atPath: journal.path)[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try manager.removeItem(at: journal)
        }
        try afterPublication("library.json")
        // The marker leaves the live path in a single rename.
        try discardPending(at: storage)
    }

    static func discardPending(at storage: LibraryStorageLocations) throws {
        let ready = storage.pendingArchive
        let archive = try Self(reading: ready)
        let discarded = ready.deletingLastPathComponent().appendingPathComponent(".jnl-\(UUID().uuidString).done", isDirectory: true)
        try VerifiedStorage.publish(ready, to: discarded, replace: false)
        for key in Array(archive.files.keys) + [markerName] { try? FileManager.default.removeItem(at: discarded.appendingPathComponent(key)) }
        if (try? FileManager.default.contentsOfDirectory(atPath: discarded.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: discarded)
        }
    }
}
