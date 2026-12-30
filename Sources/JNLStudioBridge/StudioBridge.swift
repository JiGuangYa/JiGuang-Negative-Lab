import Foundation
import Observation
import JNLCore
import JNLStudio
import JNLRender

private struct Request: Decodable {
    let v: Int
    let id: String
    let kind: String
    let method: String
}

struct Arguments<T: Decodable>: Decodable {
    let params: T
}

private struct Response<T: Encodable>: Encodable {
    let v = bridgeVersion
    let kind = "response"
    let id: String
    let ok = true
    let result: T
}

private struct Failure: Encodable {
    let v = bridgeVersion
    let kind = "response"
    let id: String
    let ok = false
    let error: StudioError
}

private struct Message<T: Encodable>: Encodable {
    let v = bridgeVersion
    let kind = "event"
    let event: Event
    let payload: T
}

@MainActor
package final class StudioBridge {
    package let store: LibraryStore
    package let platform: WebPlatform
    let history = StudioUndoHistory()
    let hello: Hello
    var revision = 0
    var fingerprints = [UUID: (ThumbnailRenderFingerprint, Int)]()
    var filmEdgeOutline: (mount: FilmEdgeMount, state: FilmEdgeMountState)?
    private var nextRenderRevision = 0
    var exposureHints: (language: String?, revision: Int, values: [String: String]?)?

    func renderRevision(for asset: FilmAsset) -> Int {
        let fingerprint = store.thumbnailFingerprint(for: asset)
        if let (previous, revision) = fingerprints[asset.id], previous == fingerprint { return revision }
        nextRenderRevision += 1
        fingerprints[asset.id] = (fingerprint, nextRenderRevision)
        return nextRenderRevision
    }

    var stripRevision = 0
    var splitState: FilmStripSplitState?
    var update: UpdateStatus = .idle
    let updater: UpdateController?
    private let installOnQuit: @MainActor () -> Void
    var updateFailure: String?
    private let post: (Data) -> Void
    private let sendPixels: (PixelRequest, RenderedPixels) throws -> Void
    private var frames: [String: (UUID, Int, Task<Void, Never>)] = [:]
    private var newest: [String: Int] = [:]
    private var pendingState: Task<Void, Never>?
    var cropDrag: (group: UUID, drag: CropDrag)?
    var commandTurn: (ticket: UUID, task: Task<Task<Void, any Error>, Never>)?
    var stateDebounce: Duration = .milliseconds(17)
    private var subscribed = false
    private var startupProgress: StartupProgress?
    private var lastState: StudioState?
    /// Which panels the web UI has last seen open.
    private var shownPanels: [Bool] = []
    private var previousBatch = BatchOperationState.idle
    private var lastStatus: StudioMessage?
    private var lastAnswer = 0
    private var generation = 0
    private let encoder = JSONEncoder()

    package init(platform: WebPlatform, version: String, runtime: String = "", sharedBuffers: Bool = false,
                 updater: UpdateController? = nil,
                 installOnQuit: @escaping @MainActor (UpdateController) -> Void = { $0.installReadyUpdateOnQuit() },
                 makeEngine: () -> any StudioImageEngine, post: @escaping (Data) -> Void,
                 pixels: @escaping (PixelRequest, RenderedPixels) throws -> Void) {
        self.updater = updater
        // A platform installer may normally relaunch the app. Only the
        // explicit restart command should do that after an upgrade.
        self.installOnQuit = { if let updater { installOnQuit(updater) } }
        self.platform = platform
        self.post = post
        sendPixels = pixels
        let parts = version.split(separator: ".")
        hello = .init(version: parts.prefix(3).joined(separator: "."),
                      build: parts.count > 3 ? Int(parts.last!) ?? 0 : 0, bridgeVersion: bridgeVersion,
                      webView2: runtime, capabilities: .init(studio: true, sharedBuffers: sharedBuffers, pixelURL: !runtime.isEmpty))
        store = LibraryStore(platform: platform, makeEngine: makeEngine)
        updater?.isBusy = { [weak store] in store?.blocksUpdateRestart ?? true }
        updater?.onProgress = { [weak self] in
            if let self, subscribed, let progress = $0 { emit(.update, progress) }
        }
        store.onStartupProgress = { [weak self] progress in
            self?.startupProgress = progress
            self?.emit(.startup, progress)
        }
        store.onImportProgress = { [weak self] in
            if let self, subscribed { emit(.importing, Importing(progress: $0)) }
        }
        store.undoManager = history
        store.thumbnailsOnDemand = true
        store.previewDebounce = .milliseconds(65)
        store.showHistogram = platform.defaults.object(forKey: "JNLShowHistogram") as? Bool ?? true
        if let folder = store.storage.exportDestination { store.exportDestinationFolder = folder }
        encoder.outputFormatting = [.sortedKeys]
        platform.present = { [weak self] in self?.emit(.prompt, $0) }
        platform.report = { [weak self] in self?.emit(.error, Self.failure($0)) }
        // A shortcut or reconnect can reopen the display within one update.
        // Queue the closed state before the host destroys the photo window.
        platform.willCloseSecondDisplay = { [weak self] in
            guard let self, subscribed, lastState?.secondDisplay.isOpen == true else { return }
            publish()
        }
    }

    /// The window is in front again after a click on the notification.
    package func noticeOpened() {
        platform.noticeOpened()
        let queue = store.isShowingExportQueue
        store.isShowingExportQueue = false
        if subscribed { emit(.opened, Opened(queue: queue)) }
        invalidate()
    }

    package func disconnect() {
        generation &+= 1
        store.cancelExportSettings()
        store.cancelExportProof()
        subscribed = false
        lastState = nil
        pendingState?.cancel()
        pendingState = nil
        for (_, _, task) in frames.values { task.cancel() }
        frames.removeAll()
        newest.removeAll()
        store.interruptImport()
        store.closeCopyCheck()
        platform.cancelPrompts()
    }

    private static func failure(_ error: Error) -> StudioError {
        if let known = error as? StudioError { return known }
        if let failure = error as? StudioMessageError { return .localized("studio_error", failure.notice) }
        if case StudioUpdateError.installFailed(let detail) = error {
            return .init(code: "update.installFailed", message: detail)
        }
        if error is DecodingError { return .init(code: "invalid_params", message: String(describing: error)) }
        if error is CancellationError { return .init(code: "cancelled", message: "Superseded request.") }
        if error is RenderError { return .init(code: "render_failed", message: String(describing: error)) }
        return .init(code: "studio_error", message: error.localizedDescription)
    }

    private func transmit(_ object: some Encodable) {
        do { post(try encoder.encode(object)) }
        catch {
            // Events do not have an RPC id. Report encoding failures separately.
            let data = Data(#"{"v":1,"kind":"event","event":"studio.error","payload":{"code":"encode","message":"Invalid Studio response."}}"#.utf8)
            post(data)
        }
    }

    private func emit(_ event: Event, _ value: some Encodable) {
        PreviewTrace.record("event \(event) state=\(revision) render=\(nextRenderRevision)")
        transmit(Message(event: event, payload: value))
    }

    private var openPanels: [Bool] {
        let s = store
        return [s.isShowingExportSetup, s.contactSheet != nil, s.photoPrint != nil, s.recipe != nil, s.printMap != nil, s.frameLog != nil, s.webAlbum != nil,
                s.copyCheck != nil, s.lightCheck != nil, s.fixedDust != nil, s.whiteSource != nil, s.retakes != nil, s.scanRigPanel != nil,
                s.level != nil, s.match != nil, s.tetherDraft != nil, s.releaseNotes != nil, s.renameDraft != nil, s.moveDraft != nil,
                s.stockDraft != nil, s.rollHistory != nil, s.newPhotosDraft != nil, s.threeLightDraft != nil, s.exposureBracketDraft != nil, s.yearbook != nil,
                s.albumDraft != nil, s.consistency != nil, s.lightbox != nil, s.isShowingBatchFailures]
    }

    /// The web UI opens a panel when its value appears. One that was closed
    /// has to be seen closed before the next command can open it again: a busy
    /// engine takes both at once and would publish only the last state.
    private func publishClosedPanels() {
        if zip(shownPanels, openPanels).contains(where: { $0 && !$1 }) { publish() }
    }

    private func trackedSnapshot() -> StudioState {
        revision += 1
        shownPanels = openPanels
        return withObservationTracking {
            _ = store.statusNotice
            _ = store.answerCount
            _ = store.showingError
            _ = store.isAnalyzingFilmStrip
            return snapshot()
        } onChange: { [weak self] in
            Task { @MainActor in self?.invalidate() }
        }
    }

    static let layoutKey = "JNLWindowsLayout"

    func invalidate() {
        guard subscribed, pendingState == nil else { return }
        pendingState = Task { [weak self, stateDebounce] in
            PreviewTrace.record("state sleep \(stateDebounce)")
            try? await Task.sleep(for: stateDebounce)
            PreviewTrace.record("state wake cancelled=\(Task.isCancelled)")
            guard let self, !Task.isCancelled else { return }
            pendingState = nil
            publish()
        }
    }

    package func publish() {
        let error = store.alert
        store.showingError = nil
        let state = trackedSnapshot()
        if previousBatch != store.batchState {
            previousBatch = store.batchState
            emit(.progress, Progress(revision: state.revision, batch: state.batch))
        }
        if let lastState, let delta = state.delta(from: lastState) {
            emit(.delta, delta)
        } else {
            emit(.state, state)
        }
        lastState = state
        if let error { emit(.error, StudioError.localized("studio_error", error)) }
        let status = store.statusNotice
        // Doing the same twice deserves an answer twice.
        if !status.parts.isEmpty, status != lastStatus || store.answerCount != lastAnswer {
            lastStatus = status
            lastAnswer = store.answerCount
            emit(.notice, Notice(message: status.parts, action: store.exportNotice.flatMap { NoticeAction(rawValue: $0.rawValue) }))
        }
    }

    /// Always schedule input on the Studio executor. Never hold a transport
    /// lock across an await: respond, cancel and native close can arrive while
    /// another request is waiting for a sheet or a raster.
    package func receive(_ data: Data) async {
        let session = generation
        var id = ""
        do {
            let request = try JSONDecoder().decode(Request.self, from: data)
            id = request.id
            guard let uuid = UUID(uuidString: id), request.kind == "request" else { throw StudioError.invalid }
            guard request.v == bridgeVersion else { throw StudioError(code: "unsupported_version", message: "Expected bridge version 1.") }
            guard let method = Method(rawValue: request.method) else {
                throw StudioError(code: "method_not_found", message: "Unknown Studio method.")
            }
            PreviewTrace.record("receive \(method.rawValue) \(id.prefix(8))")
            func params<T: Decodable>(_ type: T.Type) throws -> T {
                try JSONDecoder().decode(Arguments<T>.self, from: data).params
            }
            func reply<T: Encodable>(_ value: T) throws {
                if session == generation { post(try encoder.encode(Response(id: id, result: value))) }
            }
            switch method {
            case .photoMenu:
                let target = try params(PhotoTarget.self)
                guard subscribed else { throw StudioError.invalid }
                guard let source = photoSource(target.id) else { return try reply(PhotoMenu(commands: [])) }
                return try reply(PhotoMenu(commands: store.commands.filter {
                    store.canPerform($0, source: source)
                }.map(\.id)))
            case .palette:
                let query = try params(PaletteQuery.self)
                guard subscribed, query.text.count <= 200 else { throw StudioError.invalid }
                return try reply(PaletteResults(places: store.palettePlaces(matching: query.text), recentCommands: store.recentCommands))
            case .curveTarget:
                let p = try params(CurvePress.self)
                guard subscribed, p.id == store.selectedAssetID,
                      let target = await store.curveTarget(at: .init(x: p.x, y: p.y), channel: p.channel)
                else { throw StudioError.invalid }
                return try reply(target)
            case .measure:
                let point = try params(CanvasPoint.self)
                guard subscribed else { throw StudioError.invalid }
                return try reply(Measurement(reading: store.densityReading(at: .init(x: point.x, y: point.y))))
            case .hello: return try reply(hello)
            case .state:
                if let startupProgress { emit(.startup, startupProgress) }
                await store.startup?.value
                startupProgress = nil
                guard session == generation else { return }
                if !subscribed, store.showingError == nil, let message = store.reportedPreviewFailure {
                    // A reloaded page missed the previous connection's alert.
                    store.alert = message
                }
                subscribed = true
                lastStatus = store.statusNotice
                lastAnswer = store.answerCount
                let state = trackedSnapshot()
                try reply(state)
                lastState = state
                if let progress = store.importProgress { emit(.importing, Importing(progress: progress)) }
                if store.showingError != nil { invalidate() }
                return
            case .respond: try platform.respond(params(Answer.self))
            case .close:
                platform.defaults.synchronize()
                if let prompt = store.terminationPrompt() {
                    invalidate()
                    let result = await withCheckedContinuation { continuation in
                        platform.prompt(prompt) { continuation.resume(returning: $0 != nil) }
                    }
                    if result, session == generation { installOnQuit() }
                    return try reply(result)
                }
                installOnQuit()
                return try reply(true)
            case .cancel:
                let target = try params(Cancel.self).id
                PreviewTrace.record("cancel request \(target.uuidString.prefix(8))")
                if let key = frames.first(where: { $0.value.0 == target })?.key { frames.removeValue(forKey: key)?.2.cancel() }
            case .command:
                guard subscribed else { throw StudioError.invalid }
                let name = try params(CommandHeader.self).type
                try await inTurn(waitingForPhoto: name == .crop) { [self] in
                    publishClosedPanels()
                    try await execute(name, data: data)
                }
            case .preview:
                let p = try params(PixelRequest.self)
                PreviewTrace.record("request \(p.purpose) \(p.revision) render=\(p.renderRevision) edge=\(p.maxDimension)")
                guard subscribed, p.revision > (newest[p.purpose] ?? -1), (1...65536).contains(p.maxDimension),
                      (1...120).contains(p.purpose.count) else { throw StudioError.invalid }
                // Reject malformed requests before superseding a valid frame.
                if let r = p.region {
                    guard r.x >= 0, r.y >= 0, r.width > 0, r.height > 0,
                          r.x + r.width <= 1, r.y + r.height <= 1 else { throw StudioError.invalid }
                }
                let reference = p.reference.flatMap(ComparisonReference.init(token:))
                guard p.reference == nil || p.reference == "current" || reference != nil else { throw StudioError.invalid }
                newest[p.purpose] = p.revision
                frames[p.purpose]?.2.cancel()
                let frame = Task { [weak self] in
                    guard let self else { return }
                    defer { if frames[p.purpose]?.0 == uuid { frames[p.purpose] = nil } }
                    do {
                        try Task.checkCancellation()
                        // Draft input follows its edit on the same transport, ahead
                        // of the coalesced state. Bind it to that live revision.
                        guard let asset = store.asset(id: p.assetID) else { throw CancellationError() }
                        if p.purpose == "exportProof" || p.proofToken != nil {
                            guard p.purpose == "exportProof", let token = p.proofToken,
                                  store.exportProof?.token == token, store.exportProof?.info?.assetID == asset.id,
                                  store.exportProofBlock == nil, renderRevision(for: asset) == p.renderRevision,
                                  frames[p.purpose]?.0 == uuid,
                                  let raster = store.exportProofImage?.storage as? RenderedPixels else {
                                throw StudioError.invalid
                            }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        if p.contactSheet != nil || p.photoPrint != nil || p.recipe != nil || p.printMap == true || p.sequenceToken != nil {
                            let page = if let token = p.sequenceToken {
                                try await store.sequencePreview(token: token, revision: p.renderRevision, maxDimension: p.maxDimension)
                            } else if p.printMap == true {
                                try await store.printMapImage(maxDimension: p.maxDimension)
                            } else if let picture = p.recipe {
                                try await store.recipeImage(picture, maxDimension: p.maxDimension)
                            } else if let settings = p.photoPrint {
                                try await store.photoPrintPreview(settings, page: p.page ?? 0, maxDimension: p.maxDimension)
                            } else {
                                try await store.contactSheetPreview(p.contactSheet!, page: p.page ?? 0, maxDimension: p.maxDimension)
                            }
                            try Task.checkCancellation()
                            guard frames[p.purpose]?.0 == uuid, let raster = page.storage as? RenderedPixels
                            else { throw CancellationError() }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        if let values = p.strip {
                            guard asset.id == store.selectedAssetID else { throw CancellationError() }
                            let image = try await store.testStripImage(values)
                            guard frames[p.purpose]?.0 == uuid, let raster = image.storage as? RenderedPixels
                            else { throw CancellationError() }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        if let picture = p.match {
                            let image = store.whiteSource == nil ? try await store.matchPicture(picture, of: asset.id)
                                : try await store.whiteSourcePicture(picture, of: asset.id)
                            guard frames[p.purpose]?.0 == uuid, let raster = image.storage as? RenderedPixels
                            else { throw CancellationError() }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        // The list of presets: many of the photo in front, from one scan.
                        if p.purpose.hasPrefix("preset"), case .preset(let id)? = reference, asset.id == store.selectedAssetID {
                            let image = try await store.presetPicture(id, maxDimension: CGFloat(min(3600, p.maxDimension)))
                            guard frames[p.purpose]?.0 == uuid, let raster = image.storage as? RenderedPixels
                            else { throw CancellationError() }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        if p.reference != nil {
                            // Edits of the photo itself do not change what it is
                            // compared with, so its render revision is not enough.
                            guard let render = store.comparisonRender(reference, for: asset) else { throw CancellationError() }
                            let image = try await comparison(render, p)
                            guard let current = store.asset(id: p.assetID),
                                  store.comparisonRender(reference, for: current) == render else { throw CancellationError() }
                            try Task.checkCancellation()
                            guard frames[p.purpose]?.0 == uuid, let raster = image.storage as? RenderedPixels
                            else { throw CancellationError() }
                            try sendPixels(p, raster)
                            return try reply(nil as Bool?)
                        }
                        let token = renderRevision(for: asset)
                        guard p.draft == true || token == p.renderRevision else {
                            // Pointer release can beat the coalesced edit delta. The
                            // canvas needs the current revision to retry this request.
                            if p.purpose == "preview", asset.id == store.selectedAssetID,
                               lastState?.renderRevisions[asset.id.uuidString] != token {
                                pendingState?.cancel()
                                pendingState = nil
                                publish()
                            }
                            throw CancellationError()
                        }
                        let image = if let sheet = p.frame { try await framed(sheet, asset, p) } else { try await pixels(p) }
                        guard let current = store.asset(id: p.assetID), renderRevision(for: current) == token
                        else { throw CancellationError() }
                        try Task.checkCancellation()
                        guard frames[p.purpose]?.0 == uuid, let raster = image.storage as? RenderedPixels
                        else { throw CancellationError() }
                        PreviewTrace.record("sending \(p.purpose) \(p.revision) width=\(raster.width)")
                        try sendPixels(p, raster)
                        PreviewTrace.record("sent \(p.purpose) \(p.revision)")
                        try reply(nil as Bool?)
                    } catch {
                        PreviewTrace.record("failed \(p.purpose) \(p.revision) cancelled=\(error is CancellationError)")
                        if session == generation { transmit(Failure(id: request.id, error: Self.failure(error))) }
                    }
                }
                frames[p.purpose] = (uuid, p.revision, frame)
                return
            }
            try reply(nil as Bool?)
        } catch {
            if session == generation { transmit(Failure(id: id, error: Self.failure(error))) }
        }
    }

    private func waitForPreview(_ id: UUID, settlingEdit: Bool = false) async throws {
        PreviewTrace.record("await preview")
        await store.awaitPreview(settlingEdit: settlingEdit)
        PreviewTrace.record("resumed cancelled=\(Task.isCancelled)")
        try Task.checkCancellation()
        // The store reports this generation once through studio.error.
        // Still finish the pixel RPC so the canvas can leave its busy state.
        if store.selectedAssetID == id, let message = store.reportedPreviewFailure {
            throw StudioError.localized("preview_reported", message)
        }
    }

    private func framed(_ sheet: ExportFrame, _ asset: FilmAsset, _ p: PixelRequest) async throws -> StudioImage {
        guard let engine = store.pipeline as? PortableEngine, let render = store.comparisonRender(nil, for: asset)
        else { throw ImagePipelineError.renderFailed }
        let picture = try await store.comparisonImage(render, maxDimension: CGFloat(min(1200, p.maxDimension)), finished: true)
        var recipe = store.exportRecipe
        recipe.frame = sheet
        return try engine.framed(picture, sheet, recipe.normalized.captionLines(store.exportMetadata(for: asset)))
    }

    private func comparison(_ render: ComparisonRender, _ p: PixelRequest) async throws -> StudioImage {
        guard let region = p.region else {
            // The thumbnail bridges the time until a photo that was not
            // rendered ahead is there.
            if p.reference == "current", p.draft == true {
                guard let image = store.thumbnails[render.asset.id], store.thumbnailIsCurrent(for: render.asset)
                else { throw CancellationError() }
                return image
            }
            if p.reference == "current", store.lightbox != nil, let page = store.previewPage(for: render.asset) { return page }
            if p.reference == "current", render.asset.id == store.selectedAssetID {
                // The store renders this picture anyway; share it.
                try await waitForPreview(render.asset.id, settlingEdit: true)
                if let latest = store.selectedAsset, latest.id == render.asset.id, store.previewIsCurrent(for: latest),
                   !store.renderedPreviewGeometry.isOriginal, !store.renderedPreviewGeometry.isCropFrame,
                   let image = store.previewImage { return image }
            }
            return try await store.comparisonImage(render, maxDimension: CGFloat(min(3600, p.maxDimension)))
        }
        let rect = CGRect(origin: .init(x: CGFloat(region.x), y: CGFloat(1 - region.y - region.height)),
                          size: .init(width: CGFloat(region.width), height: CGFloat(region.height)))
        if store.lightbox?.isSurvey == true {
            return try await store.surveyDetail(render, targetLongEdge: CGFloat(p.maxDimension), rect: rect).image
        }
        return try await store.withPagesPaused {
            try await store.comparisonDetail(render, targetLongEdge: CGFloat(p.maxDimension), rect: rect).image
        }
    }

    private func pixels(_ p: PixelRequest) async throws -> StudioImage {
        // A tile can still be visible for one publication interval after
        // Undo, replacing a strip, or removing a roll has retired its asset.
        guard var asset = store.asset(id: p.assetID) else { throw CancellationError() }
        if let maskID = p.maskID, p.assetID == store.selectedAssetID {
            return try await store.maskPreview(for: maskID, source: p.purpose == "maskSource")
        }
        if p.purpose.hasPrefix("split"), let draft = store.filmStripSplitDraft,
           draft.sourceAssetID == p.assetID { return draft.previewImage }
        let thumbnail = p.purpose.hasPrefix("thumb")
        // A missing LUT deliberately produces an uncached image. Render
        // that tile directly and expose its warning in the snapshot.
        if thumbnail, !p.original, !missingLook(for: asset) {
            // The selected preview produces its own companion thumbnail.
            if asset.id == store.selectedAssetID { try await waitForPreview(asset.id) }
            try Task.checkCancellation()
            try await store.loadThumbnailReportingFailure(for: asset)
            try Task.checkCancellation()
            guard let current = store.asset(id: asset.id), !store.isSourceMissing(current) else { throw CancellationError() }
            guard store.thumbnailIsCurrent(for: current), let image = store.thumbnails[asset.id] else {
                if current != asset { throw CancellationError() }
                throw ImagePipelineError.renderFailed
            }
            return image
        }
        // Tools work on the photo as it is turned. Some need more of the scan
        // than the finished photo shows.
        let shows: PreviewVariant = if p.original { p.editing == nil ? .finished : .wholeNegative }
            else if p.editing == "crop" { .cropFrame } else if p.editing == "aperture" { .wholeScan } else { .finished }
        if p.original, shows == .finished {
            asset.adjustments = .neutral
            asset.isConverted = false
            asset.isSlide = nil
        } else {
            asset = store.variant(shows, of: asset)
        }
        let look = store.colorLook(for: asset)
        let flat = p.original ? nil : store.flatFieldProfile(for: asset)
        let reference = store.renderedRollDensityReference(for: asset)
        if p.draft == true, let engine = store.pipeline as? PortableEngine {
            return try await engine.interactive(asset, flat, look, reference)
        }
        if let region = p.region {
            let rect = CGRect(origin: .init(x: CGFloat(region.x), y: CGFloat(1 - region.y - region.height)),
                              size: .init(width: CGFloat(region.width), height: CGFloat(region.height)))
            let source = asset
            let tile = try await store.withPagesPaused {
                try await store.detailPipeline.detailRegion(for: source, colorLook: look, flatFieldProfile: flat,
                    rollDensityReference: reference, maxDimension: CGFloat(p.maxDimension), rect: rect, allowFallback: false)
            }
            guard tile.sourceIdentity == PreviewSourceIdentity(asset),
                  store.previewAnalysisSource.map({ $0 == tile.sourceIdentity }) ?? true else { throw CancellationError() }
            return tile.image
        }
        if p.purpose == "preview", p.draft != true, !p.original, shows == .finished, asset.id == store.selectedAssetID {
            store.finishManualApertureEditing()
            // Leaving a mask restores the actual-pixels command. Sampling
            // modes finish themselves asynchronously after committing.
            if p.editing == nil, [.radialMask, .healSpots, .crop].contains(store.spatialEditingMode) {
                store.finishSpatialEditing(silent: true)
            }
            // The same pixels the preview is about to have.
            if store.previewAssetID != asset.id, let page = store.previewPage(for: asset) { return page }
            try await waitForPreview(asset.id, settlingEdit: true)
            if let latest = store.selectedAsset, latest.id == asset.id, store.previewIsCurrent(for: latest),
               !store.renderedPreviewGeometry.isOriginal,
               !store.isEditingFilmAperture, !store.renderedPreviewGeometry.isCropFrame,
               let image = store.previewImage { return image }
        }
        let edge = p.draft == true ? 320 : min(thumbnail ? 240 : 3600, p.maxDimension)
        return try await store.pipeline.thumbnail(for: asset, colorLook: look, flatFieldProfile: flat,
                                                   rollDensityReference: reference, maxDimension: CGFloat(edge))
    }
}
