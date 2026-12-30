import Foundation
import JNLCore

/// A draft lives only in the print panel. Its order and its undo step never
/// move photos in the roll or add an edit to the library's history.
package struct FrameSequenceSession: Equatable, Sendable {
    package let token = UUID()
    package fileprivate(set) var order: [UUID]
    package fileprivate(set) var settings = FrameSequenceSettings()
    package fileprivate(set) var prepared = 0
    package fileprivate(set) var failure: StudioMessage?
    package fileprivate(set) var revision = 0
    fileprivate var frames: [UUID: SequenceSource] = [:]
    fileprivate var gesture: UUID?
    fileprivate var previousOrder: [UUID]?
    fileprivate var previousSettings: FrameSequenceSettings?

    package var preparing: Bool { failure == nil && prepared < order.count }
    package var canUndo: Bool { previousOrder != nil }
    fileprivate var snapshot: SequenceSnapshot {
        SequenceSnapshot(sources: order.compactMap { frames[$0] }, settings: settings)
    }
    package var layout: FrameSequenceLayout? { preparing ? nil : snapshot.layout }
    package var problem: StudioMessage? {
        failure ?? (!preparing && layout == nil ? SequenceFailure.tooLarge.notice : nil)
    }

    fileprivate mutating func change(order: [UUID], settings: FrameSequenceSettings, group: UUID? = nil) {
        guard !preparing, settings.valid, order != self.order || settings != self.settings else { return }
        if group == nil || group != gesture {
            previousOrder = self.order
            previousSettings = self.settings
        }
        gesture = group
        self.order = order
        self.settings = settings
        revision += 1
    }
}

package extension LibraryStore {
    var sequenceBlock: StudioMessage? {
        guard FrameSequenceSettings.counts.contains(selectedAssetCount) else {
            return StudioMessage("sequence.count", "请选择 2 至 6 张照片。")
        }
        let photos = selectedAssets
        guard selectedSection != .trash, !isBatchRunning,
              photos.allSatisfy({ $0.trashedAt == nil && $0.isDeveloped && !isSourceMissing($0) }) else {
            return SequenceFailure.unavailable.notice
        }
        if let session = photoPrint, session.sequence == nil, session.assetIDs != photos.map(\.id) {
            return SequenceFailure.changed.notice
        }
        return nil
    }

    /// Check every header and file before the first expensive decode. Keep
    /// only the display copies and the small snapshot needed by the queue.
    @discardableResult
    func beginFrameSequence() -> Task<Void, Never>? {
        guard photoPrint?.isPrinting != true, photoPrint?.sequence == nil else { return nil }
        if let block = sequenceBlock { statusNotice = block; return nil }
        finishSpatialEditing(silent: true)
        let photos = selectedAssets
        let draft = FrameSequenceSession(order: photos.map(\.id))
        photoPrintPicture = nil
        sequencePictures.removeAll()
        photoPrint = PhotoPrintSession(assetIDs: draft.order, offline: [], undeveloped: [], sequence: draft)
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if photoPrint?.sequence?.token == draft.token { photoPrintTask = nil } }
            var phase = "inputs"
            do {
                let engine = exportPipeline
                let inputs = photos.map { asset in
                    SequenceInput(asset: asset, look: self.colorLook(for: asset), flat: self.flatFieldProfile(for: asset),
                                  reference: self.renderedRollDensityReference(for: asset), edge: self.filmEdge(around: asset))
                }
                var headers = [SequenceInput.Header]()
                for (index, input) in inputs.enumerated() {
                    phase = "header[\(index)]"
                    guard !platform.isShortOfMemory else { throw SequenceFailure.tooLarge }
                    headers.append(try await input.header(engine))
                }
                for (index, (input, header)) in zip(inputs, headers).enumerated() {
                    try Task.checkCancellation()
                    guard header.revision == SourceFileRevision(input.asset.url) else { throw SequenceFailure.changed }
                    phase = "thumbnail[\(index)]"
                    let tile = try await engine.mounting(input.edge) {
                        try await engine.thumbnailFrame(for: input.asset, colorLook: input.look, flatFieldProfile: input.flat,
                            rollDensityReference: input.reference, maxDimension: 1024)
                    }
                    if let step = tile.missingStep { throw ImagePipelineError.missingRenderStep(step) }
                    guard max(tile.image.width, tile.image.height) <= FrameSequenceSettings.previewEdge else {
                        throw SequenceFailure.tooLarge
                    }
                    phase = "raster[\(index)]"
                    let raster = try await Task.detached(priority: .userInitiated) { try engine.raster(tile.image) }.value
                    try Task.checkCancellation()
                    guard photoPrint?.sequence?.token == draft.token, header.revision == SourceFileRevision(input.asset.url)
                    else { throw SequenceFailure.changed }
                    phase = "store[\(index)]"
                    var asset = input.asset
                    asset.snapshots = nil
                    asset.lastExport = nil
                    asset.originalFileInfo = header.info
                    asset.caption = nil
                    asset.title = nil
                    asset.keywords = nil
                    asset.record = nil
                    if let analysis = tile.analysisToSave { asset.filmAnalysis = analysis }
                    let size = StudioGeometry.detailPixelSize(metadata: header.metadata.oriented(for: asset), asset: asset)
                    let full = filmEdgeCanvas(around: asset, picture: size)
                    let frame = SequenceSource(asset: asset, revision: header.revision, lookDate: input.look?.importedAt,
                        flatRevision: input.flat?.effectiveRenderRevision, reference: input.reference, edgeID: input.edge?.identity,
                        size: .init(width: Int(full.width), height: Int(full.height)))
                    sequencePictures[asset.id] = raster
                    // Publish the preparation count with the complete value-type
                    // session so every host can observe the progress transition.
                    guard var session = photoPrint, var sequence = session.sequence,
                          sequence.token == draft.token else { throw SequenceFailure.changed }
                    sequence.frames[asset.id] = frame
                    sequence.prepared += 1
                    session.sequence = sequence
                    photoPrint = session
                }
                // Start large sets at a safe, explicit long edge. Full size
                // remains available when a change of direction makes it fit.
                if var session = photoPrint, var sequence = session.sequence, sequence.layout == nil {
                    sequence.settings.longEdge = StudioOptions.longEdges.first
                    session.sequence = sequence
                    photoPrint = session
                }
            } catch {
                guard photoPrint?.sequence?.token == draft.token else { return }
                sequencePictures.removeAll()
                let reason: String = if let failure = error as? SequenceFailure {
                    failure.notice.parts.first?.key ?? "sequence.failure"
                } else if let message = error as? StudioMessageError {
                    message.notice.parts.first?.key ?? String(describing: type(of: error))
                } else if error is CancellationError {
                    "cancelled"
                } else {
                    String(describing: type(of: error))
                }
                if ProcessInfo.processInfo.environment["JNL_E2E"] == "1" {
                    FileHandle.standardError.write(Data("sequence preparation failure phase=\(phase) reason=\(reason)\n".utf8))
                }
                PreviewTrace.record("sequence preparation failure phase=\(phase) reason=\(reason)")
                if Task.isCancelled { endPhotoPrint() }
                else { photoPrint?.sequence?.failure = .failure(error) }
            }
        }
        photoPrintTask = task
        return task
    }

    func moveSequenceFrame(_ id: UUID, earlier: Bool) {
        guard let draft = photoPrint?.sequence, photoPrint?.printed == nil,
              let from = draft.order.firstIndex(of: id) else { return }
        let to = from + (earlier ? -1 : 1)
        guard draft.order.indices.contains(to) else { return }
        var order = draft.order
        order.swapAt(from, to)
        photoPrint?.sequence?.change(order: order, settings: draft.settings)
    }

    func changeSequence(_ settings: FrameSequenceSettings, group: UUID? = nil) {
        guard let draft = photoPrint?.sequence, photoPrint?.printed == nil else { return }
        photoPrint?.sequence?.change(order: draft.order, settings: settings, group: group)
    }

    func undoSequenceChange() {
        guard var draft = photoPrint?.sequence, photoPrint?.printed == nil,
              let order = draft.previousOrder, let settings = draft.previousSettings else { return }
        draft.order = order
        draft.settings = settings
        draft.gesture = nil
        draft.previousOrder = nil
        draft.previousSettings = nil
        draft.revision += 1
        photoPrint?.sequence = draft
    }

    func sequencePreview(token: UUID, revision: Int, maxDimension: Int) async throws -> StudioImage {
        // Rapid slider updates keep just one running canvas and the latest request.
        guard !Task.isCancelled, await sequencePreviewLane.enter() else { throw CancellationError() }
        defer { sequencePreviewLane.leave() }
        try Task.checkCancellation()
        guard let draft = photoPrint?.sequence, draft.token == token, draft.revision == revision,
              !draft.preparing, draft.failure == nil, maxDimension > 0 else { throw CancellationError() }
        let edge = min(FrameSequenceSettings.previewEdge, maxDimension)
        let pictures = draft.order.compactMap { sequencePictures[$0] }
        guard pictures.count == draft.order.count,
              let layout = FrameSequenceLayout(draft.snapshot.sources.map(\.size), settings: draft.settings, limit: edge)
        else { throw SequenceFailure.tooLarge }
        let engine = pipeline
        let task = Task.detached(priority: .userInitiated) {
            var picture = PrintRaster(width: layout.width, height: layout.height, color: draft.settings.background.paper)
            for (frame, cell) in zip(pictures, layout.cells) {
                try Task.checkCancellation()
                picture.draw(frame.scaled(to: cell.width, cell.height), x: cell.x, y: cell.y)
            }
            try Task.checkCancellation()
            return try engine.image(picture)
        }
        let image = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard photoPrint?.sequence?.token == token, photoPrint?.sequence?.revision == revision else { throw CancellationError() }
        return image
    }

    internal func sequenceOutput(_ snapshot: SequenceSnapshot) throws -> FrameSequenceOutput {
        guard snapshot.layout != nil, !platform.isShortOfMemory else { throw SequenceFailure.tooLarge }
        guard let engine = exportPipeline as? any SequenceEngine else { throw ImagePipelineError.renderFailed }
        let inputs = try snapshot.sources.map { frame in
            let asset = frame.asset
            let look = colorLook(for: asset), flat = flatFieldProfile(for: asset), edge = filmEdge(around: asset)
            guard asset.isDeveloped, let current = self.asset(withID: asset.id), current.trashedAt == nil,
                  current.url == asset.url, frame.lookDate == look?.importedAt,
                  frame.flatRevision == flat?.effectiveRenderRevision, frame.edgeID == edge?.identity
            else { throw SequenceFailure.changed }
            if let info = asset.originalFileInfo,
               !FrameSequenceSettings.accepts(width: info.width, height: info.height, budget: engine.largestScan) {
                throw SequenceFailure.tooLarge
            }
            return SequenceInput(asset: asset, look: look, flat: flat, reference: frame.reference, edge: edge)
        }
        let output = FrameSequenceOutput(engine: engine, snapshot: snapshot, inputs: inputs)
        try output.validate()
        return output
    }

    /// The driver receives one finished picture in sRGB. Fit the whole strip
    /// even if Fill was used for a previous individual print.
    @discardableResult
    func printSequence(margin: Double) -> Task<Void, Never>? {
        guard let session = photoPrint, !session.isPrinting, let draft = session.sequence,
              !draft.preparing, draft.problem == nil else { return nil }
        let output: FrameSequenceOutput
        do { output = try sequenceOutput(draft.snapshot) }
        catch { alert = .failure(error); return nil }
        guard let printer = choosePrinter(pages: 1) else { return nil }
        guard photoPrint == session else { printer.cancel(); return nil }
        photoPrint?.printed = 0
        let settings = PhotoPrintSettings(fit: .paper, margin: margin).normalized
        let task = Task { [weak self] in
            guard let self else { return printer.cancel() }
            let start = uptime()
            do {
                let page = try await output.page(paper: printer.paper, settings: settings) { [weak self] count in
                    if self?.photoPrint?.sequence?.token == draft.token { self?.photoPrint?.printed = count }
                }
                try Task.checkCancellation()
                try await printer.print(page.0, in: page.1)
                try Task.checkCancellation()
                try await printer.finish()
                statusNotice = StudioMessage("studio.photosPrinted", "已送到打印机：%@ 页", 1)
                finished(since: start, StudioMessage("shell.printed", "%@ 页已送到打印机", 1))
                guard photoPrint?.sequence?.token == draft.token else { return }
                sequencePictures.removeAll()
                photoPrint = nil
            } catch {
                printer.cancel()
                guard photoPrint?.sequence?.token == draft.token else { return }
                photoPrint?.printed = nil
                if error is CancellationError || Task.isCancelled {
                    statusNotice = StudioMessage("studio.printCancelled", "已取消打印")
                } else {
                    alert = StudioMessage("studio.printFailed", "打印已中止：") + .failure(error)
                }
            }
            photoPrintTask = nil
        }
        photoPrintTask = task
        return task
    }

    /// One output, one reserved queue name. Never use a contributor as
    /// the job's identity: it would acquire a false last-export record.
    func exportSequence() {
        guard let session = photoPrint, !session.isPrinting, let draft = session.sequence,
              !draft.preparing, draft.problem == nil, canWriteExportQueue,
              let folder = platform.choose(.exportFolder(exportDestinationFolder)).first?.standardizedFileURL,
              photoPrint == session, canWriteExportQueue, acceptExportFolder(folder) else { return }
        let snapshot = draft.snapshot
        let recipe = snapshot.settings.recipe
        let directory: ExportDirectory
        do {
            _ = try sequenceOutput(snapshot)
            directory = try ExportDirectory(folder)
        } catch {
            alert = (error as? SequenceFailure)?.notice ?? .reviewExportFolder
            return
        }
        let id = UUID()
        let name = "JNL-Sequence"
        let request = ExportRequest(photo: id, folder: folder, baseName: name, pathExtension: recipe.fileExtension)
        var targets = exportTargets(.rename)
        let (destination, _) = targets.place(request)
        do { try directory.check(folder) }
        catch { alert = .exportFolderChanged; return }
        let placeholder = FilmAsset(id: id, url: folder.appendingPathComponent(".jnl-sequence-\(id)"), filename: destination.lastPathComponent)
        var job = ExportJob(asset: placeholder, destinationURL: destination, recipe: recipe)
        job.sequence = snapshot
        job.exportRoot = folder
        job.requestedName = name
        exportDirectories[job.id] = directory
        exportJobs.append(job)
        endPhotoPrint()
        saveExportQueue()
        statusNotice = exportPauseNotice ?? StudioMessage("studio.queued", "已加入导出队列 %@ 张", 1)
        startExportQueueIfNeeded()
    }
}
