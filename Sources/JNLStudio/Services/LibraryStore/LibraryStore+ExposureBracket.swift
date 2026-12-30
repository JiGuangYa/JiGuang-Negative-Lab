import Foundation
import JNLCore

/// A frozen, explicit selection for exposure-bracket merging. The names stay
/// in the draft so a refusal can tell the photographer which file to replace.
package struct ExposureBracketDraft: Codable, Equatable, Sendable {
    package let id: UUID
    package let ids: [UUID]
    package let names: [String]
    package let minimumShots: Int
    package let maximumShots: Int

    package init(id: UUID = UUID(), ids: [UUID], names: [String]) {
        self.id = id
        self.ids = ids
        self.names = names
        self.minimumShots = ExposureBracketNegative.counts.lowerBound
        self.maximumShots = ExposureBracketNegative.counts.upperBound
    }
}

struct ExposureBracketReview: Sendable {
    let draft: ExposureBracketDraft
    let rollID: UUID
    let originals: [FilmAsset]
    let sources: [PreviewSourceIdentity]
    let profile: FlatFieldProfile?
    let parent: URL
    let directory: ExportDirectory

    static func plain(_ asset: FilmAsset) -> FilmAsset {
        var photo = asset
        photo.filmAnalysis = nil
        photo.isConverted = false
        photo.adjustments = .neutral
        return photo
    }

    func checkFiles() throws {
        try directory.check(parent)
        guard originals.compactMap({ PreviewSourceIdentity(Self.plain($0)) }) == sources else {
            throw ExposureBracketFailure.changed
        }
    }

    @concurrent func preflight(work: URL, free: @Sendable (URL) -> Int?, reader: any StudioImageEngine) async throws -> [FilmAsset] {
        try checkFiles()
        var verified = originals
        var total = 0, largest = 0
        for (i, source) in sources.enumerated() {
            try Task.checkCancellation()
            if verified[i].originalFileInfo == nil {
                let tags = await reader.metadata(for: source.url)
                verified[i].originalFileInfo = OriginalFileInfo(url: source.url, metadata: tags)
            }
            guard let info = verified[i].originalFileInfo else { throw ExposureBracketProblem.partial }
            guard info.width >= 128, info.height >= 128,
                  info.width <= 100_000, info.height <= 100_000,
                  info.width * info.height <= min(reader.largestScan ?? .max, 100_000_000) else {
                throw ExposureBracketProblem.size
            }
            guard source.size > 0, !info.dated(as: source.url).differs(from: info) else {
                throw ExposureBracketFailure.changed
            }
            largest = max(largest, info.width * info.height)
            total += info.width * info.height
            for other in sources.prefix(i) where source.size == other.size {
                if try Self.identical(source.url, other.url) { throw ExposureBracketProblem.sameExposure }
            }
        }
        guard verified.dropFirst().allSatisfy({ $0.originalFileInfo?.width == verified[0].originalFileInfo?.width && $0.originalFileInfo?.height == verified[0].originalFileInfo?.height }) else {
            throw ExposureBracketProblem.size
        }
        let scratch = largest * 16, output = total * 2 + 16 * 1024 * 1024
        let local = try VerifiedStorage.volume(work) == VerifiedStorage.volume(parent)
        if let space = free(parent), space < output + (local ? scratch : 0) { throw ExposureBracketFailure.space }
        if !local, let space = free(work), space < scratch { throw ExposureBracketFailure.space }
        return verified
    }

    private static func identical(_ a: URL, _ b: URL) throws -> Bool {
        let first = try FileHandle(forReadingFrom: a)
        defer { try? first.close() }
        let second = try FileHandle(forReadingFrom: b)
        defer { try? second.close() }
        while true {
            try Task.checkCancellation()
            let x = try first.read(upToCount: 256 * 1024)
            guard x == (try second.read(upToCount: 256 * 1024)) else { return false }
            if x?.isEmpty != false { return true }
        }
    }
}

private struct ExposureBracketFailure: StudioMessageError {
    let notice: StudioMessage
    var errorDescription: String? { notice.text }

    static var changed: Self { .init(notice: .init("bracket.changed", "原片或胶卷已更改。请检查文件并重新选择。")) }
    static var space: Self { .init(notice: .init("bracket.space", "磁盘空间不足。请在原片盘和临时文件盘上腾出空间。")) }

    static func explain(_ problem: ExposureBracketProblem, names: [String] = []) -> Self {
        let list = names.isEmpty ? "" : "（" + names.joined(separator: "、") + "）"
        let notice: StudioMessage = switch problem {
        case .count: .init("bracket.count", "请选择两张或三张同一底片的整张翻拍。")
        case .size: .init("bracket.size", "包围曝光必须使用同尺寸的整张原片。")
        case .signal, .dim: .init("bracket.dim", "%@缺少可靠的线性细节，请检查曝光和灯光。", list)
        case .clipped: .init("bracket.clipped", "%@ 的高光几乎全部溢出，请保留一张较暗翻拍。", list)
        case .flat: .init("bracket.flat", "%@ 过于平坦，无法测量曝光比例。", list)
        case .unrelated: .init("bracket.unrelated", "选中的翻拍不是同一底片。")
        case .sameExposure: .init("bracket.sameExposure", "选中的翻拍没有足够的曝光差异。")
        case .incompatible: .init("bracket.incompatible", "不同翻拍的颜色或曝光比例不一致。")
        case .moved: .init("bracket.moved", "底片在翻拍之间发生了移动或局部变化。")
        case .invalid, .partial: .init("bracket.partial", "无法完整读取包围曝光原片，请重试。")
        case .tooLarge: .init("bracket.large", "合成结果太大，无法写入。")
        }
        return .init(notice: notice)
    }
}

package extension LibraryStore {
    var exposureBracketDraft: ExposureBracketDraft? { exposureBracketReview?.draft }

    var exposureBracketRefusal: StudioMessage? {
        if selectedSection == .trash { return .init("studio.restoreFirst", "先把这张照片恢复到图库") }
        if isLibraryWriteProtected { return .init("studio.locked", "图库只读") }
        if isBatchRunning { return .init("studio.waitForBatch", "批量去色罩完成后再试") }
        if sharePreparation != nil || threeLightReview != nil || exposureBracketReview != nil {
            return .init("bracket.busy", "请先完成或取消当前操作。")
        }
        let photos = selectedAssets
        guard ExposureBracketNegative.counts.contains(photos.count) else {
            return .init("bracket.count", "请选择两张或三张同一底片的整张翻拍。")
        }
        guard Set(photos.compactMap { location(of: $0.id)?.roll }).count == 1,
              Set(photos.map { $0.url.deletingLastPathComponent().standardizedFileURL }).count == 1,
              Set(photos.map(\.url.standardizedFileURL)).count == photos.count,
              photos.allSatisfy({ !$0.isEvenAlready && !$0.isVirtualCopy && $0.sourceCrop == nil && $0.trashedAt == nil }) else {
            return .init("bracket.whole", "请选择同一胶卷文件夹中的整张原片，不要选择副本或已合成底片。")
        }
        return photos.contains(where: isSourceMissing) ? .init("studio.relinkFirst", "原片已离线，先重新定位原片") : nil
    }

    internal func reviewExposureBracket() {
        guard exposureBracketRefusal == nil else { return }
        let photos = selectedAssets
        let files = photos.compactMap { PreviewSourceIdentity(ExposureBracketReview.plain($0)) }
        let folder = photos[0].url.deletingLastPathComponent()
        guard let index = location(of: photos[0].id)?.roll, files.count == photos.count,
              let directory = try? ExportDirectory(folder) else {
            alert = ExposureBracketFailure.changed.notice
            return
        }
        let draft = ExposureBracketDraft(ids: photos.map(\.id), names: photos.map(\.sourceFilename))
        exposureBracketReview = ExposureBracketReview(draft: draft, rollID: rolls[index].id, originals: photos,
                                                      sources: files, profile: rolls[index].flatFieldProfile,
                                                      parent: folder, directory: directory)
    }

    func closeExposureBracket() { exposureBracketReview = nil }

    @discardableResult
    func combineExposureBracket(_ id: UUID) -> Bool {
        guard let review = exposureBracketReview, review.draft.id == id else { return false }
        closeExposureBracket()
        guard shareTask == nil, validExposureBracket(review) else {
            alert = ExposureBracketFailure.changed.notice
            return false
        }
        prepareFiles(100, exposureBracket: review.originals.count, make: { store, progress in
            do {
                return try await store.withPagesPaused {
                    try await store.makeExposureBracket(review, progress: progress)
                }
            } catch let problem as ExposureBracketProblem {
                throw ExposureBracketFailure.explain(problem, names: review.draft.names)
            }
        }, done: { _ in })
        return true
    }

    private func validExposureBracket(_ review: ExposureBracketReview) -> Bool {
        guard canEditRecords, libraryWriter.canWrite(), let roll = activeRoll(review.rollID),
              roll.flatFieldProfile == review.profile, (try? review.checkFiles()) != nil else { return false }
        return review.originals.allSatisfy { old in
            guard let place = location(of: old.id), rolls[place.roll].id == review.rollID else { return false }
            let now = rolls[place.roll].assets[place.asset]
            return now.trashedAt == nil && now.url == old.url && now.originalFileInfo == old.originalFileInfo
                && now.sourceCrop == nil && now.rawSourceOrientation == old.rawSourceOrientation
                && now.rawEXIFOrientation == old.rawEXIFOrientation && !now.isEvenAlready
        }
    }

    private func makeExposureBracket(_ review: ExposureBracketReview,
                                     progress: @escaping @MainActor (Int) -> Void) async throws -> [URL] {
        try Task.checkCancellation()
        let files = FileManager.default, token = UUID().uuidString
        let work = platform.sharedFilesFolder.appendingPathComponent(token, isDirectory: true)
        let hidden = review.parent.appendingPathComponent(".jnl-bracket-" + token + ".tif")
        defer {
            try? files.removeItem(at: hidden)
            try? files.removeItem(at: work)
        }
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        let scratch = try ExportDirectory(work)
        let available = exportFreeSpace, reader = exportPipeline
        let verified = try await withTaskCancellationHandler {
            try await review.preflight(work: work, free: available, reader: reader)
        } onCancel: { }
        try Task.checkCancellation()
        var shots = [ExposureBracketShot]()
        for (index, source) in verified.enumerated() {
            try Task.checkCancellation()
            let photo = ExposureBracketReview.plain(source)
            let path = work.appendingPathComponent("\(index).bracket")
            shots.append(try await exportPipeline.exposureBracketShot(for: photo, flatFieldProfile: review.profile, in: path))
            try scratch.check(work)
            progress(Int(25 * Double(index + 1) / Double(verified.count)))
        }
        let info = LinearTIFF.Info(software: "JiGuang Negative Lab",
                                   description: "Exposure bracket: " + review.draft.names.joined(separator: ", "),
                                   date: ExportMetadata.scanTime(review.originals[0].capturedAt))
        let all = shots
        shots = []
        let (steps, feed) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task.detached(priority: .userInitiated) {
            defer { feed.finish() }
            return try ExposureBracketNegative.write(all, to: hidden, info: info, progress: { step in feed.yield(step) })
        }
        let result = try await withTaskCancellationHandler {
            for await step in steps { progress(25 + Int(75 * step)) }
            return try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard let staged = SourceFileRevision(hidden),
              staged.size > Int64(result.registration.width * result.registration.height * 6) else {
            throw ExposureBracketProblem.partial
        }
        let imported = await pipeline.importSources([hidden])
        guard SourceFileRevision(hidden) == staged,
              var picture = imported.first, picture.originalFileInfo != nil else { throw ExposureBracketProblem.partial }
        guard validExposureBracket(review), let place = location(of: review.draft.ids[0]) else {
            throw ExposureBracketFailure.changed
        }
        let first = rolls[place.roll].assets[place.asset]
        let stem = first.filenameStem + "-" + L10n.catalogueTitle("bracket.suffix", fallback: "包围曝光")
        var target: URL?
        for number in 1...1000 {
            let candidate = review.parent.appendingPathComponent(number == 1 ? "\(stem).tif" : "\(stem)-\(number).tif")
            do {
                try review.directory.check(review.parent)
                try VerifiedStorage.publish(hidden, to: candidate, replace: false)
                target = candidate
                break
            } catch where Self.isBracketNameCollision(error) {
                continue
            }
        }
        guard let target else { throw ExposureBracketFailure.changed }
        guard registerUndo(.init("command.exposureBracket", fallback: "合成包围曝光底片")) else {
            try? files.removeItem(at: target)
            throw CancellationError()
        }
        if tether != nil { tetherWatch.finish(target) }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        picture.becomeExposureBracket(from: first, ids: review.draft.ids, at: target)
        let family = Set(copyFamily(of: first).map(\.id))
        let position = rolls[place.roll].assets.lastIndex { family.contains($0.id) } ?? place.asset
        rolls[place.roll].assets.insert(picture, at: position + 1)
        joinOpenAlbum([(first.id, picture.id)])
        let follows = selectedAssetIDs == Set(review.draft.ids)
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
        let answer = notice + StudioMessage("bracket.done", "已把 %@ 张包围曝光合成为“%@”，%@ × %@ 像素", review.draft.ids.count, picture.filename,
                                             picture.originalFileInfo?.width ?? 0, picture.originalFileInfo?.height ?? 0)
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

    private static func isBracketNameCollision(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .EEXIST { return true }
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteFileExists { return true }
        let ns = error as NSError
        return ns.domain == "Win32" && (ns.code == 80 || ns.code == 183)
    }
}

package extension FilmAsset {
    internal mutating func becomeExposureBracket(from first: FilmAsset, ids: [UUID], at target: URL) {
        inheritScanDetails(from: first, at: target)
        isSlide = first.isSlide
        isBlackAndWhite = first.isBlackAndWhite
        exposureBracketFrom = ids
    }
}
