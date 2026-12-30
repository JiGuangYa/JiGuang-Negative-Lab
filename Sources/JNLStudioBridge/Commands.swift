import Foundation
import JNLCore
import JNLStudio

extension StudioBridge {
    // A context menu can arrive one publication behind a section change.
    // Resolve its tile against the live grid both on open and on dispatch.
    func photoSource(_ id: UUID) -> StudioCommand.Source? {
        store.filteredAssets.contains { $0.id == id } ? .photo(id) : nil
    }

    private func run(_ command: StudioCommand, _ source: StudioCommand.Source = .menu) throws {
        guard store.perform(command, source: source) else {
            throw StudioError(code: "disabled", message: store.title(for: command, source: source))
        }
    }

    func execute(_ name: CommandName, data: Data) async throws {
        PreviewTrace.record("command \(name)")
        let s = store
        func read<T: Decodable>(_ type: T.Type) throws -> T {
            try JSONDecoder().decode(Arguments<T>.self, from: data).params
        }
        switch name {
        case .photo:
            let c = try read(PhotoCommand.self)
            guard let source = photoSource(c.id),
                  let action = s.commands.first(where: { $0.id == c.action }),
                  s.canPerform(action, source: source) else { throw StudioError.invalid }
            if action == .split {
                stripRevision += 1; splitState = nil
                s.filmStripSplitDraft = nil
            }
            try run(action, source)
        case .crop:
            try editCrop(read(CropCommand.self))
            // Supply the resolved rectangle before the first pointer drag.
            publish()
        case .cropDrag:
            try dragCrop(read(CropDragCommand.self))
        case .resetGeometry: try run(.resetGeometry)
        case .firstRoll:
            let c = try read(FirstRollCommand.self)
            s.followFirstRoll(c.hint, c.action)
        case .prepareExport:
            let c = try read(PrepareExportCommand.self)
            if let id = c.reveal { s.revealLastExport(of: id) }
            else if c.skipped == .convert { s.convertSkippedForExport() }
            else if c.skipped == .select { await s.selectSkippedExports() }
            else if c.previous == true { try run(.exportPrevious) }
            else if c.changed == true { try run(.reexportChanged, c.rollID.map(StudioCommand.Source.roll) ?? .menu) }
            else if let id = c.rollID { await s.exportRoll(id) }
            else { try run(.exportSelection) }
        case .checkExport:
            let c = try read(CheckExportCommand.self)
            if let policy = c.sameName { s.exportSameName = policy }
            if c.chooseFolder == true {
                guard s.chooseExportDestinationFolder(forDraft: true) else { return }
                if s.isShowingExportSetup { s.checkExport(recipe: c.recipe, folder: s.exportSetupFolder) }
                publish()
            } else {
                s.checkExport(recipe: c.recipe, folder: try exportFolder(c.folder))
            }
        case .exportProof:
            let c = try read(ExportProofCommand.self)
            guard let recipe = c.recipe else { s.cancelExportProof(token: c.token); return }
            guard s.isShowingExportSetup, let id = c.assetID, id == s.exportDraftAssets.first?.id,
                  let asset = s.asset(id: id), renderRevision(for: asset) == c.renderRevision,
                  recipe.normalized.format == .jpeg, let x = c.x, let y = c.y,
                  (0...1).contains(x), (0...1).contains(y) else { throw StudioError.invalid }
            s.requestExportProof(token: c.token, recipe: recipe, x: x, y: y)
        case .cancelExport:
            if try read(CancelExportCommand.self).settings == true {
                s.cancelExportSettings()
                publish()
            } else { s.cancelExportSetup() }
        case .contactSheet:
            let c = try read(ContactSheetCommand.self)
            if let recipe = c.recipe { s.contactSheetRecipe = recipe.normalized }
            switch c.action {
            case .open: try run(.contactSheet, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .print: s.printContactSheetWithPanel()
            case .send: s.sendContactSheetToPrinter()
            case .cancel: s.cancelContactSheet()
            case .reveal: s.revealContactSheet()
            case .close: s.endContactSheet()
            }
        case .photoPrint:
            let c = try read(PhotoPrintCommand.self)
            guard c.token == s.photoPrint?.sequence?.token else { throw StudioError.invalid }
            if let settings = c.settings, c.token == nil { s.photoPrintSettings = settings.normalized }
            switch c.action {
            case .compose: try run(.composeFrames)
            case .earlier, .later:
                guard let frame = c.frame else { throw StudioError.invalid }
                s.moveSequenceFrame(frame, earlier: c.action == .earlier)
            case .changeSequence:
                guard let options = c.sequence, options.valid else { throw StudioError.invalid }
                s.changeSequence(options, group: c.group)
            case .undoSequence: s.undoSequenceChange()
            case .exportSequence: s.exportSequence()
            case .printSequence: s.printSequence(margin: c.margin ?? s.photoPrintSettings.margin)
            case .open: try run(.printPhotos)
            case .print: s.printPhotos()
            case .cancel: s.cancelPhotoPrint()
            case .close: s.endPhotoPrint()
            }
        case .recipe:
            let c = try read(RecipeCommand.self)
            s.editRecipe(name: c.name, note: c.note, includesFilmStock: c.includesFilmStock)
            switch c.action {
            case .share: try run(.shareRecipe)
            case .open: try run(.importRecipe)
            case .edit: break
            case .read: s.openRecipe(text: c.text ?? "")
            case .choose: s.chooseRecipeFile()
            case .copied: s.reportCopiedRecipe()
            case .save: s.saveRecipeCardWithPanel()
            case .reveal: s.revealRecipeCard()
            case .apply: s.applyRecipe()
            case .preset: s.saveOpenedRecipeAsPreset()
            case .close: s.endRecipe()
            }
        case .frameLog:
            let c = try read(FrameLogCommand.self)
            switch c.action {
            case .open: try run(.frameLog, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .close: s.endFrameLog()
            case .set:
                guard let field = c.field, let text = c.text else { throw StudioError.invalid }
                if let id = c.id { s.setRecord(field, text, for: [id]) } else { s.setSelectedRecord(field, text) }
            case .fillDates:
                guard let text = c.text else { throw StudioError.invalid }
                s.fillMissingDates(text)
            case .fill:
                guard let field = c.field, let id = c.id else { throw StudioError.invalid }
                s.fillRecords(field, from: id)
            case .number:
                guard let numbering = c.numbering else { throw StudioError.invalid }
                s.numberFrames(numbering)
            case .import: s.importFrameLog()
            case .reviewImport:
                guard let preview = s.frameLog?.preview,
                      [c.offset != nil, c.overwrite != nil, c.id != nil].count(where: { $0 }) == 1,
                      c.offset.map({ preview.offset != nil && (-preview.offsetLimit...preview.offsetLimit).contains($0) }) ?? true,
                      c.id.map({ id in preview.matches.contains { $0.id == id && $0.enabled } }) ?? true else { throw StudioError.invalid }
                s.reviewFrameImport(offset: c.offset, overwrite: c.overwrite, toggle: c.id)
            case .applyImport:
                guard let id = c.id, let preview = s.frameLog?.preview, preview.id == id, preview.changed > 0 else { throw StudioError.invalid }
                s.applyFrameImport(id)
            case .cancelImport: s.cancelFrameImport()
            case .export: s.exportFrameLog()
            }
        case .words:
            let c = try read(WordsCommand.self)
            switch c.action {
            case .set:
                let ids = c.id.map { Set([$0]) } ?? s.effectiveSelectionIDs
                s.setWords(title: c.title, caption: c.caption, keywords: c.keywords,
                           addKeywords: c.addKeywords, removeKeywords: c.removeKeywords, for: ids)
            case .rename:
                guard let old = c.old, let new = c.new else { throw StudioError.invalid }
                s.renameKeyword(old, to: new)
            case .renamePrompt:
                guard let old = c.old else { throw StudioError.invalid }
                s.renameKeywordWithPrompt(old)
            case .delete:
                guard let old = c.old else { throw StudioError.invalid }
                s.deleteKeyword(old)
            case .readSidecar:
                s.readWordsFromSidecars(for: c.id.map { [$0] } ?? s.effectiveSelectionIDs)
            }
        case .album:
            let c = try read(AlbumCommand.self)
            switch c.action {
            case .new: try run(.newAlbum)
            case .edit: try run(.editAlbum, c.id.map(StudioCommand.Source.album) ?? .menu)
            case .change:
                guard let album = c.album else { throw StudioError.invalid }
                s.updateAlbumDraft(album)
            case .save: await s.saveAlbumDraft(name: c.name)
            case .cancel: s.albumDraft = nil
            case .delete: try run(.deleteAlbum, c.id.map(StudioCommand.Source.album) ?? .menu)
            }
        case .exportPlan:
            let c = try read(ExportPlanCommand.self)
            func plan() throws -> UUID {
                guard let id = c.id, s.exportPlans.plans.contains(where: { $0.id == id }) else { throw StudioError.invalid }
                return id
            }
            func recipe() throws -> ExportRecipe {
                guard let recipe = c.recipe else { throw StudioError.invalid }
                return recipe.normalizedDraft
            }
            switch c.action {
            case .select: s.selectExportPlan(try plan(), c.value == true)
            case .subfolders: s.exportPlans.usesSubfolders = c.value == true
            case .rollFolders: s.usesRollFolders = c.value == true
            case .save: s.saveExportPlanWithPrompt(try recipe())
            case .update: s.updateExportPlan(try plan(), try recipe())
            case .rename: s.renameExportPlanWithPrompt(try plan())
            case .delete: s.deleteExportPlanWithConfirmation(try plan())
            }
        case .webAlbum:
            let c = try read(WebAlbumCommand.self)
            if let recipe = c.recipe { s.webAlbumRecipe = recipe.normalized }
            if let title = c.title { s.describeWebAlbum(title: title, note: c.note ?? "") }
            switch c.action {
            case .open: try run(.webAlbum, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .write: s.writeWebAlbumWithPanel()
            case .cancel: s.cancelWebAlbum()
            case .reveal: s.revealWebAlbum()
            case .close: s.endWebAlbum()
            }
        case .fade:
            let c = try read(FadeCommand.self)
            switch c.action {
            case .open: try run(.restoreFade)
            case .strength: s.setFadeStrength(c.value ?? 1)
            case .group: s.estimateFadeOfGroup()
            case .apply: s.applyFadeToGroup()
            case .keep: if s.spatialEditingMode == .fade { s.finishSpatialEditing() }
            case .discard: s.discardFade()
            }
        case .greyPair:
            let c = try read(GreyPairCommand.self)
            switch c.action {
            case .open: try run(.greyPair)
            case .place, .move:
                guard let point = c.point else { throw StudioError.invalid }
                if c.action == .place { s.placeGreyPoint(point) } else { s.moveGreyPoint(c.index ?? 0, to: point) }
            case .nudge: s.nudgeGreyPoint(dx: c.dx ?? 0, dy: c.dy ?? 0)
            case .keep: if s.spatialEditingMode == .greyPair { s.finishSpatialEditing() }
            case .discard: s.discardGreyPair()
            case .apply: s.applyGreyPairToSelection()
            }
        case .match:
            let c = try read(MatchCommand.self)
            switch c.action {
            case .open: try run(.matchReference)
            case .outliers: s.matchConsistencyOutliers()
            case .settings: s.setMatch(brightness: c.brightness, colour: c.colour, strength: c.strength)
            case .apply: s.applyMatch()
            case .close: s.endMatch()
            }
        case .autoLevel:
            let c = try read(AutoLevelCommand.self)
            switch c.action {
            case .photo: try run(.autoLevel)
            case .fit: try run(.fitFrame)
            case .open: try run(.levelRoll, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .reference:
                guard let reference = c.reference else { throw StudioError.invalid }
                s.setLevelReference(reference)
            case .include:
                guard let id = c.id else { throw StudioError.invalid }
                s.includeLevelFrame(id, c.value == true)
            case .all: s.includeAllLevelFrames(c.value == true)
            case .apply: s.applyLevel()
            case .close: s.endLevel()
            }
        case .whiteSource:
            let c = try read(WhiteSourceCommand.self)
            switch c.action {
            case .open: try run(.whiteSource, (c.rollID ?? s.consistency?.rollID).map(StudioCommand.Source.roll) ?? .menu)
            case .choose:
                guard let id = c.id else { throw StudioError.invalid }
                s.chooseWhiteSource(id)
            case .apply: s.applyWhiteSource()
            case .remove: s.removeWhiteSource()
            case .close: s.endWhiteSource()
            }
        case .fixedDust:
            let c = try read(FixedDustCommand.self)
            switch c.action {
            case .open: try run(.fixedDust, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .include:
                guard let id = c.id else { throw StudioError.invalid }
                s.includeFixedDust(id, c.value == true)
            case .all: s.includeAllFixedDust(c.value == true)
            case .apply: s.applyFixedDust()
            case .close: s.endFixedDust()
            }
        case .copyCheck:
            let action = try read(CopyCheckCommand.self).action
            guard action == .open || action == .latest || s.copyCheck != nil else { throw StudioError.invalid }
            switch action {
            case .open, .latest: s.openCopyCheck(tethered: action == .latest)
            case .focus, .blank: s.measureCopy(blank: action == .blank)
            case .cancel: s.cancelCopyCheck()
            case .close: s.closeCopyCheck()
            }
        case .lightCheck:
            let c = try read(LightCheckCommand.self)
            guard c.action == .open || s.lightCheck != nil else { throw StudioError.invalid }
            switch c.action {
            case .open: try run(.lightCheck)
            case .compare: s.compareLight()
            case .save: s.exportLightCheck(labels: c.labels ?? [:])
            case .close: s.closeLightCheck()
            }
        case .retakes:
            let c = try read(RetakesCommand.self)
            guard c.action == .open || s.retakes != nil else { throw StudioError.invalid }
            switch c.action {
            case .open: try run(.retakes, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .dismiss: if let id = c.groupID { s.dismissRetakeGroup(id) }
            case .survey: if let id = c.groupID { s.surveyRetakes(id) }
            case .keep:
                guard let id = c.groupID, let keep = c.keepID else { throw StudioError.invalid }
                s.keepRetake(group: id, keep: keep, adjustmentsFrom: c.sourceID)
            case .close: s.closeRetakes()
            }
        case .scanRigs:
            let c = try read(ScanRigsCommand.self)
            guard c.action == .open || s.scanRigPanel != nil else { throw StudioError.invalid }
            switch c.action {
            case .open: try run(.scanRigs, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .save: s.saveScanRig(name: c.name ?? "", presetID: c.presetID)
            case .choose: s.chooseScanRig(c.id)
            case .apply: if let id = c.id { s.applyScanRig(id) }
            case .delete: if let id = c.id { s.deleteScanRig(id) }
            case .close: s.closeScanRigs()
            }
        case .tether:
            let c = try read(TetherCommand.self)
            switch c.action {
            case .open: try run(.tether, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .choose: s.chooseTetherFolder()
            case .draft:
                if let name = c.name { s.tetherDraft?.name = name }
                if let usesRoll = c.usesRoll { s.tetherDraft?.usesRoll = usesRoll }
                if let includesExisting = c.includesExisting { s.tetherDraft?.includesExisting = includesExisting }
            case .settings:
                guard let settings = c.settings else { throw StudioError.invalid }
                let changed = s.tetherSettings.autoExport != settings.autoExport
                s.tetherSettings = settings
                if changed { s.setTetherAutoExport(settings.autoExport == true) }
                if let policy = c.sameName { s.exportSameName = policy }
            case .destination: s.chooseExportDestinationFolder()
            case .reexport: s.reexportTetherChanges()
            case .start: s.startTether()
            case .stop: s.stopTether()
            case .newest: s.showNewestTethered()
            case .reveal: if let folder = s.tether?.folder { s.platform.reveal(folder) }
            case .close: s.endTetherSetup()
            }
        case .shortcut:
            let c = try read(ShortcutCommand.self)
            if c.resetAll == true { s.resetShortcuts() }
            else if let slot = c.slot { s.setShortcut(slot, binding: c.binding) }
            else { throw StudioError.invalid }
        case .filmStock:
            let c = try read(FilmStockCommand.self)
            switch c.action {
            case .open:
                guard let id = c.rollID else { throw StudioError.invalid }
                try run(.filmStock, .roll(id))
            case .apply:
                guard s.stockDraft != nil, let name = c.name else { throw StudioError.invalid }
                s.updateFilmStock(name)
                if let family = c.family { s.stockDraft?.family = family }
                s.applyFilmStock()
            case .close: s.stockDraft = nil
            }
        case .rollHistory:
            let c = try read(RollHistoryCommand.self)
            switch c.action {
            case .open:
                guard let id = c.rollID else { throw StudioError.invalid }
                try run(.rollHistory, .roll(id))
            case .inspect:
                guard let date = c.date else { throw StudioError.invalid }
                s.inspectHistory(date)
            case .restore: s.restoreRollHistory()
            case .close: s.closeRollHistory()
            }
        case .newPhotos:
            let c = try read(NewPhotosCommand.self)
            switch c.action {
            case .open:
                guard let id = c.rollID else { throw StudioError.invalid }
                try run(.findNewPhotos, .roll(id))
            case .toggle:
                guard let file = c.file else { throw StudioError.invalid }
                s.toggleNewPhoto(file)
            case .add: await s.addNewPhotos()
            case .close: s.closeNewPhotos()
            }
        case .movePhotos:
            let c = try read(MovePhotosCommand.self)
            switch c.action {
            case .open: try run(.moveToRoll)
            case .split: try run(.splitRoll)
            case .change, .apply:
                guard let draft = s.moveDraft, c.rollID.map(draft.targets.contains) ?? true else { throw StudioError.invalid }
                s.updateMove(to: c.rollID, name: c.name)
                if c.action == .apply { await s.applyMove() }
            case .close: s.closeMove()
            }
        case .renameFiles:
            let c = try read(RenameFilesCommand.self)
            switch c.action {
            case .open: try run(.renameFiles)
            case .preview:
                guard s.renameDraft != nil, let template = c.template else { throw StudioError.invalid }
                s.updateRename(template)
            case .apply:
                guard let draft = s.renameDraft, c.template == draft.template else { throw StudioError.invalid }
                s.applyRename()
            case .close: s.closeRename()
            }
        case .yearbook:
            let c = try read(YearbookCommand.self)
            switch c.action {
            case .open: s.showYearbook(year: c.year)
            case .close: s.yearbook = nil
            case .album:
                guard let kind = c.kind, let label = c.label else { throw StudioError.invalid }
                s.newAlbum(from: kind, label: label)
            }
        case .consistency:
            let c = try read(ConsistencyCommand.self)
            switch c.action {
            case .open: try run(.consistency, c.rollID.map(StudioCommand.Source.roll) ?? .menu)
            case .close: s.endConsistency()
            case .select: if let id = c.id { s.selectConsistencyFrame(id) }
            case .outliers: s.selectConsistencyOutliers(c.issue)
            case .groups: try run(.lightGroups)
            case .group: if let index = c.index { s.selectLightGroup(index) }
            case .matchGroup: s.matchLightGroup()
            case .range: try run(.sharedRange, (c.rollID ?? s.consistency?.rollID).map(StudioCommand.Source.roll) ?? .menu)
            case .ownRange: try run(.ownRange)
            case .whites: try run(.rollWhites, (c.rollID ?? s.consistency?.rollID).map(StudioCommand.Source.roll) ?? .menu)
            }
        case .densitometer:
            let c = try read(DensitometerCommand.self)
            let point = c.x.flatMap { x in c.y.map { NormalizedPoint(x: x, y: $0) } }
            switch c.action {
            case .toggle: try run(.densitometer)
            case .add: if let point { s.addDensitometerSpot(at: point) }
            case .move: if let id = c.id, let point { s.moveDensitometerSpot(id, to: point) }
            case .remove: if let id = c.id { s.removeDensitometerSpot(id) }
            case .clear: s.clearDensitometerSpots()
            case .zone: s.highlightDensitometerZone(c.zone)
            }
        case .negative:
            switch try read(NegativeCommand.self).action {
            case .toggle: try run(.negativeHealth)
            case .measure: s.measureNegative()
            case .measureRoll: s.measureNegative(roll: true)
            case .stop: s.stopMeasuringNegatives()
            }
        case .filmEdge:
            let c = try read(FilmEdgeCommand.self)
            switch c.action {
            case .chooseSource:
                guard let id = c.sourceID else { throw StudioError.invalid }
                s.measureFilmEdgeSource(id, format: c.format ?? .perforated35)
            case .clearSource: s.removeFilmEdgeSource()
            case .setChoice:
                guard let choice = c.choice else { throw StudioError.invalid }
                s.setFilmEdgeChoice(choice)
            case .cancelMeasurement: s.cancelFilmEdgeMeasurement()
            }
        case .printMap:
            let c = try read(PrintMapCommand.self)
            if let settings = c.settings { s.setPrintMap(settings) }
            switch c.action {
            case .open: try run(.printMap)
            case .edit: break
            case .save: s.savePrintMapWithPanel()
            case .reveal: s.revealPrintMap()
            case .close: s.endPrintMap()
            }
        case .burnEdges:
            guard s.canBurnEdges else { throw StudioError.unavailable }
            s.burnEdges(id: try read(BurnEdgesCommand.self).id ?? UUID())
        case .castView:
            let on = try read(CastViewCommand.self).on ?? !s.isCastViewOn
            if !on { s.endCastView() } else if !s.isCastViewOn { try run(.castView) }
        case .secondDisplay:
            let c = try read(SecondDisplayCommand.self)
            switch c.action {
            case .toggle: try run(.secondDisplay)
            case .close: s.closeSecondDisplay()
            case .lock: try run(.secondDisplayLock)
            case .display:
                guard let id = c.display else { throw StudioError.invalid }
                try run(.secondDisplayOn(id))
            case .content:
                guard let content = c.content else { throw StudioError.invalid }
                try run(.secondDisplayContent(content))
            }
        case .lightbox:
            let c = try read(LightboxCommand.self)
            switch c.action {
            case .open: if s.lightbox == nil { try run(.lightbox) }
            case .survey: try run(.survey)
            case .focus: if let id = c.id { s.selectSurveyPhoto(id) }
            case .remove: if let id = c.id { s.removeSurveyPhoto(id) }
            case .close: s.closeLightbox()
            case .previous: try run(.previous)
            case .next: try run(.next)
            case .first: try run(.first)
            case .last: try run(.last)
            case .play: if s.lightbox?.isPlaying != true { try run(.slideshow) }
            case .pause: if s.lightbox?.isPlaying == true { try run(.slideshow) }
            case .compare:
                // Neither end of a delayed press may toggle a new view or the workspace.
                guard let box = s.lightbox, c.id == nil || c.id == box.viewID else { return }
                try run(.compare)
                if c.id == nil { s.renewLightboxView() }
            case .settings:
                guard let settings = c.settings, LightboxSettings.intervals.contains(settings.interval),
                      LightboxSettings.loupeScales.contains(settings.loupeScale) else { throw StudioError.invalid }
                s.lightboxSettings = settings
            }
        case .videoExport:
            let c = try read(VideoExportCommand.self)
            switch c.action {
            case .open:
                s.beginSlideshowVideo(settings: c.settings ?? .init())
            case .start:
                let folder = c.folder.flatMap { URL(fileURLWithPath: $0, isDirectory: true) }
                let ids = (c.rollID != nil || c.albumID != nil || c.ids != nil)
                    ? s.videoSourceIDs(rollID: c.rollID, albumID: c.albumID, ids: c.ids) : nil
                s.startSlideshowVideo(settings: c.settings, folder: folder, ids: ids)
            case .cancel:
                s.cancelSlideshowVideo()
            case .retry:
                s.startSlideshowVideo(settings: c.settings, ids: c.ids)
            }
        case .select:
            let c = try read(SelectCommand.self)
            if let row = c.row {
                s.contactColumns = max(1, c.columns ?? 1)
                s.perform(row == .down ? .nextRow : .previousRow, source: .keyboard, extending: c.mode == .range)
            } else if c.mode == .all { try run(.selectAll) }
            else if let id = c.id {
                guard s.filteredAssets.contains(where: { $0.id == id }) else { throw StudioError.invalid }
                s.selectAssetWithoutWaiting(id, mode: c.mode == .toggle ? .toggle : c.mode == .range ? .range : .single)
            } else { s.clearSelection() }
        case .browse:
            let v = try read(BrowseCommand.self).values
            if let text = v.searchText { s.searchText = text }
            if let filter = v.libraryFilter { s.libraryFilter = filter }
            if v.albumOrder == true { s.sort(by: nil) } else if let order = v.sortOrder { s.sort(by: order) }
            if let album = v.selectedAlbumID {
                s.photoAlbums.contains { $0.id == album } ? await s.selectPhotoAlbum(album) : await s.selectAlbum(album)
            }
            else if let roll = v.selectedRollID { await s.selectRoll(roll) }
            else if let section = v.selectedSection { await s.selectSection(section) }
        case .rollList:
            let c = try read(RollListCommand.self)
            switch c.action {
            case .filter: s.filterRolls(c.value ?? "")
            case .group:
                guard let grouping = c.grouping else { throw StudioError.invalid }
                try run(.groupRolls(grouping))
            case .toggle: s.toggleRollGroup(c.value ?? "")
            case .open: s.openFirstRollFound()
            }
        case .photoAlbum:
            let c = try read(PhotoAlbumCommand.self)
            func id() throws -> UUID {
                guard let id = c.id else { throw StudioError.invalid }
                return id
            }
            let dragged = c.photo.map(s.photosDragged) ?? []
            // Let go over a window that lies in front of a row.
            if [.add, .place, .roll].contains(c.action), s.platform.isPointerOutside {
                s.releaseDragOut()
                break
            }
            switch c.action {
            case .create, .collect:
                let command: StudioCommand = c.action == .collect ? .albumFromSelection : .newPhotoAlbum
                let stem = c.stem.map { String($0.prefix(SmartAlbum.nameLimit - 4)) }
                guard s.perform(command, albumStem: stem) else { throw StudioError.invalid }
            case .rename: try run(.renameAlbum, c.id.map(StudioCommand.Source.album) ?? .menu)
            case .delete: try run(.deleteAlbum, c.id.map(StudioCommand.Source.album) ?? .menu)
            case .toggle: try run(.toggleAlbum(id()))
            case .remove: try run(.removeFromAlbum)
            case .arrange:
                guard let step = c.step else { throw StudioError.invalid }
                try run(.arrange(step))
            case .add: s.addPhotos(dragged, toAlbum: try id())
            case .place: s.arrange(dragged, at: c.target, after: c.after ?? true)
            case .roll: await s.movePhotos(dragged, toRoll: try id())
            }
        case .goToRoll: try run(.goToRoll)
        case .openPlace:
            let c = try read(OpenPlaceCommand.self)
            await s.openPlace(c.target, id: c.id)
        case .mark:
            let c = try read(MarkCommand.self)
            if let value = c.value.colorLabel, FilmColorLabel(rawValue: value) == nil { throw StudioError.invalid }
            var marks = c.value.rating.map { [StudioCommand.rate($0)] } ?? []
            if let label = c.value.colorLabel.flatMap(FilmColorLabel.init(rawValue:)) { marks.append(.label(label)) }
            if let value = c.value.isFavorite, value != s.selectionIsFavorite { marks.append(.favorite) }
            guard marks.allSatisfy({ s.canPerform($0) }) else { throw StudioError.invalid }
            s.mark(with: marks, advancing: c.advance == true)
        case .adjust: try edit(read(AdjustCommand.self))
        case .explain:
            let action = try read(ExplainCommand.self).action
            guard let command = s.commands.first(where: { $0.id == action }), !s.canPerform(command, source: .keyboard) else { return }
            s.perform(command, source: .keyboard)
            publish()
        case .aperture:
            let c = try read(ApertureCommand.self)
            if let grip = c.handle, let start = c.start {
                guard let handle = CropHandle(rawValue: grip.rawValue) else { throw StudioError.invalid }
                s.withBridgeGesture(c.group) {
                    s.dragAperture(handle, from: start, translation: .init(width: c.dx ?? 0, height: c.dy ?? 0),
                                   canvas: .init(width: 1, height: 1))
                }
            } else if let edge = c.edge, let value = c.value {
                s.withBridgeGesture(c.group) { s.setManualApertureInset(edge, to: value) }
            } else {
                s.restoreAutomaticAperture()
            }
        case .convert: try run(.convert)
        case .lock:
            if let id = try read(LockCommand.self).unlock { s.setLocked(false, [id]) } else { try run(.lock) }
        case .treatAsSlide: try run(.treatAsSlide)
        case .treatAsNegative: try run(.treatAsNegative)
        case .treatAsBlackAndWhite: try run(.treatAsBlackAndWhite)
        case .reanalyze: try run(.reanalyze)
        case .reset: try run(.reset)
        case .jumpToStep: s.jumpToStep(try read(JumpToStepCommand.self).id)
        case .undo: try run(.undo)
        case .redo: try run(.redo)
        case .copy: try run(.copy)
        case .reuse: try run(.reuse)
        case .autoBalance: try run(.autoBalance)
        case .rollHeadroom: try run(.rollHeadroom)
        case .printerKeys: try run(.printerKeys)
        case .testStrip:
            let c = try read(TestStripCommand.self)
            switch c.action {
            case .open: if s.testStrip == nil { try run(.testStrip) }
            case .close: s.cancelTestStrip()
            case .finish: s.finishTestStrip()
            case .take: s.takeTestStripCell(c.index ?? s.testStrip?.focus ?? 4)
            case .focus: s.focusTestStripCell(c.index ?? 4)
            case .move: s.moveTestStripFocus(dx: min(1, max(-1, c.dx ?? 0)), dy: min(1, max(-1, c.dy ?? 0)))
            case .page, .step: s.setTestStrip(page: c.page, step: c.step)
            }
        case .fineTune:
            let c = try read(FineTuneCommand.self)
            guard s.canFineTune else { throw StudioError.invalid }
            s.fineTune(c.control, up: c.up, fine: c.fine == true, hold: c.group)
        case .speedEdit:
            // A key can still be down when the photo has gone. That is no error.
            let c = try read(SpeedEditCommand.self)
            if c.reset == true { s.resetSpeedEdit(c.control, hold: c.group) }
            else { s.speedEdit(c.control, by: c.by ?? 0, hold: c.group) }
        case .trash: try run(.trash)
        case .restore: try run(.restore)
        case .restoreRoll: try run(.restoreRoll)
        case .empty: try run(.emptyTrash)
        case .cancelBatch: try run(.cancelBatch)
        case .libraryCheck:
            let c = try read(LibraryCheckCommand.self)
            switch c.action {
            case .start:
                guard s.startLibraryCheck(rollID: c.rollID, checksums: c.checksums == true) else { throw StudioError.invalid }
            case .apply:
                guard let id = c.id, let change = c.change, s.libraryCheck?.id == id,
                      s.libraryCheck?.phase == .ready else { throw StudioError.invalid }
                if !s.applyLibraryCheck(id, change: change), s.libraryCheck?.phase != .stale { throw StudioError.invalid }
            case .cancel, .close:
                guard let id = c.id, s.libraryCheck?.id == id else { throw StudioError.invalid }
                if c.action == .cancel { s.cancelLibraryCheck() } else { s.closeLibraryCheck() }
            }
        case .archive:
            switch try read(ArchiveCommand.self).action {
            case .choose: s.chooseBackupFolder()
            case .now: try run(.backupNow)
            case .stop: s.stopDailyBackup()
            case .restore: try run(.restoreArchive)
            case .cancel: try run(.cancelArchive)
            }
        case .findOriginals: try run(.findOriginals)
        case .cancelImport: try run(.cancelImport)
        case .cancelShare: if s.canPerform(.cancelShare) { try run(.cancelShare) }
        case .copyPhotos: try run(.copyPhotos)
        case .externalEdit: try run(.externalEdit)
        case .stitch: try run(.stitch)
        case .threeLight:
            let c = try read(ThreeLightCommand.self)
            switch c.action {
            case .open: try run(.threeLight)
            case .close:
                guard let id = c.id, s.threeLightDraft?.id == id else { throw StudioError.invalid }
                s.closeThreeLight()
            case .combine:
                guard let id = c.id, let orders = c.orders, let gains = c.gains,
                      s.combineThreeLight(id, orders: orders, gains: gains) else { throw StudioError.invalid }
            }
        case .exposureBracket:
            let c = try read(ExposureBracketCommand.self)
            switch c.action {
            case .open: try run(.exposureBracket)
            case .close:
                guard let id = c.id, s.exposureBracketDraft?.id == id else { throw StudioError.invalid }
                s.closeExposureBracket()
            case .combine:
                guard let id = c.id, s.combineExposureBracket(id) else { throw StudioError.invalid }
            }
        case .chooseEditor: s.chooseExternalEditor()
        case .dragOut:
            let c = try read(DragOutCommand.self)
            if c.place == .back { s.returnDragOut() }
            else if let id = c.id { c.place == .inside ? s.dragOutWhenOutside(id) : s.dragOut(id) }
            else { s.releaseDragOut() }
        case .syncDensity: s.synchronizeDensityCalibrationToCurrentRoll()
        case .syncChart: s.synchronizeColorChartToCurrentRoll()
        case .recommend: s.applySelectedFilmStockRecommendation()
        case .rotateLeft: try run(.rotateLeft)
        case .rotateRight: try run(.rotateRight)
        case .flip: try run(.flip)
        case .virtualCopy: try run(.virtualCopy)
        case .dismissWarning: s.backupStatus.warning = nil
        case .whatsNew: try run(.whatsNew)
        case .closeNotes: s.releaseNotes = nil
        case .revealLog: try run(.revealLog)
        case .failures:
            switch try read(FailuresCommand.self).action {
            case .open: s.showBatchFailures()
            case .close: s.isShowingBatchFailures = false
            case .retry: s.retryBatch()
            }
        case .checkUpdates:
            guard let updater, updater.canCheck else { throw StudioError.unavailable }
            update = .checking
            updateFailure = nil
            invalidate()
            defer { invalidate() }
            do {
                // Hidden in the meantime: a finished download still shows up
                // as ready, anything else has nobody waiting for it.
                guard try await updater.checkWithoutDialogs() else { return }
                update = updater.readyUpdate == nil ? .current : .idle
            } catch {
                update = .failed
                if case StudioUpdateError.installFailed(let detail) = error { updateFailure = detail }
                else { updateFailure = error.localizedDescription }
                throw error
            }
        case .hideUpdate:
            guard let updater, updater.isChecking else { return }
            updater.hideProgress()
            update = .idle
            invalidate()
        case .restartUpdate:
            guard let updater, updater.readyUpdate != nil else { throw StudioError.unavailable }
            guard !s.blocksUpdateRestart else {
                throw StudioError(code: "busy", message: L10n.string(.updateRestartBusy))
            }
            if let prompt = s.terminationPrompt() {
                throw StudioError.localized("save_failed", prompt.message)
            }
            platform.defaults.synchronize()
            try updater.restartAfterConfirmation()
        case .paste:
            let keys = try read(PasteCommand.self).groups
            let groups = pasteOptions.filter { keys.contains($0.0) }.reduce(AdjustmentSyncGroups()) { $0.union($1.1) }
            guard !groups.isEmpty, s.canPasteAdjustments else { throw StudioError.invalid }
            s.pasteGroups = groups
            s.pasteAdjustments(groups: groups)
        case .sample:
            let c = try read(SampleCommand.self)
            guard let point = c.points.first, let id = s.selectedAssetID else { throw StudioError.invalid }
            await s.awaitPreview()
            guard id == s.selectedAssetID else { throw StudioError.invalid }
            switch c.mode {
            case .densityFilmBase, .densityMaximum:
                if c.mode == .densityFilmBase { s.beginDensityFilmBaseSampling() } else { s.beginDensityMaximumSampling() }
                await s.awaitPreview()
                guard s.selectedAssetID == id else { throw StudioError.invalid }
                s.requestDensityReferenceSample(at: point)
            case .neutralWhiteBalance:
                try run(.neutralBalance)
                s.requestNeutralWhiteBalanceSample(at: point)
            case .colorChecker:
                guard c.points.count == 4 else { throw StudioError.invalid }
                try run(.calibrate)
                s.colorCheckerCorners = c.points.map { s.previewCoordinateMapper.displayPoint(forSourcePoint: $0) }
                s.applyColorCheckerCalibration()
            default: throw StudioError.invalid
            }
        case .heal: try heal(read(HealCommand.self))
        case .level:
            let c = try read(LevelCommand.self)
            guard c.assetID == s.selectedAssetID else { throw StudioError.invalid }
            try run(.level)
            s.applyStraightenLine(dx: c.dx, dy: c.dy)
        case .detect:
            let value = try read(DetectCommand.self).sensitivity
            s.dustDetectionSensitivity = min(1, max(0, value))
            try run(.detectDust)
        case .batch:
            if let id = try read(BatchCommand.self).rollID { await s.convertRoll(id) }
            else { try run(.batch) }
        case .resolveImport:
            let c = try read(ResolveImportCommand.self)
            guard s.interruptedImport?.id == c.id, !s.isImporting, !s.isLibraryWriteProtected,
                  c.discard || (s.interruptedImport?.canResume == true && !s.isBatchRunning)
            else { throw StudioError.invalid }
            await s.resolveImport(c.id, discard: c.discard)
        case .import:
            let c = try read(ImportCommand.self)
            guard !c.paths.isEmpty, !s.isBatchRunning else { throw StudioError.invalid }
            guard c.rollID == nil || s.activeRoll(c.rollID) != nil else { throw StudioError.invalid }
            try await s.importURLs(c.paths.map(path), into: c.rollID)
        case .roll: try await roll(read(RollCommand.self))
        case .rollArchive:
            let c = try read(RollArchiveCommand.self)
            guard s.activeRoll(c.rollID) != nil else { throw StudioError.invalid }
            s.updateRollArchive(for: c.rollID, filmCamera: c.filmCamera, filmLens: c.filmLens,
                                ratedISO: c.ratedISO, rollNotes: c.rollNotes, field: c.field)
        case .processing:
            let c = try read(ProcessingCommand.self)
            guard s.activeRoll(c.rollID) != nil else { throw StudioError.invalid }
            switch c.action {
            case .set:
                guard let field = c.field else { throw StudioError.invalid }
                s.setProcessing(field, c.text ?? "", for: c.rollID)
            case .repeat: s.repeatProcessing(for: c.rollID)
            }
        case .preset, .look, .template: try catalog(name, read(CatalogCommand.self))
        case .snapshot:
            let c = try read(CatalogCommand.self)
            if c.action == .save { return try run(.saveSnapshot) }
            guard let id = c.id else { throw StudioError.invalid }
            switch c.action {
            case .apply: try run(.applySnapshot(id))
            case .update: try run(.updateSnapshot(id))
            case .rename: try run(.renameSnapshot(id))
            case .delete: try run(.deleteSnapshot(id))
            default: throw StudioError.invalid
            }
        case .analyzeStrip:
            stripRevision += 1; splitState = nil
            s.filmStripSplitDraft = nil
            try run(.split)
        case .editStrip: try editStrip(read(EditStripCommand.self))
        case .split:
            let c = try read(SplitCommand.self)
            guard c.revision == stripRevision, let draft = s.filmStripSplitDraft,
                  let splitState else { throw StudioError.invalid }
            if c.cancel == true { s.cancelFilmStripSplit() }
            else {
                guard splitState.canCommit, s.canSplitSelectedFilmStrip, draft.sourceAssetID == s.selectedAssetID,
                      Set(draft.targetSourceAssetIDs) == Set(s.filmStripSplitCandidates.map(\.id))
                else { throw StudioError.invalid }
                splitState.commit(draft, in: s)
                if s.isAnalyzingFilmStrip { publish() }
            }
        case .preferences:
            let v = try read(PreferencesCommand.self).values
            let d = platform.defaults
            if let id = v.recentCommand { return s.rememberCommand(id) }
            if v.pickSoftProof == true { s.chooseSoftProofProfile() }
            if let proof = v.softProof {
                s.setSoftProof(enabled: proof.enabled, profilePath: proof.profilePath,
                               intent: proof.intent, gamutWarning: proof.gamutWarning)
            }
            if let value = v.language { d.set(value.rawValue, forKey: "JNLLanguage") }
            if let layout = v.layout { d.set(try JSONEncoder().encode(layout), forKey: Self.layoutKey) }
            if let brush = v.brush { s.healBrushRadius = brush }
            if let sensitivity = v.sensitivity { s.dustDetectionSensitivity = min(1, max(0, sensitivity)) }
            if let value = v.appearance { d.set(value.rawValue, forKey: "JNLAppearance") }
            if let value = v.autoAdvance { d.set(value, forKey: AutoAdvance.defaultsKey) }
            if let value = v.presetPreview { d.set(value, forKey: PresetHoverPreview.defaultsKey) }
            if let value = v.convertsImports { s.convertsImports = value }
            if let value = v.balancesColour { s.balancesColour = value }
            if let value = v.keepsQuietScenes { s.keepsQuietScenes = value }
            if let value = v.showsFilmstrip { d.set(value, forKey: "JNLShowsFilmstrip") }
            if let value = v.showHistogram { d.set(value, forKey: "JNLShowHistogram"); s.showHistogram = value }
            if let scope = v.photoScope { s.photoScope = scope }
            if let sections = v.foldedSections { s.foldedSections = Set(sections) }
            if let value = v.showClipping, value != s.showsClippingOverlay { try run(.clipping) }
            if let value = v.cropGuide { s.setCropGuide(value) }
            if let value = v.exportAuthor { s.exportAuthor = String(value.prefix(LibraryStore.signatureLimit)) }
            if let value = v.exportCopyright { s.exportCopyright = String(value.prefix(LibraryStore.signatureLimit)) }
            if let value = v.dragOut { s.dragOutFormat = value }
            if let value = v.textSize { d.set(value.rawValue, forKey: InterfaceTextSize.defaultsKey) }
            if let value = v.notifies { s.notifiesWhenFinished = value }
            if let value = v.previewQuality {
                d.set(value.rawValue, forKey: PreviewQuality.defaultsKey)
                s.previewQualityDidChange()
            }
            invalidate()
        case .export:
            let c = try read(ExportCommand.self)
            let assets = c.ids.compactMap(s.asset(id:))
            guard assets.count == c.ids.count else { throw StudioError.invalid }
            if let reason = s.exportQueueProtectionNotice { throw StudioError.localized("readonly", reason) }
            let folder = try exportFolder(c.folder)
            if assets.isEmpty {
                if let problem = s.saveExportSettings(c.recipe, folder: folder) {
                    throw StudioError.localized("studio_error", problem)
                }
                publish()
                return
            }
            if s.includesLinearDNG(c.recipe) {
                guard s.isShowingExportSetup, c.ids == s.exportDraftAssets.map(\.id) else { throw StudioError.invalid }
            }
            guard s.useExportDestination(folder) else { return }
            s.exportRecipe = c.recipe.normalizedDraft
            if let policy = c.sameName { s.exportSameName = policy }
            s.enqueueExportDraft(photos: assets)
        case .queue:
            let c = try read(QueueCommand.self)
            switch c.action {
            case .cancel: if let id = c.id { s.cancelExportJob(id) } else { s.cancelPendingExports() }
            case .retry:
                guard let id = c.id else { throw StudioError.invalid }
                s.retryExportJob(id)
            case .clear: s.clearFinishedExports()
            case .retryFailed: s.retryFailedExports()
            case .moveWaiting: s.moveWaitingExports()
            case .resume: s.resumeExportQueue()
            case .follow: s.followExportNotice()
            }
        case .recover:
            switch try read(RecoverCommand.self).mode {
            case .new: s.startNewLibraryAfterLoadFailure()
            case .backup: s.restoreLibraryFromBackup()
            case .readonly: s.keepLibraryReadOnly()
            }
        }
    }

    /// Keep the chosen URL through recipe changes. Inferring a path's type
    /// again can synchronously probe a disconnected share on every keystroke.
    private func exportFolder(_ text: String) throws -> URL {
        if let folder = store.exportSetupFolder, folder.path == text { return folder }
        return try path(text)
    }

    private func path(_ text: String?) throws -> URL {
        guard let text, !text.isEmpty, !text.utf8.contains(0) else { throw StudioError.invalid }
        if text.hasPrefix("file:"), let url = URL(string: text), url.isFileURL { return url }
        return URL(fileURLWithPath: text)
    }

    private func roll(_ c: RollCommand) async throws {
        let s = store
        guard s.activeRoll(c.id) != nil else { throw StudioError.invalid }
        switch c.action {
        case .rename: try run(.renameRoll, .roll(c.id))
        case .remove: try run(.removeRoll, .roll(c.id))
        case .relink: try await s.relinkRoll(c.id, to: path(c.value))
        case .relinkAll:
            guard let targets = c.relinkTargets, !targets.isEmpty,
                  Dictionary(grouping: targets, by: \.rollID).values.allSatisfy({ $0.count == 1 }),
                  Set(targets.map(\.rollID)).isSubset(of: Set(s.activeRolls.map(\.id))) else { throw StudioError.invalid }
            await s.relinkRolls(to: Dictionary(uniqueKeysWithValues: targets.map {
                ($0.rollID, URL(fileURLWithPath: $0.folder, isDirectory: true))
            }))
        case .slide: try run(.treatAsSlide, .roll(c.id))
        case .negative: try run(.treatAsNegative, .roll(c.id))
        case .blackAndWhite: try run(.treatAsBlackAndWhite, .roll(c.id))
        case .package: try run(.packageRoll, .roll(c.id))
        case .camera, .ignore: try run(.rawPolicy(c.action == .camera ? .camera : .ignore), .roll(c.id))
        default:
            guard c.id == s.selectedAssetRoll?.id else { throw StudioError.invalid }
            switch c.action {
            case .stock:
                if c.value == "" { try run(.chooseStock(nil)) }
                else if let profile = StudioOptions.filmStocks.first(where: { $0.name == c.value }) {
                    try run(.chooseStock(profile.id))
                } else if let own = s.ownFilmStocks.first(where: { $0.name == c.value }) {
                    guard s.canPerform(.chooseStock(nil)) else { throw StudioError.invalid }
                    s.setFilmStock(own.name, for: c.id)
                } else { throw StudioError.invalid }
            case .flat: try s.importFlatFieldWithPanel(reference: path(c.value))
            case .disable, .enable: s.setFlatFieldEnabled(c.action == .enable)
            case .clear: s.removeFlatFieldWithConfirmation()
            default: throw StudioError.invalid
            }
        }
    }

    private func catalog(_ type: CommandName, _ c: CatalogCommand) throws {
        let s = store
        switch (type, c.action) {
        case (.preset, .apply):
            guard let id = c.id else { throw StudioError.invalid }
            try run(.applyPreset(id))
        case (.preset, .save): try run(.savePreset)
        case (.preset, .rename): try run(.renamePreset)
        case (.preset, .delete): try run(.deletePreset)
        case (.preset, .import), (.look, .import):
            guard let paths = c.paths, !paths.isEmpty else { throw StudioError.invalid }
            let urls = try paths.map(path)
            if type == .preset { s.importDevelopmentPresets(from: urls) }
            else { s.importColorLooks(from: urls) }
        case (.preset, .export): try run(.exportPreset)
        case (.preset, .update):
            guard let preset = s.customDevelopmentPresets.first(where: { $0.id == c.id }),
                  let asset = s.selectedAsset else { throw StudioError.invalid }
            s.activeDevelopmentPresetID = try s.saveDevelopmentPreset(named: preset.name, adjustments: asset.adjustments)?.id
        case (.look, .apply): try run(.applyLook(c.id))
        case (.look, .delete):
            guard let id = c.id, id == s.activeColorLook?.id else { throw StudioError.invalid }
            s.deleteActiveColorLookWithConfirmation()
        case (.template, .import):
            if let paths = c.paths {
                guard !paths.isEmpty, s.canPerform(.importTemplates) else { throw StudioError.invalid }
                s.importFilmStripTemplates(from: try paths.map(path))
            } else {
                try run(.importTemplates)
            }
        case (.template, .export):
            guard let id = c.id else { throw StudioError.invalid }
            try run(.exportTemplate(id))
        case (.template, .save):
            guard let splitState, s.filmStripSplitDraft != nil, c.revision == stripRevision else { throw StudioError.invalid }
            splitState.saveTemplate(in: s)
        case (.template, .delete):
            guard let id = c.id else { throw StudioError.invalid }
            try run(.deleteTemplate(id))
        default: throw StudioError.invalid
        }
    }
}
