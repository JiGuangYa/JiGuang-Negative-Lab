import Foundation
import JNLCore

/// How far the finished photos for the clipboard or for a drag have come.
package struct SharePreparation: Codable, Sendable, Equatable {
    package var completed = 0
    package let total: Int
    /// Shots that are being joined. The rest is then in hundredths.
    package var stitching: Int?
    /// Confirmed RGB triplets, also in hundredths.
    package var threeLight: Int?
    /// Confirmed two- or three-frame exposure brackets, also in hundredths.
    package var exposureBracket: Int?
}

/// A file made for another program. It is good as long as the photo would
/// come out the same.
struct SharedPhoto {
    let render: ComparisonRender
    let recipe: ExportRecipe
    let metadata: ExportMetadata?
    let url: URL
}

enum SharedPhotoFile {
    /// Only the picture and its colour profile stay in the JPEG: no camera,
    /// place, notes or names, whichever encoder wrote it.
    static func removeMetadata(at url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let bare = withoutMetadata(data) else { throw CocoaError(.fileReadCorruptFile) }
        if bare != data { try bare.write(to: url) }
    }

    static func withoutMetadata(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return nil }
        var result = Data([0xff, 0xd8]), position = 2
        while position + 3 < bytes.count, bytes[position] == 0xff {
            let marker = bytes[position + 1]
            if marker == 0xff { position += 1; continue }
            // The rest is the picture.
            if marker == 0xda { return result + bytes[position...] }
            let next = position + 2 + Int(bytes[position + 2]) << 8 + Int(bytes[position + 3])
            guard next > position + 3, next <= bytes.count else { return nil }
            // JFIF, the colour profile and Adobe's colour transform are needed.
            if !((0xe1...0xef).contains(marker) && marker != 0xe2 && marker != 0xee), marker != 0xfe {
                result += bytes[position..<next]
            }
            position = next
        }
        return nil
    }
}

package extension LibraryStore {
    static let shareLimit = 20
    static let shareEdge = 2048

    internal static let clipboardRecipe = ExportRecipe(jpegQuality: 0.9, filenameSuffix: "", maxLongEdge: shareEdge, embedsMetadata: false)

    /// What of these can leave JNL now, and what is said about the others.
    /// nil after telling why nothing can.
    internal func shareable(_ photos: [FilmAsset], limit: Int? = shareLimit) -> (photos: [FilmAsset], left: StudioMessage)? {
        if let limit, photos.count > limit {
            statusNotice = StudioMessage("studio.shareLimit", "一次最多 %@ 张，请少选几张", limit)
            return nil
        }
        func names(_ photos: [FilmAsset]) -> String {
            photos.prefix(3).map(\.filename).joined(separator: ", ") + (photos.count > 3 ? " …" : "")
        }
        let offline = photos.filter(isSourceMissing), rest = photos.filter { !isSourceMissing($0) }
        let undeveloped = rest.filter { !$0.isDeveloped }, ready = rest.filter(\.isDeveloped)
        guard !ready.isEmpty else {
            if !offline.isEmpty {
                statusNotice = StudioMessage("studio.shareOffline", "原片已离线：%@", names(offline))
            } else if !undeveloped.isEmpty {
                statusNotice = StudioMessage("studio.shareUndeveloped", "还没有显影：%@", names(undeveloped))
            }
            return nil
        }
        return (ready, (offline.isEmpty ? .empty : StudioMessage("studio.shareSkippedOffline", "，跳过离线的 %@", names(offline)))
            + (undeveloped.isEmpty ? .empty : StudioMessage("studio.shareSkippedUndeveloped", "，跳过未显影的 %@", names(undeveloped))))
    }

    /// What the files will be called, each name once.
    internal func sharedNames(_ photos: [FilmAsset], recipe: ExportRecipe, date: Date = .now) -> [String] {
        var taken = Set<String>()
        return photos.enumerated().map { index, asset in
            let base = exportBaseName(for: asset, sequence: index + 1, date: date, recipe: recipe) + recipe.filenameSuffix
            var name = base + "." + recipe.fileExtension, number = 2
            while !taken.insert(name.lowercased()).inserted {
                name = "\(base)-\(number).\(recipe.fileExtension)"
                number += 1
            }
            return name
        }
    }

    /// A file that shows the photo as it is now: made for sharing before, or
    /// written by the export queue with these very settings.
    internal func readyFile(for asset: FilmAsset, name: String, recipe: ExportRecipe, withMetadata: Bool, date: Date) -> URL? {
        guard let render = comparisonRender(nil, for: asset) else { return nil }
        let metadata = withMetadata ? signedMetadata(exportMetadata(for: asset), date: date) : nil
        if let known = sharedPhotos.first(where: {
            $0.render == render && $0.recipe == recipe && $0.metadata == metadata && $0.url.lastPathComponent == name
        }), FileManager.default.fileExists(atPath: known.url.path) { return known.url }
        guard withMetadata, let last = asset.lastExport, last.url.lastPathComponent == name, exportState(of: asset) == .current,
              exportJobs.contains(where: {
                  $0.asset.id == asset.id && $0.status == .completed && $0.skipped != true && $0.destinationURL == last.url
                      && $0.recipe.normalized == recipe && $0.metadata == metadata
              }), FileManager.default.fileExists(atPath: last.url.path) else { return nil }
        return last.url
    }

    /// The finished photos as files in JNL's temporary folder. What has been
    /// made before and is still right is used again.
    internal func sharedFiles(
        _ photos: [FilmAsset], recipe: ExportRecipe, withMetadata: Bool, progress: @MainActor (Int) -> Void
    ) async throws -> [URL] {
        let recipe = recipe.normalized, now = Date.now, names = sharedNames(photos, recipe: recipe, date: now)
        let folder = platform.sharedFilesFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var files: [URL] = []
        for (index, photo) in photos.enumerated() {
            try Task.checkCancellation()
            if withMetadata, let asset = asset(withID: photo.id),
               let file = readyFile(for: asset, name: names[index], recipe: recipe, withMetadata: true, date: now) {
                files.append(file)
                progress(index + 1)
                continue
            }
            await analyzeMissingRollDensity(forRollOf: photo.id)
            try Task.checkCancellation()
            guard let asset = asset(withID: photo.id), let render = comparisonRender(nil, for: asset) else { continue }
            let name = names[index], metadata = withMetadata ? signedMetadata(exportMetadata(for: asset), date: now) : nil
            if let file = readyFile(for: asset, name: name, recipe: recipe, withMetadata: withMetadata, date: now) {
                files.append(file)
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(name)
                // As in the queue, the encoders open a file that is there.
                try Data().write(to: file, options: .withoutOverwriting)
                do {
                    _ = try await withPagesPaused {
                        try await exportPipeline.mounting(filmEdge(around: asset)) {
                            try await exportPipeline.export(
                                asset: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                                rollDensityReference: exportRollDensityReference(for: asset, recipe: recipe),
                                to: file, recipe: recipe, metadata: metadata
                            )
                        }
                    }
                    if !withMetadata { try SharedPhotoFile.removeMetadata(at: file) }
                    try Task.checkCancellation()
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    throw error
                }
                sharedPhotos.append(SharedPhoto(render: render, recipe: recipe, metadata: metadata, url: file))
                if sharedPhotos.count > 100 { sharedPhotos.removeFirst() }
                files.append(file)
            }
            progress(index + 1)
        }
        return files
    }

    /// Prepares the photos and hands them over. A second request takes the
    /// place of the first.
    internal func prepareShare(_ photos: [FilmAsset], recipe: ExportRecipe, withMetadata: Bool, failed: @escaping @MainActor () -> Void = {},
                               done: @escaping @MainActor ([URL]) -> Void) {
        prepareFiles(photos.count, failed: failed, make: { store, progress in
            try await store.sharedFiles(photos, recipe: recipe, withMetadata: withMetadata, progress: progress)
        }, done: done)
    }

    /// Runs `make` with progress and a way to cancel.
    internal func prepareFiles(_ total: Int, stitching: Int? = nil, threeLight: Int? = nil, exposureBracket: Int? = nil, failed: @escaping @MainActor () -> Void = {},
                               make: @escaping @MainActor (LibraryStore, @escaping @MainActor (Int) -> Void) async throws -> [URL],
                               done: @escaping @MainActor ([URL]) -> Void) {
        shareTask?.cancel()
        shareNumber += 1
        let number = shareNumber
        shareCompleted = 0
        // Joining shots always takes a while.
        sharePreparation = (stitching ?? threeLight ?? exposureBracket).map { _ in SharePreparation(completed: 0, total: total, stitching: stitching, threeLight: threeLight, exposureBracket: exposureBracket) }
        statusNotice = exposureBracket.map { StudioMessage("bracket.progress", "正在合成 %@ 张包围曝光", $0) }
            ?? threeLight.map { StudioMessage("rgb.progress", "正在合成 %@ 组 RGB 底片", $0) }
            ?? stitching.map { StudioMessage("studio.stitching", "正在拼接 %@ 张…", $0) }
            ?? StudioMessage("studio.sharePreparing", "正在准备 %@ 张照片…", total)
        shareTask = Task { [weak self, sharePreparationDelay] in
            // A quick one is over before the panel could be read.
            let shows = Task { [weak self] in
                try await Task.sleep(for: sharePreparationDelay)
                if let self, shareNumber == number, !Task.isCancelled { sharePreparation = SharePreparation(completed: shareCompleted, total: total, stitching: stitching, threeLight: threeLight, exposureBracket: exposureBracket) }
            }
            var succeeded = false
            defer {
                shows.cancel()
                if !succeeded { failed() }
                if let self, shareNumber == number {
                    sharePreparation = nil
                    shareTask = nil
                }
            }
            do {
                guard let store = self else { return }
                let files = try await make(store) { [weak self] completed in
                    guard let self, shareNumber == number else { return }
                    shareCompleted = completed
                    sharePreparation?.completed = completed
                }
                try Task.checkCancellation()
                succeeded = true
                done(files)
            } catch {
                guard let self, shareNumber == number else { return }
                if threeLight != nil || exposureBracket != nil {
                    if Task.isCancelled || error is CancellationError {
                        statusNotice = exposureBracket != nil ? StudioMessage("bracket.cancelled", "已取消合成包围曝光底片") : StudioMessage("rgb.cancelled", "已取消合成 RGB 底片")
                    } else {
                        let message = (error as? StudioMessageError)?.notice ?? (exposureBracket != nil ? StudioMessage("bracket.failure", "无法合成包围曝光底片：%@", error.localizedDescription) : StudioMessage("rgb.failure", "无法合成 RGB 底片：%@", error.localizedDescription))
                        statusNotice = message
                        alert = message
                    }
                    return
                }
                if let stitching, !Task.isCancelled, !(error is CancellationError) {
                    statusNotice = StudioMessage("studio.stitchFailed", "%@ 张没有拼接", stitching)
                    alert = (error as? StudioMessageError)?.notice ?? StudioMessage("studio.stitchError", "没能拼接：%@", error.localizedDescription)
                    return
                }
                statusNotice = Task.isCancelled || error is CancellationError
                    ? stitching == nil ? StudioMessage("studio.shareCancelled", "已取消准备") : StudioMessage("studio.stitchCancelled", "已取消拼接")
                    : StudioMessage("studio.shareFailed", "没能准备好照片：%@", error.localizedDescription)
            }
        }
    }

    func cancelShare() { shareTask?.cancel() }

    /// The finished photos for other programs. Text and development settings
    /// have clipboard commands of their own.
    func copyPhotos() {
        guard let (photos, left) = shareable(selectedAssets) else { return }
        let revision = platform.clipboardRevision
        prepareShare(photos, recipe: Self.clipboardRecipe, withMetadata: false) { [weak self] files in
            guard let self else { return }
            guard platform.clipboardRevision == revision else {
                statusNotice = StudioMessage("studio.copyOvertaken", "剪贴板里已有新内容，照片没有拷贝")
                return
            }
            do {
                try platform.copyPhotos(files)
                statusNotice = StudioMessage("studio.copiedPhotos", "已拷贝 %@ 张 · %@ px", files.count, Self.shareEdge) + left
            } catch {
                statusNotice = StudioMessage("studio.copyFailed", "没能写入剪贴板：%@", error.localizedDescription)
            }
        }
    }

    /// Another program may still want a file from the last session, so only
    /// those older than a day go.
    @discardableResult
    internal func removeOldSharedFiles(now: Date = .now) -> Task<Void, Never> {
        let folder = platform.sharedFilesFolder
        return Task.detached(priority: .background) {
            let files = FileManager.default
            for item in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                guard UUID(uuidString: item.lastPathComponent) != nil,
                      let date = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(date) > 86_400 else { continue }
                try? files.removeItem(at: item)
            }
        }
    }
}
