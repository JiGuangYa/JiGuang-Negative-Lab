import Foundation
import JNLCore

/// A bounded, read-only hint shown when an offline roll looks like its folder
/// was renamed.  Paths are strings at the bridge boundary so a host never has
/// to make assumptions about URL encoding or path separators.
package struct RenamedFolderRollMatch: Codable, Equatable, Sendable {
    package let rollID: UUID
    package let matched: Int
    package let total: Int

    package var isFull: Bool { matched == total && total > 0 }
}

package struct RenamedFolderCandidate: Codable, Equatable, Sendable {
    package let folder: String
    package let matches: [RenamedFolderRollMatch]
    package let likelyRollIDs: [UUID]
}

package struct RenamedFolderRelinkTarget: Codable, Equatable, Sendable {
    package let rollID: UUID
    package let folder: String
}

package struct RenamedFolderOffer: Codable, Equatable, Sendable {
    package let candidates: [RenamedFolderCandidate]
    package let partial: Bool
    package let offlineVolume: Bool
    package let searchIncomplete: Bool
    /// Rolls for which exactly one complete candidate exists. The UI may ask
    /// the existing relink path to include them in one undoable operation.
    package let relinkAllRollIDs: [UUID]
    package let relinkAll: [RenamedFolderRelinkTarget]
    package let offlineRollIDs: [UUID]

    package init(candidates: [RenamedFolderCandidate], partial: Bool, offlineVolume: Bool = false,
                 searchIncomplete: Bool = false, relinkAllRollIDs: [UUID] = [], relinkAll: [RenamedFolderRelinkTarget] = [], offlineRollIDs: [UUID] = []) {
        self.candidates = candidates
        self.partial = partial
        self.offlineVolume = offlineVolume
        self.searchIncomplete = searchIncomplete
        self.relinkAllRollIDs = relinkAllRollIDs
        self.relinkAll = relinkAll
        self.offlineRollIDs = offlineRollIDs
    }
}

private struct SearchFolder: Sendable {
    let url: URL
    let files: [URL]
    let sizes: [URL: Int?]
}

private struct SearchFolders: Sendable {
    let folders: [SearchFolder]
    let incomplete: Bool
}

private struct SearchPreparation: Sendable {
    let snapshot: [(FilmRoll, [FilmAsset])]
    let search: SearchFolders
    let offlineRollIDs: [UUID]
    let sawOfflineVolume: Bool
}

package extension StudioSourceReader {
    private static func folderNameLikely(old: String, candidate: String) -> Bool {
        let old = old.lowercased(), candidate = candidate.lowercased()
        guard candidate.hasPrefix(old), candidate.count > old.count else { return candidate == old }
        let next = candidate.dropFirst(old.count).first!
        return !next.isLetter && !next.isNumber
    }
    /// Search only the nearest reachable parent and its direct children. Each
    /// child may contain two levels of ordinary subfolders. Enumeration is
    /// capped by both count and wall time and always checks cancellation.
    func renamedFolderOffer(for rolls: [FilmRoll], availability: [URL: Bool]) async -> RenamedFolderOffer? {
        let prepared = await Self.prepare(rolls: rolls, availability: availability)
        let snapshot = prepared.snapshot
        guard !snapshot.isEmpty else { return nil }
        let search = prepared.search
        let offlineRollIDs = prepared.offlineRollIDs
        // A folder owned by another roll is reserved only when every active
        // original in that roll is known to be online. Unknown probe answers
        // and partially online rolls still need to participate in the search,
        // because the folder may be the renamed home of an offline roll.
        let onlineFolders = Set(rolls.filter { roll in
            let assets = roll.assets.filter { $0.trashedAt == nil }
            return !assets.isEmpty && assets.allSatisfy { availability[$0.url] == true }
        }.compactMap(\.sourceFolder).map { Self.pathKey($0) })
        guard !search.folders.isEmpty else {
            if prepared.sawOfflineVolume { return RenamedFolderOffer(candidates: [], partial: false, offlineVolume: true, offlineRollIDs: offlineRollIDs) }
            return search.incomplete ? RenamedFolderOffer(candidates: [], partial: false, searchIncomplete: true) : nil
        }
        var candidates: [String: [UUID: RenamedFolderRollMatch]] = [:]
        var sawPartial = false

        for (roll, assets) in snapshot {
            if Task.isCancelled { return nil }
            let expected = Dictionary(grouping: assets, by: { $0.url.lastPathComponent.lowercased() })
            let knownSizes = Dictionary(grouping: assets.compactMap { asset -> (String, Int)? in
                guard let size = asset.originalFileInfo?.byteCount else { return nil }
                return (asset.url.lastPathComponent.lowercased(), size)
            }, by: { $0.0 }).mapValues { Set($0.map { $0.1 }) }
            for folder in search.folders where !onlineFolders.contains(Self.pathKey(folder.url)) {
                if Task.isCancelled { return nil }
                let files = folder.files.filter { file in
                    let name = file.lastPathComponent.lowercased()
                    guard expected[name] != nil else { return false }
                    // A stored length is a hard identity check. If an older
                    // import has no length, metadata checks below still apply.
                    guard let sizes = knownSizes[name], !sizes.isEmpty else { return true }
                    return folder.sizes[file].flatMap { $0 }.map(sizes.contains) == true
                }
                guard !files.isEmpty else { continue }
                let ranked = await relinkedSources(for: assets, among: files)
                let matched = ranked.matches.count
                guard matched > 0 else { continue }
                let key = Self.pathKey(folder.url)
                candidates[key, default: [:]][roll.id] = .init(rollID: roll.id, matched: matched, total: assets.count)
                if matched < assets.count { sawPartial = true }
            }
        }

        let values = candidates.map { key, matches -> RenamedFolderCandidate in
            let likely = snapshot.compactMap { roll, assets -> UUID? in
                let old = assets.first?.url.deletingLastPathComponent().lastPathComponent.lowercased() ?? ""
                return Self.folderNameLikely(old: old, candidate: URL(fileURLWithPath: key).lastPathComponent) ? roll.id : nil
            }
            return RenamedFolderCandidate(folder: key, matches: matches.values.sorted { $0.rollID.uuidString < $1.rollID.uuidString }, likelyRollIDs: likely)
        }.sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
        guard !values.isEmpty else {
            if prepared.sawOfflineVolume { return RenamedFolderOffer(candidates: [], partial: false, offlineVolume: true, offlineRollIDs: offlineRollIDs) }
            return search.incomplete ? RenamedFolderOffer(candidates: [], partial: false, searchIncomplete: true) : nil
        }
        var relinkAllIDs: [UUID] = []
        var relinkAllTargets: [RenamedFolderRelinkTarget] = []
        var proposed: [(UUID, RenamedFolderCandidate)] = []
        for (roll, assets) in snapshot {
            let allFull = values.filter { candidate in
                candidate.matches.first(where: { $0.rollID == roll.id })?.isFull == true
            }
            let likely = allFull.filter { $0.likelyRollIDs.contains(roll.id) }
            let full = likely.isEmpty ? allFull : likely
            if full.count == 1 { proposed.append((roll.id, full[0])) }
            _ = assets
        }
        for group in Dictionary(grouping: proposed, by: { $0.1.folder }).values {
            let likely = group.filter { $0.1.likelyRollIDs.contains($0.0) }
            let accepted = likely.count == 1 ? likely : group.count == 1 ? group : []
            for (id, candidate) in accepted {
                relinkAllIDs.append(id)
                relinkAllTargets.append(.init(rollID: id, folder: candidate.folder))
            }
        }
        return RenamedFolderOffer(candidates: values, partial: search.incomplete ? false : sawPartial,
                                  searchIncomplete: search.incomplete, relinkAllRollIDs: relinkAllIDs, relinkAll: relinkAllTargets, offlineRollIDs: offlineRollIDs)
    }

    private static func prepare(rolls: [FilmRoll], availability: [URL: Bool]) async -> SearchPreparation {
        await Task.detached(priority: .utility) {
            let snapshot = rolls.compactMap { roll -> (FilmRoll, [FilmAsset])? in
                let missing = roll.assets.filter { $0.trashedAt == nil && availability[$0.url] == false }
                return missing.isEmpty ? nil : (roll, missing)
            }
            var roots: [URL] = [], offlineRollIDs: [UUID] = [], sawOffline = false
            for (roll, assets) in snapshot {
                var rollOffline = false
                for asset in assets {
                    let (root, offline) = nearbySearchRoot(for: asset.url.deletingLastPathComponent())
                    rollOffline = rollOffline || offline
                    sawOffline = sawOffline || offline
                    if let root { roots.append(root) }
                }
                if rollOffline { offlineRollIDs.append(roll.id) }
            }
            // A missing root that is not an offline volume could not be read
            // at all. Preserve that distinction so the UI says the search is
            // incomplete instead of claiming that no candidate exists.
            let search = roots.isEmpty
                ? SearchFolders(folders: [], incomplete: !sawOffline && !snapshot.isEmpty)
                : await nearbyFolders(in: unique(roots))
            return SearchPreparation(snapshot: snapshot, search: search, offlineRollIDs: offlineRollIDs, sawOfflineVolume: sawOffline)
        }.value
    }

    private static func pathKey(_ url: URL) -> String {
        #if os(Windows)
        return url.standardizedFileURL.path.lowercased()
        #else
        return url.standardizedFileURL.path
        #endif
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert(pathKey($0)).inserted }
    }

    private static func nearbySearchRoot(for missingFolder: URL) -> (URL?, Bool) {
        let manager = FileManager.default
        if volumeIsOffline(for: missingFolder) { return (nil, true) }
        var current = missingFolder
        for _ in 0..<4 {
            let directory = try? current.resourceValues(forKeys: [.isDirectoryKey]).isDirectory
            if manager.fileExists(atPath: current.path) || directory == false {
                // A path can exist while still being unreadable as a folder
                // (for example, a file where the old parent used to be). Keep
                // that path so nearbyFolders can report an incomplete search
                // instead of silently treating the grandparent as empty.
                return (current, false)
            }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { break }
            current = parent
        }
        return (nil, false)
    }

    private static func volumeIsOffline(for url: URL) -> Bool {
        let components = url.pathComponents
        #if os(macOS)
        if components.count > 2, components[1] == "Volumes" {
            let volume = URL(fileURLWithPath: "/Volumes/" + components[2], isDirectory: true)
            return !FileManager.default.fileExists(atPath: volume.path)
        }
        #endif
        #if os(Windows)
        let raw = url.path.replacingOccurrences(of: "\\", with: "/")
        if raw.hasPrefix("//") {
            let parts = raw.split(separator: "/")
            if parts.count >= 2 {
                return !FileManager.default.fileExists(atPath: "//\(parts[0])/\(parts[1])")
            }
        }
        if let first = components.first, first.count >= 2, first[first.index(first.startIndex, offsetBy: 1)] == ":" {
            return !FileManager.default.fileExists(atPath: String(first.prefix(2)) + "/")
        }
        #endif
        return false
    }

    private static func nearbyFolders(in roots: [URL]) async -> SearchFolders {
        await Task.detached(priority: .utility) {
            let manager = FileManager.default
            // This is background work. Give a sleeping NAS time to answer,
            // while keeping the search bounded and cancellable.
            let deadline = Date().addingTimeInterval(10.0)
            var result: [SearchFolder] = []
            var seen = Set<String>()
            var count = 0
            var incomplete = false
            for root in roots where Date() < deadline && !Task.isCancelled {
                guard let children = try? manager.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                    incomplete = true
                    continue
                }
                for child in children where Date() < deadline && !Task.isCancelled && count < 512 {
                    guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let key = pathKey(child)
                    guard seen.insert(key).inserted else { continue }
                    count += 1
                    var filesIncomplete = false
                    let files = files(in: child, deadline: deadline, incomplete: &filesIncomplete)
                    let sizes = Dictionary(uniqueKeysWithValues: files.map { file in
                        (file, try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                    })
                    result.append(SearchFolder(url: child, files: files, sizes: sizes))
                    incomplete = incomplete || filesIncomplete
                }
            }
            if Date() >= deadline || count >= 512 { incomplete = true }
            return SearchFolders(folders: result, incomplete: incomplete || Task.isCancelled)
        }.value
    }

    private static func files(in folder: URL, deadline: Date, incomplete: inout Bool) -> [URL] {
        let manager = FileManager.default
        var result: [URL] = [], queue: [(URL, Int)] = [(folder, 0)]
        while let (current, depth) = queue.first, result.count < 16_384,
              Date() < deadline, !Task.isCancelled {
            queue.removeFirst()
            guard let children = try? manager.contentsOfDirectory(at: current,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else {
                incomplete = true
                continue
            }
            for child in children where result.count < 16_384 && Date() < deadline && !Task.isCancelled {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isRegularFile == true && StudioGeometry.supportedExtensions.contains(child.pathExtension.lowercased()) {
                    result.append(child)
                } else if values?.isDirectory == true && depth < 2 {
                    queue.append((child, depth + 1))
                }
            }
        }
        if result.count >= 16_384 || Date() >= deadline || Task.isCancelled { incomplete = true }
        return result
    }
}
