import Foundation
import JNLCore

package enum LibraryCheckPhase: String, Codable, Sendable {
    case checking, ready, saving, saved, cancelled, failed, stale
}

package enum LibraryCheckKind: String, Codable, Sendable {
    case missing, unavailable, metadata, unknown, verified, different, empty
    case candidate, folder, duplicate, broken, damaged, blank, unreadable, pending
}

package enum LibraryCheckChange: String, Codable, Sendable, CaseIterable {
    case filename, baseline, refresh
}

package struct LibraryCheckItem: Codable, Sendable {
    package let kind: LibraryCheckKind
    package let path: String
    package var roll: String?
    package var change: LibraryCheckChange?
    package var value: String?
}

package struct LibraryCheckReport: Codable, Sendable {
    package let id: UUID
    package var phase: LibraryCheckPhase
    package var completed = 0
    package var total = 0
    package var items: [LibraryCheckItem] = []
    package var blocked = false
    package var backup: String?
}

/// Only the host owns the proposed changes. Bridge requests name a report
/// and an action, never a file, digest, new name or set of asset IDs.
struct LibraryCheckPlan: Sendable {
    struct Observation: Equatable, Sendable {
        let revision: SourceFileRevision
        let date: Date?
        let digest: String?

        init(_ url: URL, checksums: Bool) throws {
            guard CheckPath.kind(url) == .file, let revision = SourceFileRevision(url) else { throw Failure.stale }
            self.revision = revision
            // A URL handed back by a directory listing can retain stale
            // resource values after an external editor rewrites the file.
            let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
            date = try? fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            digest = try CheckPath.read(url, full: checksums, size: revision.size)
            guard CheckPath.kind(url) == .file, SourceFileRevision(url) == revision else { throw Failure.stale }
        }

        func differs(_ info: OriginalFileInfo?) -> Bool {
            if let bytes = info?.byteCount, bytes != revision.size { return true }
            if let old = info?.modifiedAt, let date, old != date { return true }
            return false
        }
    }

    enum Failure: Error { case stale, backup }

    let rolls: [FilmRoll]
    let storage: LibraryStorageLocations
    let generation: UInt64
    let checksums: Bool
    let rollID: UUID?
    let exports: [URL]
    let exportFolder: URL?
    var report: LibraryCheckReport
    var observations: [URL: Observation] = [:]
    var actions: [UUID: LibraryCheckChange] = [:]
    var catalog: CheckCatalog?

    mutating func scan(progress: @Sendable (Int, Int) -> Void) throws {
        let assets = rolls.flatMap(\.assets)
        let known = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let paths = Set(assets.map(\.url))
        var seenRolls = Set<UUID>(), seenPhotos = Set<UUID>()
        var unavailable = Set<URL>(), missing = Set<URL>(), empty = Set<URL>()
        var changed = Set<URL>()
        let total = assets.count
        var completed = 0
        var next = ContinuousClock.now
        for roll in rolls {
            try Task.checkCancellation()
            if !seenRolls.insert(roll.id).inserted {
                unsafe(.duplicate, path: roll.id.uuidString, roll: roll.name)
            }
            for asset in roll.assets {
                try Task.checkCancellation()
                let url = asset.url, path = url.path
                if !seenPhotos.insert(asset.id).inserted {
                    unsafe(.duplicate, path: asset.id.uuidString, roll: roll.name)
                }
                if let broken = Self.brokenReference(asset, in: known) {
                    unsafe(.broken, path: path, roll: roll.name, value: broken.uuidString)
                }
                if !Self.valid(asset) { unsafe(.damaged, path: path, roll: roll.name, value: asset.id.uuidString) }
                // All records, including trash and removed rolls, reserve
                // their paths. Only active records are hashed or changed.
                completed += 1
                if ContinuousClock.now >= next {
                    progress(completed - 1, total)
                    next = ContinuousClock.now + .milliseconds(125)
                }
                guard asset.trashedAt == nil, roll.removedAt == nil else { continue }
                if observations[url] == nil, !missing.contains(url), !unavailable.contains(url), !empty.contains(url) {
                    switch CheckPath.kind(url) {
                    case .missing: missing.insert(url)
                    case .file:
                        if SourceFileRevision(url)?.size == 0 { empty.insert(url) }
                        else if let sample = try? Observation(url, checksums: checksums) { observations[url] = sample }
                        else { unavailable.insert(url) }
                    default: unavailable.insert(url)
                    }
                }
                var item = LibraryCheckItem(kind: .unknown, path: path, roll: roll.name)
                if let sample = observations[url] {
                    let differs = sample.differs(asset.originalFileInfo)
                    if differs {
                        var metadata = LibraryCheckItem(kind: .metadata, path: path, roll: roll.name)
                        if let digest = sample.digest, asset.sourceSHA256 == digest, asset.isLocked != true,
                           let info = asset.originalFileInfo, let old = info.modifiedAt, let date = sample.date,
                           info.byteCount.map(Int64.init) == sample.revision.size, old != date {
                            metadata.change = .refresh
                            metadata.value = old.ISO8601Format() + " → " + date.ISO8601Format()
                            actions[asset.id] = .refresh
                        }
                        report.items.append(metadata)
                    }
                    if let old = asset.sourceSHA256, let current = sample.digest {
                        let matches = current == old
                        if !matches { changed.insert(url) }
                        item = .init(kind: matches ? .verified : .different, path: path, roll: roll.name, value: current)
                    } else if !differs, let digest = sample.digest, asset.isLocked != true, !asset.filename.isEmpty {
                        item.change = .baseline
                        item.value = digest
                        actions[asset.id] = .baseline
                    }
                } else {
                    let kind: LibraryCheckKind = missing.contains(url) ? .missing : empty.contains(url) ? .empty : .unavailable
                    item = .init(kind: kind, path: path, roll: roll.name)
                }
                report.items.append(item)
                if asset.filename.isEmpty {
                    // A virtual frame or copy can have an independent name.
                    let canFill = !asset.isVirtualCopy && !asset.isVirtualFrame && asset.isLocked != true
                        && observations[url]?.digest != nil && observations[url]?.differs(asset.originalFileInfo) == false
                    if canFill { actions[asset.id] = .filename }
                    report.items.append(.init(kind: .blank, path: path, roll: roll.name,
                        change: canFill ? .filename : nil, value: canFill ? url.lastPathComponent : nil))
                }
            }
        }
        // Never write to an original masquerading as a catalog. Even a hard
        // link or an alternate spelling of the path reserves the file.
        if CheckPath.kind(storage.library) == .file, let revision = SourceFileRevision(storage.library),
           observations.values.contains(where: { FileID($0.revision) == FileID(revision) }) {
            unsafe(.damaged, path: storage.library.path)
        }
        // Never establish a new baseline over conflicting evidence held by
        // another record for the same original.
        if !changed.isEmpty { report.blocked = true }
        try Task.checkCancellation()
        if let rollID, let roll = rolls.first(where: { $0.id == rollID && $0.removedAt == nil }) {
            let parents = Set(roll.assets.map { $0.url.deletingLastPathComponent() })
            if let folder = roll.sourceFolder ?? (parents.count == 1 ? parents.first : nil) {
                try candidates(in: folder, name: roll.name, known: paths.union(exports))
            } else { report.items.append(.init(kind: .folder, path: roll.name)) }
        }
        do {
            catalog = try CheckCatalog(storage, rolls: rolls)
        } catch let issue as CheckCatalog.Issue {
            unsafe(issue.kind, path: issue.url.path)
        } catch {
            unsafe(.unreadable, path: storage.library.path)
        }
        try Task.checkCancellation()
        report.total = total
        report.completed = total
        report.phase = .ready
    }

    private mutating func unsafe(_ kind: LibraryCheckKind, path: String, roll: String? = nil, value: String? = nil) {
        report.blocked = true
        report.items.append(.init(kind: kind, path: path, roll: roll, value: value))
    }

    private static func valid(_ asset: FilmAsset) -> Bool {
        if let info = asset.originalFileInfo, info.width <= 0 || info.height <= 0 || (info.byteCount ?? 0) < 0 { return false }
        if let sha = asset.sourceSHA256, sha.utf8.count != 64 || !sha.utf8.allSatisfy("0123456789abcdef".utf8.contains) { return false }
        return asset.url.isFileURL && StudioGeometry.supportedExtensions.contains(asset.url.pathExtension.lowercased())
            && !asset.url.lastPathComponent.isEmpty && (0...5).contains(asset.rating)
            && (0...6).contains(asset.colorLabel) && (asset.sourceFrameIndex ?? 1) > 0
            && (asset.copyIndex ?? 1) > 0
            && ((asset.sourceAssetID == nil && asset.sourceFrameIndex == nil) || asset.isVirtualFrame)
    }

    private static func brokenReference(_ asset: FilmAsset, in known: [UUID: FilmAsset]) -> UUID? {
        if let id = asset.copyOf {
            guard let parent = known[id], parent.copyOf == nil, parent.url == asset.url,
                  parent.sourceAssetID == asset.sourceAssetID else { return id }
        }
        if let id = asset.sourceAssetID {
            guard let source = known[id], source.sourceAssetID == nil, source.copyOf == nil,
                  source.url == asset.url else { return id }
        }
        return nil
    }
}

extension LibraryCheckPlan {
    /// Walk directories ourselves so no enumerator can enter a link,
    /// junction, export or cache before we have inspected it.
    private mutating func candidates(in root: URL, name: String, known: Set<URL>) throws {
        let reserved = Set(known.map { $0.path.lowercased() })
        let flats = Set(rolls.compactMap { $0.flatFieldProfile?.sourceFilename.lowercased() })
        let excluded = Set(["cache", "caches", "previews", "thumbnails", "tmp", "temp", "exports", "backups",
                            "temporary items", "jnl cache", "jnl previews", "jnl thumbnails", "node_modules"])
        var identities = Set(observations.values.map { FileID($0.revision) })
        for url in known where observations[url] == nil {
            try Task.checkCancellation()
            if CheckPath.kind(url) == .file, let revision = SourceFileRevision(url) { identities.insert(FileID(revision)) }
        }
        var pending = [root], visited = Set<ExportDirectory>()
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            guard CheckPath.kind(folder) == .directory, let identity = try? ExportDirectory(folder),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                report.items.append(.init(kind: .folder, path: folder.path, roll: name))
                continue
            }
            guard visited.insert(identity).inserted else { continue }
            for leaf in names.sorted() {
                try Task.checkCancellation()
                let lower = leaf.lowercased()
                guard !lower.hasPrefix("."), !lower.hasPrefix("~"), !lower.hasPrefix("jnl-"),
                      !lower.contains(".part."), !lower.contains(".tmp."), !lower.contains(".partial."),
                      !excluded.contains(lower), !lower.hasSuffix(".app"), !lower.hasSuffix(".photoslibrary") else { continue }
                let url = folder.appendingPathComponent(leaf, isDirectory: false)
                guard url.path.lowercased() != exportFolder?.path.lowercased() else { continue }
                switch CheckPath.kind(url) {
                case .directory: pending.append(folder.appendingPathComponent(leaf, isDirectory: true))
                case .file:
                    guard StudioGeometry.supportedExtensions.contains(url.pathExtension.lowercased()),
                          !reserved.contains(url.path.lowercased()), !flats.contains(lower),
                          let revision = SourceFileRevision(url), revision.size > 0,
                          !identities.contains(FileID(revision)), !ExportFile.isExport(url) else { continue }
                    report.items.append(.init(kind: .candidate, path: url.path, roll: name))
                default: continue
                }
            }
        }
    }

    private struct FileID: Hashable {
        let device: UInt64
        let inode: UInt64
        init(_ file: SourceFileRevision) { device = file.device; inode = file.inode }
    }
}
