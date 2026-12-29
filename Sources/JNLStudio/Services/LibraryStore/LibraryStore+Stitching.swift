import Foundation
import JNLCore

// MARK: - One picture from several shots

/// What to do about shots that cannot be joined, with their names.
struct StitchRefusal: StudioMessageError {
    let notice: StudioMessage
    var errorDescription: String? { notice.text }

    init(_ problem: StitchProblem, names: [String]) {
        func list(_ shots: [Int]) -> String { shots.filter(names.indices.contains).map { names[$0] }.joined(separator: ", ") }
        notice = switch problem {
        case .wrongCount: LibraryStore.stitchCount
        case .differentSize(let shots):
            StudioMessage("studio.stitchSize", "%@ 的尺寸与第一张不同。请用同一台相机、同样的设置翻拍。", list(shots))
        case .noOverlap(let shots):
            StudioMessage("studio.stitchOverlap", "%@ 与其他翻拍找不到足够的重叠。请让相邻两张至少重叠四分之一，重拍后再试。", list(shots))
        case .moved: StudioMessage("studio.stitchMoved", "这几张对不齐，胶片在翻拍之间可能移动或翘起了。请压平胶片、固定相机后重拍。")
        case .samePart: StudioMessage("studio.stitchSame", "这几张拍的是胶片的同一部分，不需要拼接。")
        case .gaps: StudioMessage("studio.stitchGaps", "这几张拼起来缺了一角。请补拍缺少的部分，再一起拼接。")
        case .tooLarge: StudioMessage("studio.stitchLarge", "拼接后的照片太大，这台电脑打不开。请减少张数。")
        case .unreadable: StudioMessage("studio.stitchUnreadable", "没能完整读取这几张原片，请检查后再试。")
        }
    }
}

package extension LibraryStore {
    internal nonisolated static var stitchCount: StudioMessage {
        StudioMessage("studio.stitchCount", "选择 2 到 9 张有重叠的翻拍，再把它们拼成一张")
    }

    /// Whether the photo went into another original that is still in the library.
    func isStitchPart(_ photo: FilmAsset) -> Bool {
        photo.stitchedInto.flatMap { asset(withID: $0) }.map { $0.trashedAt == nil } == true
    }

    var stitchRefusal: StudioMessage? {
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        guard canEditRecords else { return StudioMessage("studio.locked", "图库只读") }
        if isBatchRunning { return StudioMessage("studio.waitForBatch", "批量去色罩完成后再试") }
        let shots = selectedAssets
        guard Stitcher.counts.contains(shots.count) else { return Self.stitchCount }
        if shots.contains(where: { $0.sourceCrop != nil || $0.isRetouched }) || Set(shots.map(\.familyID)).count < shots.count {
            return StudioMessage("studio.stitchWhole", "分割出的画幅、虚拟副本和修图文件不能拼接，请选择整张翻拍")
        }
        return shots.contains(where: isSourceMissing) ? StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") : nil
    }

    /// Joins the selected shots into a new original beside them.
    func stitchSelection() {
        guard stitchRefusal == nil else { return }
        let ids = selectedAssets.map(\.id)
        prepareFiles(100, stitching: ids.count, make: { store, progress in
            try await store.stitch(ids, progress: progress)
        }, done: { _ in })
    }

    private func stitch(_ ids: [UUID], progress: @escaping @MainActor (Int) -> Void) async throws -> [URL] {
        let photos = ids.compactMap(asset(withID:)), names = photos.map(\.filename)
        guard photos.count == ids.count else { throw CancellationError() }
        let disk = FileManager.default, id = UUID().uuidString
        let work = platform.sharedFilesFolder.appendingPathComponent(id, isDirectory: true)
        // Beside the shots, but out of sight until it is whole.
        let folder = photos[0].url.deletingLastPathComponent()
        let hidden = folder.appendingPathComponent(".jnl-" + id, isDirectory: true)
        defer {
            try? disk.removeItem(at: work)
            try? disk.removeItem(at: hidden)
        }
        try disk.createDirectory(at: work, withIntermediateDirectories: true)
        do { try disk.createDirectory(at: hidden, withIntermediateDirectories: false) } catch {
            throw StitchFolderError(folder: folder.lastPathComponent, reason: error.localizedDescription)
        }
        let file = hidden.appendingPathComponent("stitch.tif")
        let result: StitchResult
        do {
            result = try await joined(photos, in: work, to: file, progress: progress)
        } catch let problem as StitchProblem {
            throw StitchRefusal(problem, names: names)
        }
        let sources = await pipeline.importSources([file])
        try Task.checkCancellation()
        guard var picture = sources.first, picture.originalFileInfo != nil else { throw StitchRefusal(.unreadable, names: names) }

        // From here on nothing waits, so nobody sees half of it.
        let now = ids.compactMap(asset(withID:))
        guard now.count == ids.count, now.allSatisfy({ $0.trashedAt == nil }), canEditRecords, let place = location(of: ids[0]) else {
            throw CancellationError()
        }
        let first = rolls[place.roll].assets[place.asset]
        let stem = first.filenameStem + "-" + L10n.catalogueTitle("stitch.suffix", fallback: "拼接")
        var target = folder.appendingPathComponent(stem + ".tif"), number = 2
        while disk.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(stem)-\(number).tif")
            number += 1
        }
        try disk.moveItem(at: file, to: target)
        guard registerUndo(.init("command.stitch", fallback: "拼接翻拍")) else {
            try? disk.removeItem(at: target)
            throw CancellationError()
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        picture.becomeStitched(from: first, parts: ids, at: target)
        let family = Set(copyFamily(of: first).map(\.id))
        let position = rolls[place.roll].assets.lastIndex { family.contains($0.id) } ?? place.asset
        rolls[place.roll].assets.insert(picture, at: position + 1)
        for id in ids {
            guard let part = location(of: id) else { continue }
            rolls[part.roll].assets[part.asset].stitchedInto = picture.id
        }
        joinOpenAlbum([(first.id, picture.id)])
        // Somebody who has gone on to other photos stays with them.
        let follows = selectedAssetIDs == Set(ids)
        var notice = StudioMessage.empty
        if follows {
            notice = revealCreated([picture])
            selectedAssetID = picture.id
            selectedAssetIDs = [picture.id]
            selectionAnchorID = picture.id
            filmAnalysis = nil
            syncActiveDevelopmentPreset()
        }
        saveLibrary()
        let answer = notice + StudioMessage("studio.stitched", "已把 %@ 张拼成“%@”，%@ × %@ 像素", ids.count, picture.filename, result.width, result.height)
            + (result.scale < 1 ? StudioMessage("studio.stitchReduced", "，已缩小到这台电脑能打开的尺寸") : .empty)
        statusNotice = answer
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard follows, selectedAssetID == picture.id else { return }
            await renderSelectedPreview()
            if selectedAssetID == picture.id { repeatAnswer(answer) }
        }
        return [target]
    }

    /// Reads the shots one after the other, then joins them off the main actor.
    private func joined(_ photos: [FilmAsset], in work: URL, to file: URL, progress: @escaping @MainActor (Int) -> Void) async throws -> StitchResult {
        let reading = 35.0
        var shots: [StitchShot] = []
        for photo in photos {
            var plain = photo
            plain.isConverted = false
            plain.adjustments = .neutral
            let profile = flatFieldProfile(for: photo)
            let source = work.appendingPathComponent("\(shots.count).shot")
            shots.append(try await withPagesPaused {
                try await exportPipeline.stitchShot(for: plain, flatFieldProfile: profile, in: source)
            })
            try Task.checkCancellation()
            progress(Int(reading * Double(shots.count) / Double(photos.count)))
        }
        let tags = await exportPipeline.metadata(for: photos[0].url)
        let info = LinearTIFF.Info(
            model: tags.camera == ImageMetadata().camera ? nil : tags.camera, software: "JiGuang Negative Lab",
            description: "Stitched from: " + photos.map(\.sourceFilename).joined(separator: ", "),
            date: ExportMetadata.scanTime(photos[0].capturedAt)
        )
        let limit = exportPipeline.largestScan, all = shots
        shots = []
        let (steps, feed) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let joining = Task.detached(priority: .userInitiated) {
            defer { feed.finish() }
            return try Stitcher(all).write(to: file, limit: limit, info: info) { feed.yield($0) }
        }
        return try await withTaskCancellationHandler {
            for await step in steps { progress(Int(reading + (99 - reading) * step)) }
            return try await joining.value
        } onCancel: { joining.cancel() }
    }
}

private struct StitchFolderError: StudioMessageError {
    let folder: String, reason: String
    var notice: StudioMessage { StudioMessage("studio.stitchFolder", "没能在原片文件夹“%@”中存储拼接结果：%@", folder, reason) }
    var errorDescription: String? { notice.text }
}

package extension FilmAsset {
    /// An original JNL joined from several shots.
    var isStitched: Bool { stitchedFrom != nil }

    /// The flat field is in the file already.
    var isEvenAlready: Bool { isRetouched || isStitched || threeLightFrom != nil || exposureBracketFrom != nil }

    /// Film, frame and marks of the first shot. Its development is not taken
    /// over: the frame is another one now.
    internal mutating func becomeStitched(from first: FilmAsset, parts: [UUID], at target: URL) {
        inheritScanDetails(from: first, at: target)
        isSlide = first.isSlide
        isBlackAndWhite = first.isBlackAndWhite
        stitchedFrom = parts
    }

    internal mutating func inheritScanDetails(from first: FilmAsset, at target: URL) {
        url = target
        filename = target.lastPathComponent
        capturedAt = first.capturedAt
        importedAt = first.importedAt
        record = first.record
        rating = first.rating
        colorLabel = first.colorLabel
        isFavorite = first.isFavorite
        keywords = first.keywords
        title = first.title
        caption = first.caption
        adjustments.applyOrientation(FrameOrientation(first.adjustments))
    }
}
