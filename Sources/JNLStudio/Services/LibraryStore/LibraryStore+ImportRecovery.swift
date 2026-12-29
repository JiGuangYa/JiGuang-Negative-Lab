import Foundation

enum ImportCheckpoint: Equatable, Sendable {
    case prepared, copied(Int), read(Int), beforePublication, afterPublication
}

extension StudioMessage {
    static var pendingImport: Self {
        .init("import.pending", "请先继续或放弃上次中断的导入。")
    }

    static var importChanged: Self {
        .init("import.changed", "原片或图库已更改。未导入照片，请放弃这次导入后重新选择文件。")
    }
}

extension LibraryStore {
    var requestError: StudioMessage {
        .init("import.record", "无法核对或保存“%@”。请检查空间和权限。若记录损坏，请退出 JNL，保留该文件的副本并将它移开，再重新导入。", storage.importRequest.lastPathComponent)
    }

    /// The catalog remains usable while media are disconnected. Opening a
    /// library does not touch a single path from its recovery record.
    func checkInterruptedImport() async {
        guard !isLibraryWriteProtected, libraryWriter.canWrite(), libraryWriter.ownsImports(),
              FileManager.default.fileExists(atPath: storage.importRequest.path) else { return }
        let library = storage.library
        do {
            guard let file = try await Task.detached(priority: .utility, operation: { [libraryWriter] in
                try ImportFile.load(library, writer: libraryWriter)
            }).value, !isLibraryWriteProtected, libraryWriter.canWrite() else { return }
            let restored = file.request.restoredOnly ?? []
            if asset(withID: file.request.id) != nil || (!restored.isEmpty && restored.allSatisfy({
                guard let photo = asset(withID: $0) else { return false }
                return photo.trashedAt == nil
            })) {
                try file.remove(storage.importRequest, writer: libraryWriter)
                return
            }
            offer(file)
        } catch {
            alert = (alert.map { $0 + .literal("\n\n") } ?? .empty) + requestError
        }
    }

    private func canContinue(_ request: ImportRequest) -> Bool {
        request.base == ImportRequest.signature(rolls) && asset(withID: request.id) == nil
            && (request.target == nil || activeRoll(request.target) != nil)
    }

    private func offer(_ file: ImportFile) {
        let request = file.request
        offeredImportRevision = file.revision
        interruptedImport = InterruptedImport(
            id: request.id, count: request.card?.items.count ?? request.items.count, first: request.items[0].url.lastPathComponent,
            destination: activeRoll(request.target)?.name ?? request.folder.lastPathComponent,
            separateRolls: request.split, canResume: canContinue(request))
    }

    /// Tied to the particular offer, including its on-disk identity. A second
    /// click or a late bridge response cannot operate on a newer attempt.
    package func resolveImport(_ requestID: UUID, discard: Bool) async {
        guard !isImporting, interruptedImport?.id == requestID, !isLibraryWriteProtected,
              libraryWriter.canWrite(), discard || !refuseDuringBatch("导入") else { return }
        let library = storage.library
        await withImportProgress { [self] id in
            do {
                guard let file = try await Task.detached(priority: .userInitiated, operation: { [libraryWriter] in
                    try ImportFile.load(library, writer: libraryWriter)
                }).value, file.request.id == requestID, file.revision == offeredImportRevision,
                      file.owns(storage.importRequest, writer: libraryWriter), !isLibraryWriteProtected
                else { throw ImportRequest.Failure.record }
                interruptedImport = nil
                offeredImportRevision = nil
                activeImportFile = file
                if discard {
                    statusNotice = .init("import.discarded", "已放弃导入，原片和已核对的副本均已保留。")
                    return
                }
                guard canContinue(file.request) else {
                    keepImportRequest = true
                    alert = .importChanged
                    return
                }
                await runImport([], into: file.request.target, id: id)
            } catch {
                interruptedImport = nil
                offeredImportRevision = nil
                await checkInterruptedImport()
                alert = requestError
            }
        }
    }

    func beginImport(_ urls: [URL], into target: UUID?) async throws -> ImportFiles {
        if let request = activeImportFile?.request {
            keepImportRequest = true
            try await checkOriginals(request)
            if hasUnwrittenLibraryChanges, !commitImport(rolls) { throw ImportRequest.Failure.record }
            keepImportRequest = false
            return ImportFiles(files: request.items.map(\.url),
                               offline: Set(request.items.filter { $0.revision == nil }.map(\.url)))
        }
        let found = await Self.filesForImport(urls)
        guard found.failure == nil, !found.files.isEmpty, !Task.isCancelled, !isLibraryWriteProtected else { return found }
        guard libraryWriter.canWrite() else { throw ImportRequest.Failure.record }
        guard libraryWriter.ownsImports() else { return found }
        // Preserve a pending change to the target or other rolls, independently
        // of whether the import ever makes it to the catalog.
        if hasUnwrittenLibraryChanges {
            guard commitImport(rolls) else { throw ImportRequest.Failure.record }
        }
        let library = storage.library, initial = urls[0]
        let folder = initial.hasDirectoryPath ? initial : initial.deletingLastPathComponent()
        let snapshot = rolls
        let work = Task.detached(priority: .userInitiated) {
            try ImportRequest(id: UUID(), owner: library, lock: OriginalIdentity(library.appendingPathExtension("lock")),
                base: ImportRequest.signature(snapshot), target: target, folder: folder,
                items: ImportRequest.Item.capture(found.files, offline: found.offline))
        }
        let request = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        activeImportFile = ImportFile(request: request)
        try await checkpoint()
        return found
    }

    func checkOriginals(_ request: ImportRequest) async throws {
        let work = Task.detached(priority: .userInitiated) { try request.checkFiles() }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func checkpoint() async throws {
        guard let file = activeImportFile else { return }
        guard !isLibraryWriteProtected, libraryWriter.canWrite() else { throw ImportRequest.Failure.record }
        let url = storage.importRequest
        let work = Task.detached(priority: .userInitiated) { [libraryWriter] in try file.save(url, writer: libraryWriter) }
        activeImportFile?.revision = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
    }

    /// Test seam at real disk boundaries. Leave exactly the durable state of
    /// an abrupt exit, distinct from the user's explicit cancellation path.
    func interrupted(at point: ImportCheckpoint) -> Bool {
        guard stopImportAt?(point) == true else { return false }
        activeImportFile = nil
        return true
    }

    func readCheckedImport(_ files: [URL]) async throws -> [FilmAsset] {
        guard let request = activeImportFile?.request else { return await readImport(files) }
        importState = ImportProgress(total: files.count, filename: files.first?.lastPathComponent ?? "")
        let indices = Dictionary(request.items.indices.map { (request.items[$0].url, $0) },
                                 uniquingKeysWith: { first, _ in first })
        var assets: [FilmAsset] = []
        // Bound checkpoint I/O even for a very large folder. Re-reading a few
        // uncheckpointed headers on restart is safe.
        let stride = max(32, files.count / 16)
        for (index, url) in files.enumerated() {
            try Task.checkCancellation()
            let item = indices[url]
            let metadata: ImageMetadata
            if let item, let header = request.items[item].header {
                metadata = header.metadata
            } else {
                metadata = try await pipeline.checkedHeader(url, revision: item.flatMap { request.items[$0].revision })
                if let item, request.items[item].revision != nil, ImportRequest.Header(metadata).isValid {
                    activeImportFile?.request.items[item].header = ImportRequest.Header(metadata)
                }
            }
            try Task.checkCancellation()
            assets.append(await pipeline.importedAsset(url, tags: metadata, id: index == 0 ? request.id : UUID()))
            importState?.completed = assets.count
            if assets.count < files.count { importState?.filename = files[assets.count].lastPathComponent }
            if assets.count == 1 || assets.count.isMultiple(of: stride) || assets.count == files.count {
                try await checkpoint()
                if interrupted(at: .read(assets.count)) { throw CancellationError() }
            }
        }
        return assets
    }

    func closeImportRequest() {
        defer {
            activeImportFile = nil
            keepImportRequest = false
            suspendImport = false
        }
        guard let file = activeImportFile, file.revision != nil else { return }
        if suspendImport || (keepImportRequest && !Task.isCancelled) {
            if file.owns(storage.importRequest, writer: libraryWriter) {
                offer(file)
            } else { alert = requestError }
            return
        }
        do { try file.remove(storage.importRequest, writer: libraryWriter) }
        catch {
            if file.owns(storage.importRequest, writer: libraryWriter), asset(withID: file.request.id) == nil {
                offer(file)
            }
            alert = requestError
        }
    }

    /// Called only after the last await, before recording any undo or status.
    /// Stage restoration in the same indivisible snapshot as new assets.
    func publishImport(_ proposal: [FilmRoll], restoring: Set<UUID>) -> Bool {
        guard let file = activeImportFile else { return true }
        guard !Task.isCancelled, !isBatchRunning, canContinue(file.request),
              file.owns(storage.importRequest, writer: libraryWriter) else {
            alert = .importChanged
            return false
        }
        var next = proposal
        if !restoring.isEmpty {
            for i in next.indices {
                for j in next[i].assets.indices where restoring.contains(next[i].assets[j].id) {
                    next[i].assets[j].trashedAt = nil
                }
                if next[i].removedAt != nil, next[i].assets.contains(where: { $0.trashedAt == nil }) {
                    next[i].removedAt = nil
                }
            }
        }
        if interrupted(at: .beforePublication) { return false }
        guard commitImport(next, request: file.revision) else {
            keepImportRequest = true
            return false
        }
        return !interrupted(at: .afterPublication)
    }
}

private extension StudioSourceReader {
    /// Cache only tags read from the file named in the request. A replaced
    /// file must not donate its capture date or orientation to another frame.
    func checkedHeader(_ url: URL, revision: SourceFileRevision?) async throws -> ImageMetadata {
        if let revision, SourceFileRevision(url) != revision { throw ImportRequest.Failure.source(url) }
        let tags = await metadata(for: url)
        try Task.checkCancellation()
        if let revision, SourceFileRevision(url) != revision { throw ImportRequest.Failure.source(url) }
        return tags
    }
}
