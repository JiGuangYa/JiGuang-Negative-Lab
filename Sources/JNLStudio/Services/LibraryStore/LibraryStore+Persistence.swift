import Foundation
import JNLCore

package enum StartupPhase: String, Codable, Sendable {
    case library, preview, migration
}

package struct StartupProgress: Codable, Sendable {
    package let phase: StartupPhase
    package var current: Int? = nil
    package var total: Int? = nil
}

// MARK: - Library and side files

package extension LibraryStore {
    enum SideFile: String {
        case presets = "显影预设"
        case looks = "LUT 目录"
        case templates = "分帧模板"
        case rigs = "翻拍台"
        case albums = "智能相簿"
        case photoAlbums = "相簿"
    }

    var exportQueueWriteProtection: String? { exportQueueProtectionNotice?.text }
    var exportQueueProtectionNotice: StudioMessage? { libraryWriter.lockNotice ?? protectedSideFiles[storage.exportQueue] }
    var libraryLockMessage: String? { libraryWriter.lockMessage }
    var backupStatus: LibraryBackupStatus { libraryWriter.backupStatus }
    var canRecoverLibrary: Bool { libraryRecoveryInfo != nil && libraryLockMessage == nil }
    var isLibraryWriteProtected: Bool { libraryLockMessage != nil || libraryRecoveryInfo != nil }

    func bootstrap() async {
        onStartupProgress?(.init(phase: .library))
        let restoring = FileManager.default.fileExists(atPath: storage.pendingArchive.path)
        if restoring {
            guard await libraryWriter.installPending(storage) else {
                alert = libraryWriter.lockNotice
                return
            }
        }
        removeOldSharedFiles()
        searchText = ""
        loadDevelopmentPresets()
        loadFilmStripTemplates()
        loadColorLooks()
        loadScanRigs()
        loadSmartAlbums()
        loadPhotoAlbums()
        loadExportQueue()
        loadLibrary()
        await checkInterruptedImport()
        recordExportsFromQueue()
        await checkSourcesAtLaunch()
        if !rolls.isEmpty {
            let remembered = platform.defaults.string(forKey: Self.selectedRollDefaultsKey)
                .flatMap(UUID.init(uuidString:))
            selectedRollID = selectedRollID
                ?? activeRoll(remembered)?.id
                ?? activeRolls.first?.id
            openLastCollection()
            selectedAssetID = selectedAssetID ?? startingPhoto()
        } else {
            selectedRollID = nil
            selectedAssetID = nil
            selectedSection = .roll
        }

        if let selectedAssetID {
            selectedAssetIDs = [selectedAssetID]
            selectionAnchorID = selectedAssetID
        }

        if let firstID = selectedAssetID {
            onStartupProgress?(.init(phase: .preview))
            await selectAsset(firstID)
        }
        restoreSecondDisplay()
        await loadThumbnails()
        // Before queued exports run: they adopt the re-measured samples.
        let rowFix = await remeasureSamplesAfterFlatFieldRowFix()
        if didUpgradeFlatFieldRows { announceFlatFieldRowFix(rowFix) }
        startExportQueueIfNeeded()
        if restoring {
            statusNotice = StudioMessage("studio.installed", safetyText("studio.installed", "已恢复图库。原图库副本保存在 Backups 文件夹中。"))
        }
        startArchiveSchedule()
    }

    func sortColorLooks() {
        customColorLooks.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func sortCustomFilmStripTemplates() {
        customFilmStripTemplates.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func sortCustomDevelopmentPresets() {
        customDevelopmentPresets.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var presetEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func loadDevelopmentPresets() {
        let url = storage.developmentPresets
        guard FileManager.default.fileExists(atPath: url.path) else {
            customDevelopmentPresets = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data)
            guard document.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion else {
                throw DevelopmentPresetStoreError.unsupportedSchema(document.schemaVersion)
            }

            var seenIDs = Set(builtInDevelopmentPresets.map(\.id))
            customDevelopmentPresets = document.presets.compactMap { source in
                let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                var preset = source
                preset.name = name
                preset.isBuiltIn = false
                preset.adjustments = reusableAdjustments(from: source.adjustments)
                if seenIDs.contains(preset.id) {
                    preset.id = UUID()
                }
                seenIDs.insert(preset.id)
                return preset
            }
            sortCustomDevelopmentPresets()
        } catch {
            customDevelopmentPresets = []
            reportUnreadableSideFile(url, StudioMessage("studio.readPresets", "显影预设读取失败：") + .failure(error))
        }
    }

    func reportSideFileFailure(_ message: StudioMessage) {
        alert = message
        statusNotice = message
    }

    private func sideFileURL(_ file: SideFile) -> URL {
        switch file {
        case .presets: storage.developmentPresets
        case .looks: storage.colorLooks
        case .templates: storage.filmStripTemplates
        case .rigs: storage.scanRigs
        case .albums: storage.smartAlbums
        case .photoAlbums: storage.photoAlbums
        }
    }

    func canEditSideFile(_ file: SideFile) -> Bool {
        guard libraryWriter.canWrite() else {
            reportSideFileFailure(libraryWriter.lockNotice ?? StudioMessage("studio.locked", "图库只读"))
            return false
        }
        if let reason = protectedSideFiles[sideFileURL(file)] {
            reportSideFileFailure(reason)
            return false
        }
        return true
    }

    @discardableResult
    func saveSideFile(_ document: some Encodable, as file: SideFile) -> Bool {
        guard canEditSideFile(file) else { return false }
        do {
            try libraryWriter.writeSideFile(presetEncoder.encode(document), to: sideFileURL(file))
            unwrittenSideFiles.remove(file)
            return true
        } catch {
            let failure: StudioMessage = switch file {
            case .presets: StudioMessage("studio.presetSave", "显影预设保存失败：%@", error.localizedDescription)
            case .looks: StudioMessage("studio.lutSave", "LUT 目录保存失败：%@", error.localizedDescription)
            case .templates: StudioMessage("studio.templateSave", "分帧模板保存失败：%@", error.localizedDescription)
            case .rigs: StudioMessage("rig.write", "翻拍台设置保存失败：%@", error.localizedDescription)
            case .albums: StudioMessage("studio.albumSave", "智能相簿保存失败：%@", error.localizedDescription)
            case .photoAlbums: StudioMessage("studio.photoAlbumSave", "相簿保存失败：%@", error.localizedDescription)
            }
            reportSideFileFailure(libraryWriter.lockNotice ?? failure)
            return false
        }
    }

    func saveDevelopmentPresets(_ staged: [DevelopmentPreset]) -> Bool {
        let sorted = staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(DevelopmentPresetDocument(presets: sorted), as: .presets) else { return false }
        customDevelopmentPresets = sorted
        return true
    }

    func saveFilmStripTemplates(_ staged: [FilmStripTemplate]) -> Bool {
        let sorted = staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(FilmStripTemplateDocument(templates: sorted), as: .templates) else { return false }
        pendingTemplates = nil
        customFilmStripTemplates = sorted
        return true
    }

    func retrySideFiles() {
        for file in unwrittenSideFiles {
            switch file {
            case .presets: saveSideFile(DevelopmentPresetDocument(presets: customDevelopmentPresets), as: file)
            case .looks: saveSideFile(ColorLookDocument(looks: customColorLooks), as: file)
            case .templates:
                if let pendingTemplates { _ = saveFilmStripTemplates(pendingTemplates) }
            case .rigs: saveSideFile(scanRigs, as: file)
            case .albums: saveSideFile(SmartAlbumDocument(albums: smartAlbums), as: file)
            case .photoAlbums: saveSideFile(PhotoAlbumDocument(albums: photoAlbums), as: file)
            }
        }
    }

    private func loadFilmStripTemplates() {
        let url = storage.filmStripTemplates
        guard FileManager.default.fileExists(atPath: url.path) else {
            customFilmStripTemplates = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: data)
            guard document.schemaVersion <= FilmStripTemplateDocument.currentSchemaVersion else {
                throw FilmStripTemplateStoreError.unsupportedSchema(document.schemaVersion)
            }

            var seenIDs = Set(builtInFilmStripTemplates.map(\.id))
            customFilmStripTemplates = document.templates.compactMap { source in
                let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, FilmStripLayout.isUsable(source.frames, axis: source.axis) else {
                    return nil
                }
                var template = source
                template.name = name
                template.isBuiltIn = false
                template.frames = source.frames(for: source.rawCoordinates)
                if seenIDs.contains(template.id) { template.id = UUID() }
                seenIDs.insert(template.id)
                return template
            }
            sortCustomFilmStripTemplates()
        } catch {
            customFilmStripTemplates = []
            reportUnreadableSideFile(url, StudioMessage("studio.readTemplates", "分帧模板读取失败：") + .failure(error))
        }
    }

    private func loadColorLooks() {
        let url = storage.colorLooks
        guard FileManager.default.fileExists(atPath: url.path) else {
            customColorLooks = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(ColorLookDocument.self, from: data)
            guard document.schemaVersion <= ColorLookDocument.currentSchemaVersion else {
                throw ColorLookStoreError.unsupportedSchema(document.schemaVersion)
            }
            var seen = Set<UUID>()
            customColorLooks = document.looks.compactMap { source in
                guard !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(source.id).inserted
                else { return nil }
                return source
            }
            sortColorLooks()
            if document.damagedLookCount > 0 {
                // The next catalog save drops the unreadable entries; keep
                // the file as it was.
                reportUnreadableSideFile(url, StudioMessage("studio.damagedLooks", "LUT 目录中有 %@ 个 LUT 已损坏，已跳过，其余 LUT 可正常使用。", document.damagedLookCount))
            }
        } catch {
            customColorLooks = []
            reportUnreadableSideFile(url, StudioMessage("studio.readLUT", "LUT 目录读取失败：") + .failure(error))
        }
    }

    /// Loads the catalog. A missing file is a fresh install. An unreadable
    /// file (corrupt, written by a newer JNL, or a transient read error) is
    /// left exactly where it is and the session becomes write-protected until
    /// the user chooses how to recover; nothing can silently overwrite it.
    private func loadLibrary() {
        let url = storage.library
        guard FileManager.default.fileExists(atPath: url.path) else {
            rolls = []
            didReadLibraryIntact = true
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let edits = try LibraryJournal.replay(
                JSONDecoder().decode([FilmRoll].self, from: data), of: data, from: LibraryJournal.location(for: url)
            )
            var loaded = edits.rolls
            recoverRename(in: loaded)
            didReadLibraryIntact = true
            // Analyses and flat-field maps saved before the Core Image
            // row-order fix are mirrored; the backup keeps the file as read.
            var upgradedAnything = false
            for index in loaded.indices {
                let upgraded = loaded[index].upgradeSavedData()
                upgradedAnything = upgradedAnything || upgraded.analyses || upgraded.flatField
                didUpgradeFlatFieldRows = didUpgradeFlatFieldRows || upgraded.flatField
            }
            // Keep offline originals in the catalog so users can relink a moved drive/folder
            // without losing ratings, conversion state or non-destructive adjustments.
            rolls = loaded
            libraryWriter.backUpOriginal(data, rolls: edits.rolls, looks: backupLookNames, replayed: edits.count > 0)
            if upgradedAnything || (edits.count > 0 && !isLibraryWriteProtected) { saveLibrary() }
        } catch {
            rolls = []
            guard libraryLockMessage == nil else { return }
            libraryRecoveryInfo = LibraryLoadFailure(
                message: L10n.text("“%@”可能已损坏、由更新版本的 JNL 写入，或磁盘暂时无法读取。原文件保持原样，未做任何修改；在你选择之前，JNL 不会保存图库。原片不受影响。\n\n（%@）", url.lastPathComponent, error.localizedDescription),
                backupDate: decodableBackup()?.date
            )
            libraryLoadFailure = libraryRecoveryInfo
        }
    }

    private var backupLookNames: [String: String] {
        Dictionary(customColorLooks.map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func decodableBackup() -> (rolls: [FilmRoll], date: Date, upgradedFlatFieldRows: Bool)? {
        let backup = libraryWriter.backupURL
        let legacy = (try? FileManager.default.attributesOfItem(atPath: backup.path))?[.modificationDate] as? Date
        let history = HistoryBackup(library: storage.library)
        var copies = history.entries()
        if let legacy { copies.append(.init(url: backup, date: legacy, bytes: 0)) }
        for entry in copies.sorted(by: { $0.date > $1.date }) {
            let url = entry.url
            let saved = url == backup ? (try? JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: url)))
                : (try? HistoryBackup.read(url).rolls)
            guard var rolls = saved else { continue }
            var upgraded = false
            for i in rolls.indices { upgraded = rolls[i].upgradeSavedData().flatField || upgraded }
            return (rolls, entry.date, upgraded)
        }
        return nil
    }

    /// Copies a partly readable side file (e.g. the LUT catalog) beside
    /// itself before a save rewrites it without the damaged entries.
    private func preserveDamagedSideFile(_ url: URL) -> URL? {
        guard libraryLockMessage == nil else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let destination = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.deletingPathExtension().lastPathComponent).damaged-\(formatter.string(from: .now)).\(url.pathExtension)"
        )
        do {
            guard libraryWriter.canWrite() else { return nil }
            try platform.preserveCopy(of: url, at: destination)
            return destination
        } catch {
            return nil
        }
    }

    func reportUnreadableSideFile(_ url: URL, _ message: StudioMessage) {
        // Several files can fail during the same bootstrap.
        let note = libraryLockMessage == nil ? unreadableSideFileNote(url) : .empty
        alert = (alert.map { $0 + .literal("\n\n") } ?? .empty) + message + note
    }

    private func unreadableSideFileNote(_ url: URL) -> StudioMessage {
        // One copy is enough while the same unreadable file stays in place.
        let folder = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + ".damaged-"
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        let existing = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .first { name in
                let path = folder.appendingPathComponent(name).path
                return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber) == size
                    && FileManager.default.contentsEqual(atPath: path, andPath: url.path)
            }
        guard let name = existing ?? preserveDamagedSideFile(url)?.lastPathComponent else {
            let reason = StudioMessage("studio.damagedFile", "“%@”无法完整读取，也未能保存副本。本次对该文件的修改不会保存。", url.lastPathComponent)
            protectedSideFiles[url] = reason
            return .literal("\n") + reason
        }
        return StudioMessage("studio.preserved", "\n原文件已另存为“%@”，之后的保存不会覆盖它。", name)
    }

    /// Copies (never moves) the unreadable catalog beside itself.
    private func preserveUnreadableLibrary() -> URL? {
        let url = storage.library
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let destination = url.deletingLastPathComponent()
            .appendingPathComponent("library.unreadable-\(formatter.string(from: .now)).json")
        do {
            guard libraryWriter.canWrite() else { return nil }
            try platform.preserveCopy(of: url, at: destination)
            return destination
        } catch {
            return nil
        }
    }

    /// Coalesces bursts of edits (slider drags, batch updates) into a single
    /// atomic write instead of re-encoding the whole catalog on every tick.
    func saveLibrary() {
        hasUnwrittenLibraryChanges = true
        lastLibraryChange = .now
        guard pendingSaveTask == nil else { return }
        // Continuous edits move the idle deadline, never the checkpoint.
        let checkpoint = lastLibraryChange + .seconds(2)
        pendingSaveTask = Task { [weak self] in
            while !Task.isCancelled, let lastChange = self?.lastLibraryChange {
                let deadline = min(lastChange + .milliseconds(450), checkpoint)
                if ContinuousClock.now >= deadline {
                    self?.retrySideFiles()
                    self?.writeLibrary(synchronously: false)
                    return
                }
                PreviewTrace.record("save sleep \(ContinuousClock.now.duration(to: deadline))")
                try? await Task.sleep(until: deadline, clock: .continuous)
                PreviewTrace.record("save wake cancelled=\(Task.isCancelled)")
            }
        }
    }

    /// Try every file, even when one of them still cannot be written.
    @discardableResult
    func flushPendingSave() -> Bool {
        if placeTask != nil { rememberPlace() }
        retrySideFiles()
        if hasUnwrittenExportChanges { saveExportQueue() }
        if pendingSaveTask != nil || hasUnwrittenLibraryChanges {
            writeLibrary()
        } else {
            // A startup backup can still be running in an unedited library.
            let result = libraryWriter.settle()
            if case .failure = result { finishLibrarySave(result) }
        }
        return unwrittenSideFiles.isEmpty && !hasUnwrittenExportChanges
            && (!hasUnwrittenLibraryChanges || isLibraryWriteProtected)
    }

    /// Commit the complete proposal before installing the undo step or
    /// announcing success. A failed attempt leaves every existing edit and
    /// its pending save in place. No suspension between the two publications.
    internal func commitImport(_ proposal: [FilmRoll], request: SourceFileRevision? = nil) -> Bool {
        guard !isLibraryWriteProtected, libraryWriter.canWrite() else { return false }
        librarySaveGeneration += 1
        let snapshot = LibraryWriter.Snapshot(generation: librarySaveGeneration, rolls: proposal,
            allowsBackup: didReadLibraryIntact, lookNames: backupLookNames, importRevision: request)
        switch libraryWriter.writeAndWait(snapshot) {
        case .success:
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
            finishLibrarySave(.success(()))
            return true
        case .failure(let error):
            alert = StudioMessage("studio.saveLibrary", "图库保存失败：%@", error.localizedDescription)
            return false
        }
    }

    private func writeLibrary(synchronously: Bool = true) {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        hasUnwrittenLibraryChanges = true
        guard libraryWriter.canWrite(), !isLibraryWriteProtected else {
            hasUnsavedReadOnlyChanges = true
            return
        }

        librarySaveGeneration += 1
        let snapshot = LibraryWriter.Snapshot(
            generation: librarySaveGeneration, rolls: rolls, allowsBackup: didReadLibraryIntact, lookNames: backupLookNames
        )
        if synchronously {
            finishLibrarySave(libraryWriter.writeAndWait(snapshot))
        } else {
            let generation = snapshot.generation
            libraryWriter.submit(snapshot) { [weak self] result in
                guard let self, generation == librarySaveGeneration else { return }
                finishLibrarySave(result)
            }
        }
    }

    private func finishLibrarySave(_ result: Result<Void, Error>) {
        switch result {
        case .success:
            // A new debounce may already be collecting edits to the next snapshot.
            hasUnwrittenLibraryChanges = pendingSaveTask != nil
            if !hasUnwrittenLibraryChanges { libraryWriteFailed = false }
        case .failure(let error):
            hasUnwrittenLibraryChanges = true
            guard libraryWriter.canWrite() else {
                hasUnsavedReadOnlyChanges = true
                return
            }
            libraryWriteFailed = true
            alert = StudioMessage("studio.saveLibrary", "图库保存失败：%@", error.localizedDescription)
        }
    }
}

private enum ColorLookStoreError: StudioMessageError {
    case unsupportedSchema(Int)

    var errorDescription: String? { notice.text }

    var notice: StudioMessage {
        switch self {
        case let .unsupportedSchema(version):
            StudioMessage("studio.lutVersion", "LUT 目录版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }
}

// MARK: - Recovering from an unreadable library

package extension LibraryStore {
    /// Loads the backup after keeping a copy of the unreadable file.
    func restoreLibraryFromBackup() {
        guard canRecoverLibrary, let backup = decodableBackup() else { return }
        guard preserveUnreadableLibrary() != nil else {
            alert = StudioMessage("studio.noRecovery", "无法保留原图库文件的副本，已取消恢复以免覆盖它。")
            return
        }
        libraryLoadFailure = nil
        libraryRecoveryInfo = nil
        hasUnsavedReadOnlyChanges = false
        rolls = backup.rolls
        checkSources()
        writeLibrary()
        undoManager?.removeAllActions()
        clearEditHistory()
        clearEditHistory()
        Task { [weak self] in
            guard let self, let first = activeRolls.first?.id else { return }
            await selectRoll(first)
            statusNotice = StudioMessage("studio.recovered", "已从 %@ 的备份恢复图库", backup.date.formatted(date: .abbreviated, time: .shortened))
            let rowFix = await remeasureSamplesAfterFlatFieldRowFix()
            if backup.upgradedFlatFieldRows { announceFlatFieldRowFix(rowFix) }
        }
    }

    /// Starts an empty catalog after keeping a copy of the unreadable file.
    func startNewLibraryAfterLoadFailure() {
        guard canRecoverLibrary else { return }
        guard let preserved = preserveUnreadableLibrary() else {
            alert = StudioMessage("studio.stayReadOnly", "无法保留原图库文件的副本，图库保持只读以免覆盖它。")
            return
        }
        libraryLoadFailure = nil
        libraryRecoveryInfo = nil
        hasUnsavedReadOnlyChanges = false
        // Persist now (including anything imported while read-only) so the
        // unreadable file is replaced and the alert does not return.
        writeLibrary()
        statusNotice = StudioMessage("studio.started", "已开始新的图库，原文件保留为“%@”", preserved.lastPathComponent)
    }

    /// Leaves the unreadable file untouched; edits this session are not saved.
    func keepLibraryReadOnly() {
        libraryLoadFailure = nil
        statusNotice = StudioMessage("studio.readonly", "图库只读：本次修改不会保存，原文件保持不变")
    }

    /// Reopens the recovery choices from the read-only banner or File menu.
    func presentLibraryRecovery() {
        guard canRecoverLibrary else { return }
        libraryLoadFailure = libraryRecoveryInfo
    }
}

/// Where a library store keeps its catalog and side files. Each path can be
/// overridden through the environment (QA and diagnostics); side files
/// otherwise sit next to the catalog in Application Support.
package struct LibraryStorageLocations {
    package let library: URL
    package let developmentPresets: URL
    package let filmStripTemplates: URL
    package let colorLooks: URL
    package let scanRigs: URL
    package let smartAlbums: URL
    package let photoAlbums: URL
    package let exportQueue: URL
    package let exportDestination: URL?

    package init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        func override(_ key: String) -> URL? {
            guard let value = environment[key],
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return URL(fileURLWithPath: value).standardizedFileURL
        }
        library = override("JNL_LIBRARY_PATH")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("JiGuang Negative Lab", isDirectory: true)
                .appendingPathComponent("library.json")
        let folder = library.deletingLastPathComponent()
        developmentPresets = override("JNL_PRESETS_PATH") ?? folder.appendingPathComponent("presets.json")
        filmStripTemplates = override("JNL_FILM_STRIP_TEMPLATES_PATH")
            ?? folder.appendingPathComponent("film-strip-templates.json")
        colorLooks = override("JNL_COLOR_LOOKS_PATH") ?? folder.appendingPathComponent("color-looks.json")
        scanRigs = override("JNL_SCAN_RIGS_PATH") ?? folder.appendingPathComponent("scan-rigs.json")
        smartAlbums = override("JNL_SMART_ALBUMS_PATH") ?? folder.appendingPathComponent("smart-albums.json")
        photoAlbums = override("JNL_PHOTO_ALBUMS_PATH") ?? folder.appendingPathComponent("photo-albums.json")
        exportDestination = override("JNL_EXPORT_DESTINATION_PATH")
        exportQueue = override("JNL_EXPORT_QUEUE_PATH") ?? folder.appendingPathComponent("export-queue.json")
    }
}

/// Why the catalog could not be opened, and whether a backup can restore it.
package struct LibraryLoadFailure: Equatable {
    package var message: String
    package var backupDate: Date?
}
