import Foundation

/// A picture that camera software left in a watched folder.
package struct WatchedFile: Equatable, Sendable {
    package let url: URL
    package let size: Int
    package let modified: Date

    package init(url: URL, size: Int, modified: Date) {
        self.url = url
        self.size = size
        self.modified = modified
    }

    var path: String { url.standardizedFileURL.path }
    /// Shared by the two files of a RAW + JPEG shot.
    var stem: String { url.standardizedFileURL.deletingPathExtension().path.lowercased() }
    /// The small picture cameras can write next to a RAW.
    var isCompanion: Bool { ["jpg", "jpeg", "heic", "heif"].contains(url.pathExtension.lowercased()) }
}

/// Decides which files of a folder are new and completely written. It is told
/// what the folder holds and what time it is, so it needs neither.
package struct FolderWatch: Sendable {
    private struct Candidate {
        var file: WatchedFile
        let seen: Date
        var refusals = 0
    }

    private var known: Set<String>
    private var candidates: [String: Candidate] = [:]
    /// Cameras that send the JPEG ahead of its RAW do so for every shot.
    private var sendsPairs = false

    /// `known` are the files that were there before.
    package init(known: [URL] = []) {
        self.known = Set(known.map(\.standardizedFileURL.path))
    }

    /// Files that are still being written, or wait for their RAW.
    package var pending: Int { candidates.count }

    /// The files to take now, in the order they were shot. Each has to be
    /// `finish`ed or `refuse`d.
    package mutating func ready(_ files: [WatchedFile], at now: Date) -> [URL] {
        let raws = Set(files.lazy.filter { StudioGeometry.isRAW($0.url) }.map(\.stem))
        let patience: TimeInterval = sendsPairs ? 15 : 2.5
        var next: [String: Candidate] = [:]
        var ready: [WatchedFile] = []
        for file in files where !known.contains(file.path) {
            if file.isCompanion, raws.contains(file.stem) {
                known.insert(file.path)
                sendsPairs = true
                continue
            }
            let previous = candidates[file.path]
            var candidate = previous ?? Candidate(file: file, seen: now)
            candidate.file = file
            next[file.path] = candidate
            guard file.size > 0, previous?.file == file else { continue }
            if !file.isCompanion || now.timeIntervalSince(candidate.seen) >= patience { ready.append(file) }
        }
        candidates = next
        return ready.sorted {
            $0.modified == $1.modified
                ? $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                : $0.modified < $1.modified
        }.map(\.url)
    }

    package mutating func finish(_ url: URL) {
        let path = url.standardizedFileURL.path
        known.insert(path)
        candidates[path] = nil
    }

    /// The file could not be opened, perhaps because it is still locked.
    /// Returns true after enough tries that it never will be.
    package mutating func refuse(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        candidates[path]?.refusals += 1
        guard (candidates[path]?.refusals ?? .max) >= 10 else { return false }
        finish(url)
        return true
    }

    /// The supported pictures in the folder and, because camera software sorts
    /// by day or session, two levels below it. nil while it is out of reach.
    package static func files(in folder: URL, leavingOut excluded: URL? = nil, skippingLinks: Bool = true) -> [WatchedFile]? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let excluded = excluded?.standardizedFileURL.path
        func list(_ folder: URL, levels: Int) -> [WatchedFile]? {
            guard folder.standardizedFileURL.path != excluded else { return [] }
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { return nil }
            var files: [WatchedFile] = []
            // Windows does not hide the "._DSC0001.NEF" a Mac leaves on a drive.
            for url in entries where !url.lastPathComponent.hasPrefix(".") {
                // A link below the watch root may lead straight into an export folder.
                guard let values = try? url.resourceValues(forKeys: keys), !skippingLinks || values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if levels > 0 { files += list(url, levels: levels - 1) ?? [] }
                } else if StudioGeometry.supportedExtensions.contains(url.pathExtension.lowercased()) {
                    files.append(WatchedFile(
                        url: url, size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast
                    ))
                }
            }
            return files
        }
        return list(folder, levels: 2)
    }
}
