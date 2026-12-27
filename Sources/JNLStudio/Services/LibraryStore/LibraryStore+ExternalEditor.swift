import Foundation
import JNLCore

// MARK: - Retouching in another program

/// The files JNL looks after while another program works on them.
struct RetouchWatch {
    var task: Task<Void, Never>?
    var isChecking = false
    /// Opened in this session: these are looked at every few seconds.
    var opened: Set<UUID> = []
}

package extension LibraryStore {
    static let externalEditorDefaultsKey = "JNLExternalEditor"
    /// More photos than this are only made after asking.
    static let retouchLimit = 10

    /// Everything the photo holds, in a colour space every editor knows.
    internal nonisolated static let retouchRecipe = ExportRecipe(
        format: .tiff, bitDepth: .sixteen, colorSpace: .adobeRGB1998, jpegQuality: 1, filenameSuffix: "", embedsMetadata: true
    )

    /// The chosen program without its ending, as people know it.
    var externalEditorName: String? {
        externalEditor.map { $0.deletingPathExtension().lastPathComponent }
    }

    var externalEditTitle: String {
        guard let name = externalEditorName else { return L10n.catalogueTitle("command.externalEdit", fallback: "用其他软件修图…") }
        return L10n.catalogueTitle("command.externalEditIn", fallback: "用 %@ 修图").replacingOccurrences(of: "%@", with: name)
    }

    var canEditExternally: Bool {
        selectedSection != .trash && selectedAsset != nil && !isBatchRunning && !isLibraryWriteProtected
    }

    /// Beside the exported files, so that both are found together.
    internal var retouchFolder: URL? {
        (exportDestinationFolder ?? storage.exportDestination ?? platform.defaultExportFolder)?.deletingLastPathComponent().appendingPathComponent(
            L10n.catalogueTitle("retouch.folder", fallback: "JNL 修图"), isDirectory: true
        )
    }

    /// Only the system's own dialog can choose the program.
    @discardableResult
    func chooseExternalEditor() -> Bool {
        guard let editor = platform.choose(.externalEditor(externalEditor)).first else { return false }
        externalEditor = editor
        return true
    }

    /// Makes a finished TIFF of every selected photo, adds it to the roll and
    /// opens it. A photo that is such a file already is opened itself.
    func editExternally() {
        guard canEditExternally, let (photos, left) = shareable(selectedAssets, limit: nil) else { return }
        if externalEditor.map({ !platform.sourceProbe.exists($0) }) ?? true, !chooseExternalEditor() { return }
        let sources = photos.filter { !$0.isRetouched }, files = photos.filter(\.isRetouched)
        guard !sources.isEmpty else { return openForRetouch(files, left: left) }
        guard sources.count > Self.retouchLimit else { return makeRetouchFiles(of: sources, opening: files, left: left) }
        platform.prompt(StudioPrompt(
            kind: .retouchMany, title: StudioMessage("studio.retouchMany", "为 %@ 张照片各做一个 TIFF？", sources.count),
            message: StudioMessage("studio.retouchManyText", "每张都是全尺寸 16 位文件，需要一些时间和磁盘空间。"),
            accept: StudioMessage("studio.retouchManyAccept", "继续")
        )) { [weak self] answer in
            if answer != nil { self?.makeRetouchFiles(of: sources, opening: files, left: left) }
        }
    }

    private func makeRetouchFiles(of photos: [FilmAsset], opening others: [FilmAsset], left: StudioMessage) {
        guard let folder = retouchFolder else {
            alert = StudioMessage("studio.retouchFolder", "请先在设置中选择导出文件夹")
            return
        }
        let ids = photos.map(\.id)
        prepareFiles(ids.count, make: { store, progress in
            try await store.retouchFiles(of: ids, in: folder, progress: progress)
        }, done: { [weak self] files in
            self?.addRetouched(files, of: ids, opening: others, left: left)
        })
    }

    /// All files or none. They reach their folder when the last one is done.
    private func retouchFiles(of ids: [UUID], in folder: URL, progress: @MainActor (Int) -> Void) async throws -> [URL] {
        let disk = FileManager.default, now = Date.now, recipe = Self.retouchRecipe
        let work = platform.sharedFilesFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try disk.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? disk.removeItem(at: work) }
        var made: [(file: URL, stem: String)] = []
        for id in ids {
            await analyzeMissingRollDensity(forRollOf: id)
            try Task.checkCancellation()
            guard let asset = asset(withID: id) else { throw CancellationError() }
            let file = work.appendingPathComponent("\(made.count).tif")
            // As in the queue, the encoders open a file that is there.
            try Data().write(to: file, options: .withoutOverwriting)
            _ = try await withPagesPaused {
                // Without `mounting`: the other application gets the photo itself.
                try await exportPipeline.export(
                    asset: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                    rollDensityReference: renderedRollDensityReference(for: asset), to: file, recipe: recipe,
                    metadata: signedMetadata(exportMetadata(for: asset), date: now)
                )
            }
            try Task.checkCancellation()
            made.append((file, exportBaseName(for: asset, sequence: made.count + 1, date: now, recipe: recipe)))
            progress(made.count)
        }
        return try await Task.detached(priority: .userInitiated) {
            let disk = FileManager.default
            try disk.createDirectory(at: folder, withIntermediateDirectories: true)
            var placed: [URL] = []
            do {
                for (file, stem) in made {
                    var target = folder.appendingPathComponent(stem + ".tif"), number = 2
                    while disk.fileExists(atPath: target.path) {
                        target = folder.appendingPathComponent("\(stem)-\(number).tif")
                        number += 1
                    }
                    try disk.moveItem(at: file, to: target)
                    placed.append(target)
                }
            } catch {
                for file in placed { try? disk.removeItem(at: file) }
                throw error
            }
            return placed
        }.value
    }

    private func addRetouched(_ files: [URL], of ids: [UUID], opening others: [FilmAsset], left: StudioMessage) {
        Task { [weak self] in
            guard let self else { return }
            let sources = await pipeline.importSources(files)
            let selection = selectedAssetIDs
            // The library may have changed or been locked meanwhile.
            guard sources.count == ids.count, sources.allSatisfy({ $0.originalFileInfo != nil }), !isLibraryWriteProtected,
                  ids.allSatisfy({ location(of: $0) != nil }), registerUndo(Self.retouchStep) else {
                for file in files { try? FileManager.default.removeItem(at: file) }
                statusNotice = StudioMessage("studio.retouchNotAdded", "没能把修图文件加入胶卷，请再试一次")
                return
            }
            finishSpatialEditing(silent: true)
            isEditingFilmAperture = false
            isShowingOriginal = false
            var created: [FilmAsset] = []
            for (var photo, id) in zip(sources, ids) {
                guard let place = location(of: id) else { continue }
                let source = rolls[place.roll].assets[place.asset]
                photo.becomeRetouched(from: source)
                let family = Set(copyFamily(of: source).map(\.id))
                let position = rolls[place.roll].assets.lastIndex { family.contains($0.id) || $0.retouchedFrom.map(family.contains) == true }
                rolls[place.roll].assets.insert(photo, at: (position ?? place.asset) + 1)
                created.append(photo)
            }
            var notice = StudioMessage.empty
            // Somebody who has gone on to other photos stays with them.
            let follows = selection.isSuperset(of: ids)
            if follows, let first = created.first {
                notice = revealCreated(created)
                selectedAssetID = first.id
                selectedAssetIDs = Set(created.map(\.id) + others.map(\.id))
                selectionAnchorID = first.id
                filmAnalysis = selectedAsset?.filmAnalysis
                syncActiveDevelopmentPreset()
            }
            saveLibrary()
            openForRetouch(created + others, left: notice + left)
            let answer = statusNotice
            await loadThumbnails(beforePreview: true)
            guard follows, selectedAssetID == created.first?.id else { return }
            await renderSelectedPreview()
            repeatAnswer(answer)
        }
    }

    internal static var retouchStep: String { L10n.catalogueTitle("undo.retouch", fallback: "添加修图文件") }

    private func openForRetouch(_ photos: [FilmAsset], left: StudioMessage) {
        guard let editor = externalEditor else { return }
        var seen = Set<URL>()
        let files = photos.map(\.url).filter { seen.insert($0).inserted }
        retouchWatch.opened.formUnion(photos.map(\.id))
        statusNotice = StudioMessage("studio.retouchOpened", "已在 %@ 中打开 %@ 张，存储后这里会自动更新", externalEditorName ?? "", files.count) + left
        platform.open(files, with: editor) { [weak self] reason in
            self?.alert = StudioMessage("studio.retouchFailed", "没能打开修图软件：%@", reason)
        }
        watchRetouched()
    }

    // MARK: Changes that come back

    private func watchRetouched() {
        guard retouchWatch.task == nil else { return }
        retouchWatch.task = Task { [weak self, retouchInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: retouchInterval)
                guard let self, !Task.isCancelled else { return }
                retouchWatch.opened = retouchWatch.opened.filter { self.location(of: $0) != nil }
                guard !retouchWatch.opened.isEmpty else { return retouchWatch.task = nil }
                await refreshRetouched(retouchWatch.opened)
            }
        }
    }

    /// Reads files again that another program has saved since. Without `ids`
    /// it looks at every retouched photo of the library.
    func refreshRetouched(_ ids: Set<UUID>? = nil) async {
        guard !retouchWatch.isChecking else { return }
        let photos = rolls.flatMap(\.assets).filter { $0.isRetouched && ids?.contains($0.id) != false }
        guard !photos.isEmpty else { return }
        retouchWatch.isChecking = true
        defer { retouchWatch.isChecking = false }
        // A sleeping disk may take its time.
        let changed = await Task.detached(priority: .utility) { photos.filter(\.hasBeenSavedAgain) }.value
        var infos: [URL: OriginalFileInfo] = [:]
        for url in Set(changed.map(\.url)) {
            // Half a file has no size yet: the next look finds the whole one.
            let tags = await pipeline.metadata(for: url)
            infos[url] = OriginalFileInfo(url: URL(fileURLWithPath: url.path), metadata: tags)
        }
        let updated = changed.filter { infos[$0.url] != nil && location(of: $0.id) != nil }
        guard !updated.isEmpty else { return }
        for photo in updated {
            mutateAsset(photo.id) { $0.originalFileInfo = infos[photo.url] }
            thumbnails.removeValue(forKey: photo.id)
        }
        refreshSourceAvailability(of: updated)
        saveLibrary()
        let shown = updated.contains { $0.id == selectedAssetID }
        let message = updated.count == 1 ? StudioMessage("studio.retouchUpdated", "“%@”已更新", updated[0].filename)
            : StudioMessage("studio.retouchUpdatedCount", "%@ 张修图已更新", updated.count)
        statusNotice = message
        await loadThumbnails(beforePreview: true)
        guard shown else { return }
        await renderSelectedPreview()
        repeatAnswer(message)
    }

    /// Taking the photos out of the roll does not delete the work in them.
    internal func keptRetouchFiles(_ before: [FilmAsset]) -> StudioMessage {
        guard let gone = before.first(where: { location(of: $0.id) == nil }) else { return .empty }
        return StudioMessage("studio.retouchKept", "，文件仍在“%@”中", gone.url.deletingLastPathComponent().lastPathComponent)
    }
}

package extension FilmAsset {
    /// A finished positive made by JNL for another program.
    var isRetouched: Bool { retouchedFrom != nil }

    /// What a photo that was never a negative is called.
    var positiveTitle: String {
        isRetouched ? L10n.catalogueTitle("windows.retouched", fallback: "外部修图") : L10n.catalogueTitle("windows.slide", fallback: "反转片")
    }

    var positiveHint: String {
        isRetouched ? L10n.catalogueTitle("windows.retouched.hint", fallback: "这是在其他软件中修图的正片，JNL 不会再去色罩。")
            : L10n.catalogueTitle("windows.slide.hint", fallback: "反转片本身就是正片，不去色罩，也没有片基与密度设置。")
    }

    /// Film, frame and marks of the source. The picture is finished already.
    internal mutating func becomeRetouched(from source: FilmAsset) {
        capturedAt = source.capturedAt
        record = source.record
        rating = source.rating
        colorLabel = source.colorLabel
        isFavorite = source.isFavorite
        adjustments = .neutral
        filmAnalysis = nil
        otherDevelopment = nil
        isConverted = false
        isEdited = false
        isSlide = true
        retouchedFrom = source.id
    }

    /// Dates lose a fraction of a second in the library file.
    internal var hasBeenSavedAgain: Bool {
        guard let info = originalFileInfo, let now = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (now[.size] as? NSNumber)?.intValue, size > 0 else { return false }
        if let old = info.byteCount, old != size { return true }
        guard let old = info.modifiedAt, let date = now[.modificationDate] as? Date else { return false }
        return abs(date.timeIntervalSince(old)) >= 0.9
    }
}
