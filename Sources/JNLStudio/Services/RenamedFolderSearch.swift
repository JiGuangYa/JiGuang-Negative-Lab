import Foundation
import JNLCore

/// A bounded, read-only hint shown when an offline roll looks like its folder
/// was renamed.  Paths are strings at the bridge boundary so a host never has
/// to make assumptions about URL encoding or path separators.
package struct RenamedFolderCandidate: Codable, Equatable, Sendable {
    package let folder: String
    package let rollIDs: [UUID]
    package let matched: Int
    package let total: Int

    package var isFull: Bool { matched == total && total > 0 }
}

package struct RenamedFolderOffer: Codable, Equatable, Sendable {
    package let candidates: [RenamedFolderCandidate]
    package let partial: Bool
    package let offlineVolume: Bool

    package init(candidates: [RenamedFolderCandidate], partial: Bool, offlineVolume: Bool = false) {
        self.candidates = candidates
        self.partial = partial
        self.offlineVolume = offlineVolume
    }
}

private struct SearchFolder: Sendable {
    let url: URL
    let files: [URL]
}

package extension StudioSourceReader {
    /// Search only the nearest reachable parent and its direct children. Each
    /// child may contain two levels of ordinary subfolders. Enumeration is
    /// capped by both count and wall time and always checks cancellation.
    func renamedFolderOffer(for rolls: [FilmRoll]) async -> RenamedFolderOffer? {
        let snapshot = rolls.compactMap { roll -> (FilmRoll, [FilmAsset])? in
            let missing = roll.assets.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
            return missing.isEmpty ? nil : (roll, missing)
        }
        guard !snapshot.isEmpty else { return nil }

        var roots: [URL] = []
        var sawOfflineVolume = false
        for (_, assets) in snapshot {
            for asset in assets {
                let (root, offline) = Self.nearbySearchRoot(for: asset.url.deletingLastPathComponent())
                sawOfflineVolume = sawOfflineVolume || offline
                if let root { roots.append(root) }
            }
        }
        roots = Self.unique(roots)
        guard !roots.isEmpty else {
            return sawOfflineVolume ? RenamedFolderOffer(candidates: [], partial: false, offlineVolume: true) : nil
        }

        let folders = await Self.nearbyFolders(in: roots)
        guard !folders.isEmpty else { return nil }
        var candidates: [String: RenamedFolderCandidate] = [:]
        var sawPartial = false

        for (roll, assets) in snapshot {
            if Task.isCancelled { return nil }
            let expected = Dictionary(grouping: assets, by: { $0.url.lastPathComponent.lowercased() })
            let knownSizes = Dictionary(grouping: assets.compactMap { asset -> (String, Int)? in
                guard let size = asset.originalFileInfo?.byteCount else { return nil }
                return (asset.url.lastPathComponent.lowercased(), size)
            }, by: { $0.0 }).mapValues { Set($0.map { $0.1 }) }
            for folder in folders {
                if Task.isCancelled { return nil }
                let files = folder.files.filter { file in
                    let name = file.lastPathComponent.lowercased()
                    guard expected[name] != nil else { return false }
                    // A stored length is a hard identity check. If an older
                    // import has no length, metadata checks below still apply.
                    guard let sizes = knownSizes[name], !sizes.isEmpty else { return true }
                    return (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(sizes.contains) == true
                }
                guard !files.isEmpty else { continue }
                let ranked = await relinkedSources(for: assets, among: files)
                let matched = ranked.matches.count
                guard matched > 0 else { continue }
                let key = Self.pathKey(folder.url)
                let previous = candidates[key]
                let ids = Set((previous?.rollIDs ?? []) + [roll.id]).sorted { $0.uuidString < $1.uuidString }
                candidates[key] = .init(folder: folder.url.path, rollIDs: ids,
                                        matched: (previous?.matched ?? 0) + matched,
                                        total: (previous?.total ?? 0) + assets.count)
                if matched < assets.count { sawPartial = true }
            }
        }

        let values = candidates.values.sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
        guard !values.isEmpty else {
            return sawOfflineVolume ? RenamedFolderOffer(candidates: [], partial: false, offlineVolume: true) : nil
        }
        let hasFull = values.contains(where: \.isFull)
        return RenamedFolderOffer(candidates: Array(values.prefix(8)), partial: !hasFull && sawPartial)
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
            if manager.fileExists(atPath: current.path) { return (current, false) }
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
        if let first = components.first, first.count >= 2, first[first.index(first.startIndex, offsetBy: 1)] == ":" {
            return !FileManager.default.fileExists(atPath: first)
        }
        #endif
        return false
    }

    private static func nearbyFolders(in roots: [URL]) async -> [SearchFolder] {
        await Task.detached(priority: .utility) {
            let manager = FileManager.default
            let deadline = Date().addingTimeInterval(1.0)
            var result: [SearchFolder] = []
            var seen = Set<String>()
            var count = 0
            for root in roots where Date() < deadline && !Task.isCancelled {
                guard let children = try? manager.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                for child in children where Date() < deadline && !Task.isCancelled && count < 128 {
                    guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let key = pathKey(child)
                    guard seen.insert(key).inserted else { continue }
                    count += 1
                    result.append(SearchFolder(url: child, files: files(in: child, deadline: deadline)))
                }
            }
            return result
        }.value
    }

    private static func files(in folder: URL, deadline: Date) -> [URL] {
        let manager = FileManager.default
        var result: [URL] = [], queue: [(URL, Int)] = [(folder, 0)]
        while let (current, depth) = queue.first, result.count < 2_048,
              Date() < deadline, !Task.isCancelled {
            queue.removeFirst()
            guard let children = try? manager.contentsOfDirectory(at: current,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for child in children where result.count < 2_048 && Date() < deadline && !Task.isCancelled {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isRegularFile == true && StudioGeometry.supportedExtensions.contains(child.pathExtension.lowercased()) {
                    result.append(child)
                } else if values?.isDirectory == true && depth < 2 {
                    queue.append((child, depth + 1))
                }
            }
        }
        return result
    }
}
