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

package extension LibraryStore {
    /// Whether new negatives are developed as soon as they are in the library.
    var convertsImports: Bool {
        get { platform.defaults.bool(forKey: ImportConversion.defaultsKey) }
        set { platform.defaults.set(newValue, forKey: ImportConversion.defaultsKey) }
    }

    func importURLs(_ urls: [URL], into targetRollID: UUID? = nil) async {
        let urls = urls.filter { !isOwnDrag($0) }
        guard !urls.isEmpty else { return }
        guard !refuseDuringBatch("导入"), !refuseDuringImport() else { return }
        let packages = urls.filter { $0.pathExtension.caseInsensitiveCompare(RollPackage.extensionName) == .orderedSame }
        for package in packages { await importRollPackage(package) }
        let photos = urls.filter { $0.pathExtension.caseInsensitiveCompare(RollPackage.extensionName) != .orderedSame }
        guard !photos.isEmpty else { return }
        await withImportProgress { [self] id in await runImport(photos, into: targetRollID, id: id) }
    }

    /// Imports a self-contained roll without ever merging it into an existing
    /// roll. Originals in the package are copied beside the library with
    /// exclusive creates, while missing originals remain offline and can be
    /// relinked in the normal way.
    private func importRollPackage(_ url: URL) async {
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                try RollPackage.read(from: url, sourceFolder: url.deletingLastPathComponent(), remapIDs: true)
            }.value
            var roll = contents.roll
            let packageRoot = libraryFolderURL.appendingPathComponent("Roll Packages", isDirectory: true)
                .appendingPathComponent(roll.id.uuidString, isDirectory: true)
            var copied = [String: URL]()
            if !contents.originals.isEmpty {
                try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
                for (key, data) in contents.originals {
                    let relative = String(key.dropFirst("originals/".count))
                    guard !relative.isEmpty, !relative.contains(".."), !relative.hasPrefix("/") else { continue }
                    let destination = packageRoot.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard FileManager.default.createFile(atPath: destination.path, contents: data) else { continue }
                    copied[relative] = destination
                }
                for index in roll.assets.indices {
                    let relative = roll.assets[index].url.path
                    if let destination = copied[relative] { roll.assets[index].url = destination }
                }
                roll.sourceFolder = packageRoot
            }
            guard registerUndo("导入胶卷档案", snapshotRolls: rolls) else { return }
            rolls.append(roll)
            selectedRollID = roll.id
            selectedSection = .roll
            selectedAssetID = roll.assets.first?.id
            selectedAssetIDs = Set(roll.assets.first.map { [$0.id] } ?? [])
            selectionAnchorID = selectedAssetID
            saveLibrary()
            statusNotice = StudioMessage("studio.rollPackageImported", "已导入胶卷档案“%@”，共 %@ 张", roll.name, roll.assets.count)
        } catch is CancellationError {
            statusNotice = StudioMessage("studio.importCancelled", "已取消导入")
        } catch {
            alert = .failure(error)
        }
    }

    internal func withImportProgress(_ operation: @escaping @MainActor (UUID) async -> Void) async {
        let id = UUID()
        importID = id
        importState = ImportProgress()
        isImporting = true
        let task = Task { await operation(id) }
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
        importTask?.cancel()
        importState?.isCancelling = true
        importProgress?.isCancelling = true
    }

    /// Two imports at once would ask about duplicates neither has added yet.
    internal func refuseDuringImport() -> Bool {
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
    internal func convertImport() {
        let photos = importedNegatives
        if !photos.isEmpty { startBatchConversion(of: photos) }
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
