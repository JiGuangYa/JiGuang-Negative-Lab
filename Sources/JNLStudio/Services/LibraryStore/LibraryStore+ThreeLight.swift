import Foundation
import JNLCore

/// A frozen selection. An arrival never advances a counter or fills an
/// empty slot. Each group requires an explicit light order before writing.
package struct ThreeLightDraft: Codable, Equatable, Sendable {
    package static let lightOrders = ["RGB", "RBG", "GRB", "GBR", "BRG", "BGR"]
    package static let maxShots = 36
    package let id: UUID
    package let ids: [UUID]
    package let names: [String]
    package let orders: [String]
    package let minimum: Double
    package let maximum: Double

    package func accepts(_ choices: [String], gains: [Double]) -> Bool {
        choices.count == ids.count / 3 && choices.allSatisfy(orders.contains)
            && gains.count == 3 && gains.allSatisfy(ThreeLightNegative.gainRange.contains)
    }
}

struct ThreeLightReview: Sendable {
    let draft: ThreeLightDraft
    let rollID: UUID
    let originals: [FilmAsset]
    let sources: [PreviewSourceIdentity]
    let profile: FlatFieldProfile?
    let parent: URL
    let directory: ExportDirectory

    /// Keep source coordinates, not any analysis made for an edited preview.
    static func plain(_ asset: FilmAsset) -> FilmAsset {
        var photo = asset
        photo.filmAnalysis = nil
        photo.isConverted = false
        photo.adjustments = .neutral
        return photo
    }

    func groups(_ choices: [String], from originals: [FilmAsset]) -> [[FilmAsset]] {
        choices.enumerated().map { index, order in
            let letters = Array(order)
            return "RGB".map { originals[3 * index + letters.firstIndex(of: $0)!] }
        }
    }

    func checkFiles() throws {
        try directory.check(parent)
        guard originals.compactMap({ PreviewSourceIdentity(Self.plain($0)) }) == sources else { throw LightFailure.changed }
    }

    /// Exact duplicate copies can have different names and different inodes.
    /// Compare like sizes in bounded chunks and stop at the first difference.
    func preflight(work: URL, free: @Sendable (URL) -> Int?, reader: any StudioImageEngine) async throws -> [FilmAsset] {
        try checkFiles()
        var verified = originals
        var total = 0, largest = 0
        for (i, source) in sources.enumerated() {
            try Task.checkCancellation()
            // Older libraries may not have recorded the source header. Read
            // it for this job without migrating or changing the source asset.
            if verified[i].originalFileInfo == nil {
                let tags = await reader.metadata(for: source.url)
                verified[i].originalFileInfo = OriginalFileInfo(url: source.url, metadata: tags)
            }
            guard let info = verified[i].originalFileInfo else { throw SameViewProblem.partial }
            guard info.width >= 128, info.height >= 128,
                  info.width <= 100_000, info.height <= 100_000,
                  info.width * info.height <= min(reader.largestScan ?? .max, 100_000_000) else { throw SameViewProblem.size }
            guard source.size > 0, !info.dated(as: source.url).differs(from: info) else { throw LightFailure.changed }
            let pixels = info.width * info.height
            largest = max(largest, pixels)
            total += pixels
            for other in sources.prefix(i) where source.size == other.size {
                if try Self.identical(source.url, other.url) { throw LightFailure.duplicate }
            }
        }
        let output = total * 2 + 16 * 1024 * 1024, scratch = largest * 12
        let local = try VerifiedStorage.volume(work) == VerifiedStorage.volume(parent)
        if let space = free(parent), space < output + (local ? scratch : 0) { throw LightFailure.space }
        if !local, let space = free(work), space < scratch { throw LightFailure.space }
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

/// Captured by the writer before handing the path to another decoder.
private struct StagedNegative: Sendable {
    let identity: PreviewSourceIdentity
    let registration: SameViewRegistration
    var unchanged: Bool {
        PreviewSourceIdentity(FilmAsset(id: identity.id, url: identity.url)) == identity
    }
}

private struct LightFailure: StudioMessageError {
    let notice: StudioMessage
    var errorDescription: String? { notice.text }

    static var changed: Self { .init(notice: .init("rgb.changed", "原片或胶卷已更改。请检查文件并重新选择。")) }
    static var duplicate: Self { .init(notice: .init("rgb.duplicate", "选中了重复的翻拍。请为每种灯光选择一张不同的原片。")) }
    static var space: Self { .init(notice: .init("rgb.space", "磁盘空间不足。请在原片盘和临时文件盘上腾出空间。")) }

    static func explain(_ problem: SameViewProblem) -> Self {
        let notice: StudioMessage = switch problem {
        case .size: .init("rgb.size", "请使用相同尺寸的整张原片，短边至少 128 像素，最多 1 亿像素。")
        case .signal: .init("rgb.signal", "所选通道缺少信号或细节。请检查灯光顺序和曝光。")
        case .clipped: .init("rgb.clipped", "通道有大片死黑或过曝。请调整曝光并重拍。")
        case .moved: .init("rgb.moved", "底片移动或变形过多。请固定相机并压平底片。")
        case .ambiguous: .init("rgb.evidence", "无法确认是同一画面。请检查分组，并选择多处细节清晰的翻拍。")
        case .count, .calibration: .init("rgb.check", "请核对每组文件和灯光顺序，填写三个校准增益。")
        case .partial: .init("rgb.partial", "无法完整读取翻拍。请等待传输结束并检查文件。")
        }
        return Self(notice: notice)
    }
}

package extension LibraryStore {
    var threeLightDraft: ThreeLightDraft? { threeLightReview?.draft }

    var threeLightRefusal: StudioMessage? {
        if selectedSection == .trash { return .init("studio.restoreFirst", "先把这张照片恢复到图库") }
        if isLibraryWriteProtected { return .init("studio.locked", "图库只读") }
        if isBatchRunning { return .init("studio.waitForBatch", "批量去色罩完成后再试") }
        if sharePreparation != nil || threeLightReview != nil { return .init("rgb.busy", "请先完成或取消当前操作。") }
        let photos = selectedAssets
        guard (3...ThreeLightDraft.maxShots).contains(photos.count), photos.count.isMultiple(of: 3),
              Set(photos.compactMap { location(of: $0.id)?.roll }).count == 1,
              Set(photos.map { $0.url.deletingLastPathComponent().standardizedFileURL }).count == 1,
              Set(photos.map(\.url.standardizedFileURL)).count == photos.count,
              photos.allSatisfy({ !$0.isEvenAlready && !$0.isVirtualCopy && $0.sourceCrop == nil && $0.trashedAt == nil })
        else { return .init("rgb.select", "请在同一胶卷和文件夹中选择 1 到 12 组原片，每组三张。") }
        return photos.contains(where: isSourceMissing) ? StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") : nil
    }

    internal func reviewThreeLight() {
        guard threeLightRefusal == nil else { return }
        let photos = selectedAssets.sorted { $0.sourceFilename.localizedStandardCompare($1.sourceFilename) == .orderedAscending }
        let files = photos.compactMap { PreviewSourceIdentity(ThreeLightReview.plain($0)) }
        let folder = photos[0].url.deletingLastPathComponent()
        guard let index = location(of: photos[0].id)?.roll, files.count == photos.count,
              let directory = try? ExportDirectory(folder) else { alert = LightFailure.changed.notice; return }
        let range = ThreeLightNegative.gainRange
        let draft = ThreeLightDraft(id: UUID(), ids: photos.map(\.id), names: photos.map(\.sourceFilename),
                                    orders: ThreeLightDraft.lightOrders,
                                    minimum: range.lowerBound, maximum: range.upperBound)
        threeLightReview = ThreeLightReview(draft: draft, rollID: rolls[index].id, originals: photos, sources: files,
                                           profile: rolls[index].flatFieldProfile, parent: folder, directory: directory)
    }

    func closeThreeLight() { threeLightReview = nil }

    @discardableResult
    func combineThreeLight(_ id: UUID, orders: [String], gains: [Double]) -> Bool {
        guard let review = threeLightReview, review.draft.id == id, review.draft.accepts(orders, gains: gains) else { return false }
        closeThreeLight()
        guard shareTask == nil, validThreeLight(review) else { alert = LightFailure.changed.notice; return false }
        prepareFiles(100, threeLight: orders.count, make: { store, progress in
            do {
                return try await store.withPagesPaused {
                    try await store.makeNegatives(review, orders: orders, gains: gains, progress: progress)
                }
            } catch let problem as SameViewProblem { throw LightFailure.explain(problem) }
        }, done: { _ in })
        return true
    }

    private func validThreeLight(_ review: ThreeLightReview) -> Bool {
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

    private func makeNegatives(_ review: ThreeLightReview, orders: [String], gains: [Double],
                               progress: @escaping @MainActor (Int) -> Void) async throws -> [URL] {
        try Task.checkCancellation()
        let files = FileManager.default, token = UUID().uuidString
        let work = platform.sharedFilesFolder.appendingPathComponent(token, isDirectory: true)
        let stage = review.parent.appendingPathComponent(".jnl-rgb-" + token, isDirectory: true)
        let destination = review.parent.appendingPathComponent("RGB-" + review.draft.id.uuidString.prefix(8), isDirectory: true)
        try files.createDirectory(at: work.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        let scratch = try ExportDirectory(work)
        defer { if (try? scratch.check(work)) != nil { try? files.removeItem(at: work) } }
        let available = exportFreeSpace, reader = exportPipeline
        let check = Task.detached(priority: .userInitiated) {
            try await review.preflight(work: work, free: available, reader: reader)
        }
        let verified = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        let staging = try ExportDirectory(stage)
        var staged = [StagedNegative]()
        defer {
            if (try? staging.check(stage)) != nil {
                for item in staged where item.unchanged { try? files.removeItem(at: item.identity.url) }
                if (try? files.contentsOfDirectory(atPath: stage.path))?.isEmpty == true {
                    try? files.removeItem(at: stage)
                }
            }
        }
        let groups = review.groups(orders, from: verified)
        var results = [FilmAsset]()
        for (n, group) in groups.enumerated() {
            try Task.checkCancellation()
            try staging.check(stage)
            try scratch.check(work)
            try review.checkFiles()
            let stem = group[0].filenameStem.prefix(48)
            let output = stage.appendingPathComponent("\(n + 1)-\(stem)-RGB.tif")
            let result: StagedNegative
            do {
                result = try await writeNegative(group, profile: review.profile, gains: gains, work: work, to: output) { step in
                    progress(Int(99 * (Double(n) + step) / Double(groups.count)))
                }
            } catch let problem as SameViewProblem {
                let names = group.map(\.sourceFilename).joined(separator: ", ")
                throw LightFailure(notice: .literal(names + " · ") + LightFailure.explain(problem).notice)
            }
            staged.append(result)
            try Task.checkCancellation()
            let imported = await pipeline.importSources([output])
            guard result.unchanged else { throw LightFailure.changed }
            guard let picture = imported.first, let info = picture.originalFileInfo,
                  info.width == result.registration.width, info.height == result.registration.height,
                  result.identity.size > Int64(info.width * info.height * 6)
            else { throw SameViewProblem.partial }
            results.append(picture)
        }

        // Publication is one exclusive directory rename. No partially
        // written photo or partial batch is ever visible to a folder watch.
        try Task.checkCancellation()
        try staging.check(stage)
        guard validThreeLight(review), let first = location(of: review.originals[0].id),
              staged.allSatisfy(\.unchanged),
              Set(try files.contentsOfDirectory(atPath: stage.path)) == Set(results.map(\.filename))
        else { throw LightFailure.changed }
        try VerifiedStorage.publish(stage, to: destination, replace: false)
        guard registerUndo(L10n.catalogueTitle("windows.rgb.title", fallback: "合成 RGB 底片")) else { throw CancellationError() }
        for i in results.indices {
            let url = destination.appendingPathComponent(results[i].filename)
            let source = asset(withID: groups[i][0].id) ?? groups[i][0]
            results[i].inheritScanDetails(from: source, at: url)
            results[i].threeLightFrom = groups[i].map(\.id)
            if tether != nil { tetherWatch.finish(url) }
        }
        rolls[first.roll].assets.append(contentsOf: results)
        let follows = selectedAssetIDs == Set(review.draft.ids)
        var notice = StudioMessage.empty
        if follows {
            joinOpenAlbum(zip(groups, results).map { ($0[0].id, $1.id) })
            finishSpatialEditing(silent: true)
            isEditingFilmAperture = false
            isShowingOriginal = false
            notice = revealCreated(results)
            selectedAssetID = results[0].id
            selectedAssetIDs = Set(results.map(\.id))
            selectionAnchorID = results[0].id
            filmAnalysis = nil
            syncActiveDevelopmentPreset()
        }
        saveLibrary()
        let answer = notice + StudioMessage("rgb.done", "已合成 %@ 张 RGB 底片，存入“%@”", results.count, destination.lastPathComponent)
        statusNotice = answer
        let focus = results[0].id
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard follows, selectedAssetID == focus else { return }
            await renderSelectedPreview()
            if selectedAssetID == focus { repeatAnswer(answer) }
        }
        return results.map(\.url)
    }

    /// At most one decoder, three mapped monochrome planes and one output
    /// strip at a time, regardless of the number of negatives in this job.
    private func writeNegative(_ group: [FilmAsset], profile: FlatFieldProfile?, gains: [Double], work: URL, to output: URL,
                               progress: @escaping @MainActor (Double) -> Void) async throws -> StagedNegative {
        let paths = group.indices.map { work.appendingPathComponent("\($0).plane") }
        defer { for path in paths { try? FileManager.default.removeItem(at: path) } }
        var planes = [SameViewPlane]()
        for i in group.indices {
            try Task.checkCancellation()
            let photo = ThreeLightReview.plain(group[i])
            let plane = try await exportPipeline.lightPlane(for: photo, channel: i, flatFieldProfile: profile, in: paths[i])
            if let info = photo.originalFileInfo, plane.width * plane.height != info.width * info.height { throw SameViewProblem.partial }
            planes.append(plane)
            progress(0.12 * Double(i + 1))
        }
        let info = LinearTIFF.Info(software: "JiGuang Negative Lab", description: "RGB: " + group.map(\.sourceFilename).joined(separator: ", "),
                                   date: ExportMetadata.scanTime(group[0].capturedAt))
        let (steps, feed) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let inputs = planes
        let task = Task.detached(priority: .userInitiated) {
            var created: OriginalIdentity?
            defer { feed.finish() }
            do {
                let result = try ThreeLightNegative.write(inputs, gains: gains, to: output, info: info,
                    didCreate: { created = try OriginalIdentity(output) }, progress: { feed.yield($0) })
                guard let identity = PreviewSourceIdentity(FilmAsset(url: output)),
                      try OriginalIdentity(output) == created else { throw LightFailure.changed }
                return StagedNegative(identity: identity, registration: result.registration)
            } catch {
                if let created, (try? OriginalIdentity(output)) == created { try? FileManager.default.removeItem(at: output) }
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            for await step in steps { progress(0.36 + 0.64 * step) }
            return try await task.value
        } onCancel: { task.cancel() }
    }
}
