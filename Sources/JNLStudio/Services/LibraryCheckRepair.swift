import Foundation

/// Capture the files on disk, including side catalogs that loading might
/// normalize. Never flush a pending save as a side effect of a check.
struct CheckCatalog: Sendable {
    struct Issue: Error {
        let kind: LibraryCheckKind
        let url: URL
    }

    let revisions: [URL: SourceFileRevision]
    let absent: [URL]
    let storage: LibraryStorageLocations

    init(_ storage: LibraryStorageLocations, rolls: [FilmRoll]) throws {
        self.storage = storage
        var revisions = [URL: SourceFileRevision](), absent = [URL]()
        let library = storage.library
        let journal = LibraryJournal.location(for: library)
        var files = try ArchiveSnapshot(rolls: []).files()
        for (name, url) in storage.archiveFiles {
            try Task.checkCancellation()
            if CheckPath.kind(url) == .missing {
                if url == library && !rolls.isEmpty { throw Issue(kind: .unreadable, url: url) }
                absent.append(url)
                continue
            }
            guard CheckPath.kind(url) == .file, let revision = SourceFileRevision(url),
                  let bytes = try? Data(contentsOf: url), SourceFileRevision(url) == revision,
                  (try? JSONSerialization.jsonObject(with: bytes)) != nil else {
                throw Issue(kind: .unreadable, url: url)
            }
            files[name] = bytes
            revisions[url] = revision
        }
        guard let bytes = files["library.json"], let stored = try? JSONDecoder().decode([FilmRoll].self, from: bytes)
        else { throw Issue(kind: .unreadable, url: library) }
        if CheckPath.kind(journal) != .missing {
            // A journal may still be folding. Don't overwrite a good prefix
            // with a partial tail, or let an old base reappear on undo.
            guard CheckPath.kind(journal) == .file, let data = try? Data(contentsOf: journal),
                  let replay = try? LibraryJournal.replay(stored, of: bytes, from: journal),
                  data.last == 10, replay.count == data.count(where: { $0 == 10 })
            else { throw Issue(kind: .unreadable, url: journal) }
            throw Issue(kind: .pending, url: journal)
        }
        absent.append(journal)
        for url in [storage.importRequest, storage.pendingArchive, library.appendingPathExtension("rename.json")] {
            guard CheckPath.kind(url) == .missing else { throw Issue(kind: .pending, url: url) }
            absent.append(url)
        }
        guard stored == rolls else { throw Issue(kind: .pending, url: library) }
        // Older libraries can omit optional fields. A newer, unknown field
        // that re-encoding would discard is a reason to decline the edit.
        guard let original = try JSONSerialization.jsonObject(with: bytes) as? NSArray,
              original.isEqual(try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)))
        else { throw Issue(kind: .unreadable, url: library) }
        try LibraryArchive(files: files, owner: UUID(), date: .now).validateContents()
        self.revisions = revisions
        self.absent = absent
    }

    func revalidate() throws {
        guard absent.allSatisfy({ CheckPath.kind($0) == .missing }),
              revisions.allSatisfy({ CheckPath.kind($0.key) == .file && SourceFileRevision($0.key) == $0.value })
        else { throw LibraryCheckPlan.Failure.stale }
        try ExportFile.checkReplaceable(storage.library)
    }

    /// A fresh, independently restorable archive. Give it an explicit
    /// destination: making a repair must never rotate other backups.
    func backUp(writer: LibraryWriter) throws -> (URL, LibraryArchive.Marker) {
        try revalidate()
        var files = try ArchiveSnapshot(rolls: []).files()
        for (key, url) in storage.archiveFiles where revisions[url] != nil {
            try Task.checkCancellation()
            files[key] = try Data(contentsOf: url)
        }
        try revalidate()
        let folder = HistoryBackup(library: storage.library).folder
        if CheckPath.kind(folder) == .missing {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard CheckPath.kind(folder) == .directory else { throw LibraryCheckPlan.Failure.backup }
        let archive = LibraryArchive(files: files, owner: UUID(), date: .now)
        let target = folder.appendingPathComponent("Before-check-\(archive.marker.id)", isDirectory: true)
        try archive.save(in: folder, as: target, allowed: { !Task.isCancelled && writer.ownsImports() })
        return (target, archive.marker)
    }
}

extension LibraryCheckPlan {
    struct Prepared: Sendable {
        let rolls: [FilmRoll]
        let catalog: CheckCatalog
        let backup: URL
        let stage: URL
        let files: [URL: SourceFileRevision]

        func discardStage() {
            guard CheckPath.kind(stage) == .file, SourceFileRevision(stage) == files[stage] else { return }
            try? VerifiedStorage.removeFile(stage)
        }

        func revalidate() throws {
            try catalog.revalidate()
            guard files.allSatisfy({ CheckPath.kind($0.key) == .file && SourceFileRevision($0.key) == $0.value })
            else { throw Failure.stale }
        }
    }

    func prepare(change: LibraryCheckChange, writer: LibraryWriter,
                 afterBackup: (@Sendable (URL) throws -> Void)?,
                 progress: @Sendable (Int, Int) -> Void) throws -> Prepared {
        guard let catalog, writer.ownsImports(), !report.blocked else { throw Failure.stale }
        try Task.checkCancellation()
        try catalog.revalidate()
        let total = actions.values.count(where: { $0 == change })
        guard total > 0 else { throw Failure.stale }
        let (backup, marker) = try catalog.backUp(writer: writer)
        try afterBackup?(backup)
        try Task.checkCancellation()
        var proposal = rolls, files = [URL: SourceFileRevision]()
        var count = 0, next = ContinuousClock.now
        for i in rolls.indices {
            for j in rolls[i].assets.indices {
                try Task.checkCancellation()
                let asset = rolls[i].assets[j]
                guard actions[asset.id] == change else { continue }
                let url = asset.url
                guard let sample = observations[url], let digest = sample.digest else { throw Failure.stale }
                if files[url] == nil {
                    guard let fresh = try? Observation(url, checksums: true), fresh == sample else { throw Failure.stale }
                    files[url] = sample.revision
                }
                switch change {
                case .filename: proposal[i].assets[j].filename = url.lastPathComponent
                case .baseline: proposal[i].assets[j].sourceSHA256 = digest
                case .refresh:
                    guard asset.sourceSHA256 == digest, let info = asset.originalFileInfo,
                          let date = sample.date else { throw Failure.stale }
                    proposal[i].assets[j].originalFileInfo = info.withVerifiedDate(date)
                }
                count += 1
                if ContinuousClock.now >= next {
                    progress(count, total)
                    next = ContinuousClock.now + .milliseconds(125)
                }
            }
        }
        guard count == total else { throw Failure.stale }
        let library = storage.library
        let stage = library.deletingLastPathComponent().appendingPathComponent(".jnl-\(UUID()).part")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(proposal)
        guard try JSONDecoder().decode([FilmRoll].self, from: bytes) == proposal else { throw Failure.stale }
        try Task.checkCancellation()
        // Re-open the published backup through the production restore path
        // and compare its contents with every live file before committing.
        for name in Array(marker.checksums.keys) + ["JNL-Backup.json"] {
            let url = backup.appendingPathComponent(name)
            guard CheckPath.kind(url) == .file, let stamp = SourceFileRevision(url) else { throw Failure.backup }
            files[url] = stamp
        }
        let saved = try LibraryArchive(reading: backup)
        guard saved.marker.id == marker.id, saved.marker.checksums == marker.checksums else { throw Failure.backup }
        try catalog.revalidate()
        for (key, url) in storage.archiveFiles where catalog.revisions[url] != nil {
            guard try saved.files[key] == Data(contentsOf: url) else { throw Failure.stale }
        }
        try catalog.revalidate()
        try VerifiedStorage.write(bytes, to: stage, replace: false, allowed: { writer.ownsImports() && !Task.isCancelled })
        guard let stamp = SourceFileRevision(stage) else { throw Failure.stale }
        files[stage] = stamp
        return Prepared(rolls: proposal, catalog: catalog, backup: backup, stage: stage, files: files)
    }
}
