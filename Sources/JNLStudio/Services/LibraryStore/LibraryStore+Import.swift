import Foundation
import JNLCore

/// How far an import has come.
package struct ImportProgress: Codable, Sendable, Equatable {
    package var completed = 0
    /// Unknown while the folders are still searched.
    package var total: Int?
    package var filename = ""
    package var isCancelling = false
    /// A localization key for a file operation sharing the import progress bar.
    package var activity: String?

    package init(completed: Int = 0, total: Int? = nil, filename: String = "", isCancelling: Bool = false) {
        self.completed = completed
        self.total = total
        self.filename = filename
        self.isCancelling = isCancelling
    }

    package var fractionCompleted: Double? {
        total.map { $0 == 0 ? 0 : Double(completed) / Double($0) }
    }
}

package enum ImportConversion {
    package static let defaultsKey = "JNLConvertsImports"
}

struct ImportFiles: Sendable {
    var files: [URL] = []
    var offline: Set<URL> = []
    var failure: StudioMessage?
}

extension StudioMessage {
    static func importUnavailable(_ url: URL) -> Self {
        StudioMessage("studio.importUnavailable", "无法读取“%@”，未导入照片。请检查连接和读取权限后重试。", url.lastPathComponent)
    }
}

package extension LibraryStore {
    /// Whether new negatives are developed as soon as they are in the library.
    var convertsImports: Bool {
        get { platform.defaults.bool(forKey: ImportConversion.defaultsKey) }
        set { platform.defaults.set(newValue, forKey: ImportConversion.defaultsKey) }
    }

    func importURLs(_ urls: [URL], into targetRollID: UUID? = nil) async {
        await startup?.value
        let urls = urls.filter { !isOwnDrag($0) }
        guard !urls.isEmpty else { return }
        if frameLog != nil, urls.contains(where: { FrameLog.importExtensions.contains($0.pathExtension.lowercased()) }) {
            dropFrameLog(urls)
            return
        }
        guard !refuseDuringBatch("导入"), !refuseDuringImport() else { return }
        let packages = urls.filter { $0.pathExtension.lowercased() == RollPackage.fileExtension }
        for package in packages where !isImporting {
            await withImportProgress { [self] id in await importRollPackage(package, id: id) }
        }
        let photos = urls.filter { !packages.contains($0) }
        guard !photos.isEmpty, !isImporting else { return }
        await withImportProgress { [self] id in await runImport(photos, into: targetRollID, id: id) }
    }

    /// A caller without a window chooses to link all originals, including
    /// previously linked ones, in one new roll. Decode before registering undo.
    func importFolderAsRoll(
        _ folder: URL, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> Int {
        await startup?.value
        try Task.checkCancellation()
        typealias Failure = FileDevelopment.Failure
        let failed = Failure(L10n.catalogueTitle("shortcuts.importFailed", fallback: "Could not save the new roll."))
        let empty = Failure(L10n.catalogueTitle("cli.input", fallback: "No readable photo found."))
        if isImporting { throw Failure(importRefusal.text) }
        if interruptedImport != nil { throw Failure(StudioMessage.pendingImport.text) }
        if isBatchRunning { throw Failure(L10n.catalogueTitle("windows.studio.converting", fallback: "Batch conversion is running.")) }
        guard !isLibraryWriteProtected, libraryWriter.canWrite() else {
            throw Failure(libraryLockMessage ?? L10n.catalogueTitle("windows.studio.locked", fallback: "Read-only library"))
        }
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw empty }
        let root = URL(fileURLWithPath: folder.path, isDirectory: true)
        var result: Result<Int, Error> = .failure(CancellationError())
        await withImportProgress { [self] id in
            do {
                let found = await Self.filesForImport([root])
                try Task.checkCancellation()
                if let failure = found.failure { throw Failure(failure.text) }
                let files = found.files
                guard !files.isEmpty else { throw empty }
                progress(0, files.count)
                let assets = await readImport(files)
                try Task.checkCancellation()
                for (index, asset) in assets.enumerated() {
                    try Task.checkCancellation()
                    importState = ImportProgress(completed: index, total: assets.count, filename: asset.filename)
                    _ = try await pipeline.thumbnailFrame(for: asset, colorLook: nil, flatFieldProfile: nil,
                                                          rollDensityReference: nil, maxDimension: 96)
                    progress(index + 1, files.count)
                }
                try Task.checkCancellation()
                let group = ImportGroup(folder: root, name: root.deletingPathExtension().lastPathComponent, files: files)
                let added = try await finishImport(assets, groups: [group], id: id, source: files.first, requiresWrite: true)
                guard let added, let roll = activeRoll(added), roll.assets.count == files.count,
                      flushPendingSave(), !isLibraryWriteProtected, !hasUnwrittenLibraryChanges else {
                    try Task.checkCancellation()
                    throw failed
                }
                result = .success(roll.assets.count)
            } catch {
                result = .failure(error)
            }
        }
        return try result.get()
    }

    internal func withImportProgress(_ operation: @escaping @MainActor (UUID) async -> Void) async {
        let id = UUID()
        importID = id
        importState = ImportProgress()
        isImporting = true
        let task = Task {
            await operation(id)
            if importID == id {
                if Task.isCancelled { statusNotice = .init("studio.importCancelled", "已取消导入") }
                endImport(id)
            }
        }
        importTask = task
        // Written a few times a second at most, however fast the files are.
        importPump = Task { [weak self, importDelay] in
            try? await Task.sleep(for: importDelay)
            while !Task.isCancelled, let self {
                if importProgress != importState { importProgress = importState }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        endImport(id)
    }

    /// Nothing is in the library yet, so there is nothing to take back.
    func cancelImport() {
        guard isImporting else { return }
        suspendImport = false
        importTask?.cancel()
        platform.cancelImportPrompt()
        importState?.isCancelling = true
        importProgress?.isCancelling = true
    }

    /// A dropped transport has supplied no answer. In particular, dismissing
    /// the pending question must not silently authorize "Skip duplicates".
    func interruptImport() {
        guard isImporting, importTask?.isCancelled != true else { return }
        suspendImport = true
        importTask?.cancel()
    }

    /// Two imports at once would ask about duplicates neither has added yet.
    internal func refuseDuringImport() -> Bool {
        if interruptedImport != nil {
            alert = .pendingImport
            return true
        }
        guard isImporting else { return false }
        alert = importRefusal
        return true
    }

    internal var importRefusal: StudioMessage {
        StudioMessage("studio.importBusy", L10n.catalogueTitle("windows.studio.importBusy", fallback: "正在导入照片，请在完成或取消后再导入。"))
    }

    /// The photos are in, or never will be. What follows only shows them.
    internal func endImport(_ id: UUID) {
        guard importID == id else { return }
        closeImportRequest()
        importID = nil
        importPump?.cancel()
        importPump = nil
        importTask = nil
        importState = nil
        importProgress = nil
        isImporting = false
    }

    /// A question stands alone, without a bar that does not move behind it.
    internal func askDuringImport(_ prompt: StudioPrompt) async -> String? {
        let state = importState
        importState = nil
        importProgress = nil
        defer { importState = state }
        return await withCheckedContinuation { reply in
            platform.prompt(prompt) { reply.resume(returning: $0) }
        }
    }

    internal func readImport(_ files: [URL]) async -> [FilmAsset] {
        importState = ImportProgress(total: files.count, filename: files.first?.lastPathComponent ?? "",
                                     isCancelling: Task.isCancelled)
        return await pipeline.importSources(files) { [weak self] completed in
            self?.importState?.completed = completed
            if completed < files.count { self?.importState?.filename = files[completed].lastPathComponent }
        }
    }

    /// A batch started in the meantime keeps the library to itself.
    internal func awaitBatch() async {
        while isBatchRunning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// What the last import brought in and is still a negative.
    internal var importedNegatives: [FilmAsset] {
        importedPhotos.compactMap(asset(withID:)).filter { $0.trashedAt == nil && !$0.isDeveloped && !isSourceMissing($0) }
    }

    /// Exactly the photos of the last import, wherever the selection is now.
    internal func convertImport(completion: (@MainActor () -> Void)? = nil) {
        let photos = importedNegatives
        if !photos.isEmpty { startBatchConversion(of: photos, completion: completion) }
    }

    /// Someone who opens the first roll sees an orange picture and does not
    /// know why. One line says so until the first photo is developed.
    var showsMaskHint: Bool {
        guard activeRolls.count == 1, let roll = activeRolls.first, let asset = selectedAsset,
              selectedSection != .trash, !asset.isDeveloped, !isSourceMissing(asset), !isBatchRunning,
              testStrip == nil, lightbox == nil, !isComparing, !isSpatialEditing, !isEditingFilmAperture,
              filmFamily(named: roll.filmStock) != .blackAndWhiteNegative
        else { return false }
        return !rolls.contains { $0.assets.contains(where: \.isConverted) }
    }
}
