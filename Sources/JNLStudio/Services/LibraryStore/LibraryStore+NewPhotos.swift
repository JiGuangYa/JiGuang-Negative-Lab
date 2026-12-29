import Foundation
import JNLCore

/// A picture in the folder of a roll that the library does not know.
package struct NewPhoto: Codable, Equatable, Identifiable, Sendable {
    /// The path of the file.
    package let id: String
    /// Below the folder of the roll: "Day 2/IMG_0012.NEF".
    package let name: String
    package let modified: Date
}

package struct NewPhotosDraft: Codable, Equatable, Sendable {
    package let rollID: UUID
    package let rollName: String
    package var isSearching: Bool
    package var files: [NewPhoto]
    /// Paths that are not to be added.
    package var leftOut: [String]

    package var chosen: [NewPhoto] {
        let skipped = Set(leftOut)
        return files.filter { !skipped.contains($0.id) }
    }
}

package extension LibraryStore {
    /// The folder a roll was imported from. Single files share one as well.
    func newPhotosFolder(of roll: FilmRoll) -> URL? {
        if let folder = roll.sourceFolder { return folder }
        let folders = Set(roll.assets.map { $0.url.deletingLastPathComponent().standardizedFileURL })
        return folders.count == 1 ? folders.first : nil
    }

    /// Looks for files that joined the folder of the roll since its import.
    /// Only the owner adds them.
    @discardableResult
    func findNewPhotos(ofRoll id: UUID) -> Task<Void, Never>? {
        guard !refuseDuringBatch("查找新照片"), let roll = activeRoll(id),
              let folder = newPhotosFolder(of: roll) else { return nil }
        newPhotosTask?.cancel()
        let known = Set(allAssets.map(\.url.standardizedFileURL.path) + exportJobs.map(\.destinationURL.standardizedFileURL.path))
        // An export folder that is the roll's own cannot be left out as a whole.
        let exports = exportDestinationFolder.flatMap {
            $0.standardizedFileURL.path == folder.standardizedFileURL.path ? nil : $0
        }
        let suffix = exportRecipe.filenameSuffix
        let exportedStems = suffix.isEmpty ? [] : Set(allAssets.map { $0.url.deletingPathExtension().lastPathComponent + suffix })
        let flatField = roll.flatFieldProfile?.sourceFilename
        let name = roll.name
        let task = Task { [weak self] in
            // Most folders answer at once and need no panel for that.
            let waiting = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.newPhotosDraft = .init(rollID: id, rollName: name, isSearching: true, files: [], leftOut: [])
            }
            let search = Task.detached(priority: .userInitiated) {
                Self.newPhotos(in: folder, known: known, exports: exports) { url in
                    url.lastPathComponent == flatField || exportedStems.contains(url.deletingPathExtension().lastPathComponent)
                }
            }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            waiting.cancel()
            guard let self, !Task.isCancelled else { return }
            newPhotosTask = nil
            newPhotosDraft = nil
            guard activeRoll(id) != nil else { return }
            guard let found else {
                alert = StudioMessage("studio.newPhotosOffline", "找不到“%@”的文件夹。它可能在未连接的磁盘上，或已被移动。连接磁盘或重新定位后再试。", name)
                return
            }
            if found.isEmpty {
                statusNotice = StudioMessage("studio.noNewPhotos", "“%@”的文件夹里没有新照片", name)
            } else {
                newPhotosDraft = .init(rollID: id, rollName: name, isSearching: false, files: found, leftOut: [])
            }
        }
        newPhotosTask = task
        return task
    }

    func toggleNewPhoto(_ id: String) {
        guard var draft = newPhotosDraft, draft.files.contains(where: { $0.id == id }) else { return }
        if draft.leftOut.contains(id) { draft.leftOut.removeAll { $0 == id } } else { draft.leftOut.append(id) }
        newPhotosDraft = draft
    }

    /// Closing the panel also gives up a search.
    func closeNewPhotos() {
        newPhotosTask?.cancel()
        newPhotosTask = nil
        newPhotosDraft = nil
    }

    func addNewPhotos() async {
        guard let draft = newPhotosDraft, !draft.isSearching, !draft.chosen.isEmpty else { return }
        newPhotosDraft = nil
        await importURLs(draft.chosen.map { URL(fileURLWithPath: $0.id) }, into: draft.rollID)
    }

    /// nil while the folder is out of reach.
    private nonisolated static func newPhotos(
        in folder: URL, known: Set<String>, exports: URL?, isOwn: (URL) -> Bool
    ) -> [NewPhoto]? {
        guard let files = FolderWatch.files(in: folder, leavingOut: exports, skippingLinks: false) else { return nil }
        let raws = Set(files.lazy.filter { StudioGeometry.isRAW($0.url) }.map(\.stem))
        let root = folder.standardizedFileURL.path
        var found = [NewPhoto]()
        for file in files {
            if Task.isCancelled { return [] }
            guard file.size > 0, !known.contains(file.path), !isOwn(file.url),
                  !(file.isCompanion && raws.contains(file.stem)), !wasExported(file) else { continue }
            let name = file.path.hasPrefix(root + "/") ? String(file.path.dropFirst(root.count + 1)) : file.url.lastPathComponent
            found.append(.init(id: file.path, name: name, modified: file.modified))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Pictures JNL wrote with their notes name it, wherever they lie now.
    private nonisolated static func wasExported(_ file: WatchedFile) -> Bool {
        let dng = file.url.pathExtension.lowercased() == "dng"
        guard dng || !StudioGeometry.isRAW(file.url), let handle = try? FileHandle(forReadingFrom: file.url) else { return false }
        defer { try? handle.close() }
        // Our raw IFD always carries the model, including with catalogue XMP off.
        let mark = dng ? Data((LinearDNG.model + "\0").utf8) : Data("xmp:CreatorTool=\"\(ExportMetadata.creator)".utf8)
        let window = 131_072
        if (try? handle.read(upToCount: window))?.range(of: mark) != nil { return true }
        // TIFF files keep their notes behind the picture.
        guard file.size > window, (try? handle.seek(toOffset: UInt64(max(window, file.size - window)))) != nil else { return false }
        return (try? handle.read(upToCount: window))?.range(of: mark) != nil
    }
}
