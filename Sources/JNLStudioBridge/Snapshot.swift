import Foundation
import JNLCore
import JNLStudio

package let pasteOptions: [(String, AdjustmentSyncGroups)] = [
    ("conversion", .negativeConversion), ("tone", .tone), ("curve", .toneCurve), ("white", .whiteBalance), ("mono", .monochrome),
    ("grade", .colorGrading), ("lut", .colorLook), ("skin", .skinProtection),
    ("border", .sprocketBorder), ("masks", .localAdjustments), ("orientation", .orientation),
    ("crop", .crop), ("heal", .healSpots)
]

extension StudioBridge {
    /// The holes are drawn by the page, so a snapshot carries their outlines once.
    private func filmEdgeMountState() -> FilmEdgeMountState? {
        guard let mount = store.stageFilmEdge, let tone = store.selectedAsset?.adjustments.borderTone else { return nil }
        if let known = filmEdgeOutline, known.mount == mount, known.state.tone == tone { return known.state }
        let colors = NegativeBorderTone(rawValue: tone.rawValue) ?? .warmWhite
        func css(_ color: RGBValue) -> String {
            "rgb(" + [color.red, color.green, color.blue].map { String(Int(($0 * 255).rounded())) }.joined(separator: " ") + ")"
        }
        let holes = mount.holes.map { hole in
            "M" + hole.contour.map { String(format: "%.4f %.4f", $0.x * 100, (1 - $0.y) * 100) }.joined(separator: "L") + "Z"
        }.joined()
        let state = FilmEdgeMountState(canvas: mount.canvas, pictureFrame: mount.pictureFrame, tone: tone,
                                       film: css(colors.film), paper: css(colors.paper), holes: holes)
        filmEdgeOutline = (mount, state)
        return state
    }

    private func matchState() -> MatchState? {
        guard let session = store.match else { return nil }
        let summary = store.matchSummaryMessage
        return MatchState(
            reference: session.reference, brightness: session.brightness, colour: session.colour, strength: session.strength,
            changes: session.pending == 0 ? session.changes.count : 0, summary: summary.text, summaryParts: summary.parts,
            frames: session.frames.map { frame in
                let label = store.matchLabelMessage(frame)
                return MatchFrameState(
                    id: frame.id, status: session.status(frame), label: label.text, labelParts: label.parts,
                    picture: session.full(frame).map { "\($0.exposure),\($0.temperature),\($0.tint)" }
                )
            }
        )
    }

    private func autoLevelState() -> AutoLevelState? {
        guard let session = store.level else { return nil }
        return AutoLevelState(
            title: session.title, leftOut: session.leftOut, reference: session.reference,
            frames: session.frames.map { frame in
                let reading = session.reading(frame)
                return LevelFrameState(
                    id: frame.id, status: session.status(frame), turn: reading.map { $0.degrees - frame.current },
                    current: frame.current, reference: reading?.reference, isIncluded: session.isIncluded(frame),
                    lines: store.levelLines(frame).map { .init(x1: $0.start.x, y1: $0.start.y, x2: $0.end.x, y2: $0.end.y) }
                )
            }
        )
    }

    private func scanWarnings() -> [String: [ScanWarning]]? {
        guard !store.scanWarnings.isEmpty else { return nil }
        var result: [String: [ScanWarning]] = [:]
        for asset in store.rolls.lazy.flatMap(\.assets) {
            let warnings = store.scanWarnings(of: asset)
            if !warnings.isEmpty { result[asset.id.uuidString] = warnings }
        }
        return result.isEmpty ? nil : result
    }

    private func rollExposureHints() -> [String: String]? {
        let language = platform.defaults.string(forKey: "JNLLanguage"), revision = store.exposureHintRevision
        if let known = exposureHints, known.language == language, known.revision == revision { return known.values }
        let messages = store.exposureHintMessages()
        let values = messages.isEmpty ? nil : Dictionary(uniqueKeysWithValues: messages.map { ($0.key.uuidString, $0.value.text) })
        exposureHints = (language, revision, values)
        return values
    }

    private func fixedDustState() -> FixedDustState? {
        guard let session = store.fixedDust else { return nil }
        let summary = store.fixedDustSummaryMessage
        return FixedDustState(
            title: session.title, phase: session.phase, seen: session.seen, total: session.total,
            summary: summary.text, summaryParts: summary.parts,
            aspect: session.aspect,
            finds: session.finds.map { find in
                .init(id: find.id, path: find.path, radius: find.radius, photos: find.photos, isIncluded: find.isIncluded)
            },
            changes: session.changes
        )
    }


    private func tetherState() -> TetherState? {
        guard store.tetherDraft != nil || store.tether != nil else { return nil }
        return TetherState(
            settings: store.tetherSettings, autoExports: store.tetherAutoExports,
            recipeName: ExportPlan.suggestedName(for: store.exportRecipe),
            destination: store.exportDestinationFolder?.path, exportProblem: store.tetherExportProblem,
            draft: store.tetherDraft.map {
                .init(folder: $0.folder?.path, problem: $0.problem, existing: $0.existing, includesExisting: $0.includesExisting,
                      roll: $0.roll?.name, usesRoll: $0.usesRoll, name: $0.name, canStart: $0.canStart)
            },
            session: store.tether.map { session in
                .init(folder: session.folder.path, roll: store.tetherRollName, status: session.status, received: session.received,
                      unseen: session.unseen, failures: session.failures.map { .init(filename: $0.filename, reason: $0.reason) },
                      exported: session.exports.exported, exportFailed: session.exports.failed,
                      outdated: store.staleTetherExports.count, stopped: session.exports.stopped,
                      warnings: store.tetheredWarnings.isEmpty ? nil : store.tetheredWarnings)
            }
        )
    }

    private func recipeState() -> RecipeState? {
        guard let session = store.recipe else { return nil }
        let shared = store.sharedRecipe
        return RecipeState(
            mode: session.mode, revision: session.revision, assetID: session.assetID,
            name: session.mode == .share ? session.name : shared?.name ?? "",
            note: session.mode == .share ? session.note : shared?.note ?? "",
            rollStock: store.recipeFilmStock, includesFilmStock: session.includesFilmStock, filmStock: shared?.filmStock ?? "",
            values: store.recipeLines.map { .init(title: $0.title.parts, value: $0.value.parts) },
            link: store.recipeLink, isRead: session.opened != nil, failure: session.failure?.parts, isBusy: session.isBusy,
            lacksColorLook: store.recipeLacksColorLook, isForAnotherFilm: store.recipeIsForAnotherFilm,
            canApply: store.canApplyRecipe, file: session.file?.path, preset: session.preset
        )
    }

    func missingLook(for asset: FilmAsset) -> Bool {
        asset.adjustments.rendered.colorLookID != nil && store.colorLook(for: asset) == nil
    }

    private func albumSuggestions(for album: SmartAlbum) -> [String: [String]] {
        var result = [String: [String]]()
        for field in Set(album.rules.map(\.field)) where field.isText {
            result[field.rawValue] = store.albumSuggestions(for: field)
        }
        return result
    }

    func snapshot() -> StudioState {
        let s = store
        var counts = [
            "allPhotos": s.allAssetCount, "recentImports": s.recentImportCount, "recentlyEdited": s.editedCount,
            "favorites": s.favoriteCount, "unconverted": s.unconvertedCount, "missingOriginals": s.missingOriginalCount,
            "trash": s.trashCount
        ]
        for id in s.smartAlbums.map(\.id) + s.photoAlbums.map(\.id) { counts[id.uuidString] = s.photoCount(ofAlbum: id) }
        var density = [String: DensityStatus]()
        var revisions = [String: Int]()
        var metadata = [String: ImageMetadata]()
        var missing = [UUID]()
        var changed = [UUID]()
        var degraded = [String: String]()
        for roll in s.rolls {
            counts[roll.id.uuidString] = roll.assets.lazy.filter { $0.trashedAt == nil }.count
            for asset in roll.assets {
                if s.isSourceMissing(asset) { missing.append(asset.id) }
                if s.exportState(of: asset) == .changed { changed.append(asset.id) }
                let id = asset.id.uuidString
                revisions[id] = renderRevision(for: asset)
                if s.previewAssetID == asset.id {
                    var tags = s.metadata
                    // Missing tags have native display placeholders. Send the absence
                    // to the web host so it can label them in its current language.
                    let signature = tags.flatFieldCaptureSignature
                    if signature.camera == nil { tags.camera = "" }
                    if signature.lens == nil { tags.lens = "" }
                    metadata[id] = tags
                    degraded[id] = s.previewMissingStep
                } else {
                    metadata[id] = ImageMetadata(pixelWidth: max(1, asset.originalFileInfo?.width ?? 1),
                                                 pixelHeight: max(1, asset.originalFileInfo?.height ?? 1)).oriented(for: asset)
                }
                if missingLook(for: asset) { degraded[id] = "LUT" }
            }
        }
        if fingerprints.count > revisions.count || fingerprints.keys.contains(where: { revisions[$0.uuidString] == nil }) {
            fingerprints = fingerprints.filter { revisions[$0.key.uuidString] != nil }
        }
        if let id = s.selectedAssetID, let p = s.activeDensityProfile {
            let source = s.filmAnalysis?.densityStatistics?.maximumDensitySource
            density[id.uuidString] = .init(filmBaseOrigin: p.filmBaseOrigin,
                maximumSource: s.densityInspector.rollWhite ? .roll : p.usesManualMaximumDensity ? .manual : source == .neutralHighlight ? .neutralHighlight
                    : source == .chromaLimited ? .limited : .automatic,
                densityRange: p.densityRange, legacyFallback: !p.isValid,
                staleReferences: s.densityReferencesNeedFlatFieldResampling || s.neutralWhiteBalanceNeedsFlatFieldResampling,
                sharedRange: s.densityInspector.sharedRange)
        }
        var strips = [String: FilmStripSegmentation]()
        if let draft = s.filmStripSplitDraft, draft.automaticSegmentation.hasUsableFrames {
            strips[draft.sourceAssetID.uuidString] = draft.automaticSegmentation
        }
        let defaults = platform.defaults
        let prefs = Preferences(language: InterfaceLanguage(rawValue: defaults.string(forKey: "JNLLanguage") ?? ""),
            appearance: Appearance(rawValue: defaults.string(forKey: "JNLAppearance") ?? "") ?? .dark,
            autoAdvance: defaults.bool(forKey: AutoAdvance.defaultsKey), previewQuality: PreviewQuality.current(in: defaults),
            showsFilmstrip: defaults.bool(forKey: "JNLShowsFilmstrip"), showHistogram: s.showHistogram,
            photoScope: s.photoScope, foldedSections: DevelopmentSection.allCases.filter(s.foldedSections.contains),
            showClipping: s.showsClippingOverlay,
            brush: s.healBrushRadius, sensitivity: s.dustDetectionSensitivity,
            layout: defaults.data(forKey: Self.layoutKey).flatMap { try? JSONDecoder().decode(WorkspaceLayout.self, from: $0) },
            presetPreview: PresetHoverPreview.isOn(in: defaults), convertsImports: s.convertsImports,
            balancesColour: s.balancesColour, keepsQuietScenes: s.keepsQuietScenes,
            exportAuthor: s.exportAuthor.isEmpty ? nil : s.exportAuthor, exportCopyright: s.exportCopyright.isEmpty ? nil : s.exportCopyright,
            dragOut: s.dragOutFormat == .share ? nil : s.dragOutFormat,
            textSize: InterfaceTextSize.current(in: defaults) == .standard ? nil : .current(in: defaults),
            editor: s.externalEditorName, notifies: s.notifiesWhenFinished ? nil : false,
            softProof: s.softProofPreferences())
        let protection: Protection? = s.libraryLockMessage != nil ? .locked : s.libraryLoadFailure != nil ? .damaged
            : s.isLibraryWriteProtected ? .readonly : s.hasFailedWrites ? .saveFailed : nil
        let picture = s.pictureMap(whole: false)
        let crop = s.previewAssetID == s.selectedAssetID ? s.cropFramePixelSize : nil
        return StudioState(bridgeVersion: bridgeVersion, revision: revision,
            picture: picture, wholePicture: s.pictureMap(whole: true),
            cropGuide: s.cropGuide, cropGuideLines: s.spatialEditingMode == .crop ? s.cropGuideLines : nil,
            nearCropFormat: crop == nil ? nil : s.nearCropFormat,
            cropWidth: crop.map { Int($0.width) }, cropHeight: crop.map { Int($0.height) },
            histogram: picture != nil && s.previewAssetID == s.selectedAssetID && s.showHistogram ? s.histogram : nil,
            healProposals: s.selectedAsset?.adjustments.resolvedHealSpots.filter(\.needsReview).map(\.id),
            stripRevision: s.filmStripSplitDraft != nil ? stripRevision : nil,
            density: density, stripReady: s.filmStripSplitDraft?.sourceAssetID,
            stripLayout: stripLayout(), stripAnalyses: strips,
            rolls: s.rolls, missingOriginals: missing, renamedFolderOffer: s.renamedFolderOffer, changedExports: changed, degraded: degraded, scanWarnings: scanWarnings(), rollExposureHints: rollExposureHints(), renderRevisions: revisions, metadata: metadata,
            selectedAssetID: s.selectedAssetID, selectedAssetIDs: s.selectedAssets.map(\.id),
            selectedRollID: s.selectedRollID, selectedSection: s.selectedSection, searchText: s.searchText,
            shortcutOverrides: s.shortcutOverrides, shortcutIssue: s.shortcutIssue?.parts,
            rollList: s.rollList, selectedAlbumID: s.selectedAlbumID, smartAlbums: s.smartAlbums,
            albumEditRefusal: s.albumEditRefusal?.parts,
            photoAlbums: s.photoAlbums.map { .init(id: $0.id, name: $0.name, holds: s.albumHoldsSelection($0)) },
            albumOrder: s.showsAlbumOrder ? true : nil,
            albumDraft: s.albumDraft.map { draft in
                .init(album: draft.album, isNew: draft.isNew, count: s.photos(in: draft.album).count, canSave: s.canSaveAlbumDraft,
                      suggestions: albumSuggestions(for: draft.album), leftOut: draft.leftOut)
            },
            yearbook: s.yearbook, renameDraft: s.renameDraft, moveDraft: s.moveDraft, stockDraft: s.stockDraft, newPhotosDraft: s.newPhotosDraft,
            threeLightDraft: s.threeLightDraft, threeLightRefusal: s.threeLightRefusal?.parts,
            exposureBracketDraft: s.exposureBracketDraft, exposureBracketRefusal: s.exposureBracketRefusal?.parts, rollHistory: s.rollHistory,
            filmStocks: s.filmStockChoices,
            processingSource: s.selectedAssetRoll.flatMap { s.processingSource(for: $0.id)?.name }, releaseNotes: s.releaseNotes,
            libraryFilter: s.libraryFilter, sortOrder: s.sortOrder, filteredAssets: s.filteredAssets.map(\.id),
            counts: counts, preferences: prefs, developmentPresets: s.allDevelopmentPresets,
            filmStripTemplates: s.allFilmStripTemplates, colorLooks: s.customColorLooks.map(LookSummary.init),
            activeDevelopmentPresetID: s.activeDevelopmentPresetID,
            pasteGroups: pasteOptions.compactMap { s.pasteGroups.contains($0.1) ? $0.0 : nil },
            linkDevelopment: s.linkDevelopment, presetAmount: s.presetAmount, editHistory: s.editHistory, editPosition: s.editPosition,
            undoTarget: history.undoTarget?.parts, redoTarget: history.redoTarget?.parts,
            canUndo: history.canUndo, canRedo: history.canRedo, adjustmentClipboard: s.adjustmentClipboard,
            lastDevelopedID: s.lastDevelopedPhoto?.id, printer: s.printer, testStrip: s.testStrip,
            exportDraftIDs: s.isShowingExportSetup ? s.exportDraftAssets.map(\.id) : nil,
            exportDateNotice: s.isShowingExportSetup ? s.exportDateNotice.parts : nil,
            exportSetupReason: s.isShowingExportSetup ? s.exportSetupReason?.parts : nil,
            previousExportSummary: s.previousExportSummary,
            exportSkipped: s.isShowingExportSetup && !s.exportDraftSkipped.ids.isEmpty ? s.exportDraftSkipped : nil,
            exportSameName: s.exportSameName, exportPreflight: s.exportPreflight,
            exportProof: s.exportProof, exportProofBlock: s.isShowingExportSetup ? s.exportProofBlock : nil,
            exportProofEstimate: s.exportProofEstimate,
            exportRecipe: s.exportRecipe, exportPlans: s.exportPlans, exportDestinationFolder: (s.exportSetupFolder ?? platform.defaultExportFolder)?.path ?? "",
            exportSettingsFolder: s.exportSettingsFolder?.path,
            exportJobs: s.exportJobs.map(JobSummary.init),
            contactSheet: s.contactSheet.map {
                .init(count: $0.assetIDs.count, title: $0.title, revision: $0.previewRevision, printed: $0.printed,
                      files: $0.files.map(\.path), sent: $0.sent?.parts)
            },
            contactSheetRecipe: s.contactSheetRecipe,
            photoPrint: s.photoPrint.map {
                let paper = s.printerPaper
                let sequence = $0.sequence.map { draft in
                    let size = draft.layout
                    return FrameSequenceState(token: draft.token, order: draft.order, revision: draft.revision,
                        settings: draft.settings, prepared: draft.prepared, preparing: draft.preparing, canUndo: draft.canUndo,
                        width: size?.width, height: size?.height, problem: draft.problem?.parts,
                        exportBlock: s.exportQueueProtectionNotice?.parts)
                }
                return .init(sequence: sequence, sequenceBlock: s.sequenceBlock?.parts, count: $0.assetIDs.count,
                             offline: $0.offline, undeveloped: $0.undeveloped, printed: $0.printed,
                             paper: paper.title, width: paper.width, height: paper.height)
            },
            photoPrintSettings: s.photoPrintSettings, sequenceExportProgress: s.sequenceExportProgress,
            webAlbum: s.webAlbum.map {
                .init(photos: Array($0.assetIDs.prefix(24)), count: $0.assetIDs.count, leftOut: $0.leftOut, title: $0.title,
                      details: $0.details, note: $0.note, written: $0.written, file: $0.file?.path)
            },
            webAlbumRecipe: s.webAlbumRecipe, recipe: recipeState(),
            consistency: s.consistency.map {
                .init(rollID: $0.rollID, report: $0.report, notes: s.consistencyNotes.map(\.parts), pending: $0.pending, withoutWhite: $0.withoutWhite,
                      range: .init(isOn: $0.range.isOn, shared: $0.range.shared, alone: $0.range.alone,
                                   refusal: s.sharedRangeRefusal(ofRoll: $0.rollID)?.parts),
                      whiteSource: $0.whiteSource,
                      matchRefusal: s.consistencyMatchRefusal?.parts, current: s.consistencyFrame,
                      lights: $0.lights.map {
                          .init(groups: $0.groups, ungrouped: $0.ungrouped, note: s.lightNote?.parts ?? [],
                                selected: s.selectedLightGroup, matchRefusal: s.lightMatchRefusal?.parts)
                      })
            },
            failures: !s.isShowingBatchFailures ? nil : s.batchFailures.map { failures in
                .init(work: failures.work, photos: s.openBatchFailures.map { .init(id: $0.id, filename: $0.filename, reason: $0.reason.parts) })
            },
            densitometer: !s.showsDensitometer ? nil : .init(
                isReady: s.isDensitometerReady, zones: s.densitometer.zones, zone: s.densitometer.zone,
                spots: s.densitometerSpots.map { .init(id: $0.id, x: $0.point.x, y: $0.point.y, reading: $0.reading) },
                range: s.densitometerRange, base: s.densitometerBase?.origin
            ),
            castView: s.isCastViewOn ? true : nil,
            paperAdvice: s.paperAdvice?.parts,
            negative: s.negativeReport.map {
                .init(status: $0.status, verdict: $0.health?.verdict, summary: $0.summary.parts,
                      thinnest: $0.health?.thinnest, densest: $0.health?.densest, bareShare: $0.health?.bareShare,
                      roll: $0.roll?.parts, unmeasured: $0.unmeasured, pending: $0.pending,
                      lines: s.negativeReportLines.map(\.parts), isOpen: s.showsNegativeHealth)
            },
            filmEdge: s.selectedAssetRoll.map { roll in
                .init(measurement: s.filmEdgeMeasurement, sourceAssetID: roll.filmEdgeSource?.assetID,
                      sourceFormat: roll.filmEdgeSource?.format, blocked: s.filmEdgeBlock?.rawValue,
                      sourceAvailable: s.filmEdgeSourceAvailable, candidates: s.selectedAsset?.wantsRollEdge == true ? s.filmEdgeCandidates.map(\.id) : [])
            },
            filmEdgeMount: filmEdgeMountState(),
            printMap: s.printMap.map {
                .init(assetID: $0.assetID, lines: $0.lines.map { .init(action: $0.action.parts, time: $0.time.parts) },
                      revision: $0.revision, isBusy: $0.isBusy, file: $0.file?.path)
            },
            printMapSettings: s.printMapSettings,
            autoLevel: autoLevelState(),
            copyCheck: s.copyCheck,
            lightCheck: s.lightCheck,
            fixedDust: fixedDustState(),
            whiteSource: s.whiteSource.map { panel in
                let summary = s.whiteSourceSummaryMessage
                return WhiteSourceState(
                    title: panel.title, current: panel.current,
                    choices: panel.choices.map {
                        .init(id: $0.id, name: $0.white.name, filmStock: $0.filmStock, frames: $0.white.frames,
                              hasSameStock: $0.hasSameStock, hasSameCamera: $0.hasSameCamera)
                    },
                    selected: panel.selected, isSearching: panel.isSearching, samples: panel.samples, changes: panel.changes,
                    summary: summary.text, summaryParts: summary.parts
                )
            },
            retakes: s.retakes,
            scanRigs: s.scanRigPanel.map { panel in
                ScanRigState(items: s.scanRigs.items.map {
                    RigSummary(id: $0.id, name: $0.name, policy: $0.policy, turns: $0.turns, flipped: $0.flipped,
                               flat: $0.profile?.sourceFilename, created: $0.profile?.createdAt, preset: $0.preset?.name,
                               presetKey: $0.preset.flatMap { $0.isBuiltIn ? StudioOptions.presetKeys[$0.id] : nil })
                }, defaultID: s.scanRigs.defaultID, target: s.rigTarget?.name, canSave: s.canSaveRig, canApply: s.canApplyRig,
                canEdit: s.canManageRigs, full: s.scanRigs.items.count >= ScanRigCatalog.limit, progress: panel.progress)
            },
            defaultRigName: s.scanRigs.current?.name,
            match: matchState(),
            fade: s.fade.map { session in
                let summary = s.fadeSummaryMessage
                return FadeState(phase: session.phase, summary: summary.text, summaryParts: summary.parts,
                                 strength: session.strength, isBusy: session.isBusy, group: s.fadeGroup.count,
                                 isSelection: s.selectedAssets.count > 1, targets: s.fadeTargets.count)
            },
            greyPair: s.greyPair.map { session in
                let summary = s.greyPairSummaryMessage
                return GreyPairState(points: session.points, dark: session.darkIndex, summary: summary.text,
                                     summaryParts: summary.parts, isRefused: session.refusal != nil, targets: s.greyPairTargets.count)
            },
            tether: tetherState(),
            frameLog: s.frameLog.map {
                .init(rollID: $0.rollID, rows: s.frameLogRows, numbering: $0.numbering, preview: $0.preview,
                      isReading: $0.isReading, notice: $0.notice?.parts, isWarning: $0.isWarning)
            },
            record: s.selectedAsset.map { asset in
                .init(values: FrameRecordField.allCases.map { asset.record?.text($0) ?? "" }, exposureValue: s.selectedExposureValue)
            },
            lightbox: s.lightbox.flatMap { session in
                guard let position = s.lightboxPosition, let asset = s.selectedAsset else { return nil }
                return .init(viewID: session.viewID, survey: session.isSurvey ? s.lightboxPhotos : nil,
                             surveySizes: session.isSurvey ? s.lightboxPhotos.map {
                                 let size = s.finishedPixelSize(of: $0) ?? CGSize()
                                 return .init(width: Int(size.width), height: Int(size.height))
                             } : nil, isPlaying: session.isPlaying, showsOriginal: session.showsOriginal, position: position, count: s.lightboxPhotos.count,
                             details: s.lightboxDetails(for: asset), mark: session.mark)
            }, lightboxSettings: s.lightboxSettings,
            videoExport: s.videoExport.map { .init(phase: $0.phase, progress: $0.progress, output: $0.output, error: $0.error,
                                                   count: $0.count, settings: $0.settings) },
            secondDisplay: secondDisplayState(), queuePaused: s.isExportQueuePaused,
            queueProblem: s.exportPauseNotice?.parts,
            batch: s.isBatchRunning ? s.batchState : nil, sharing: s.sharePreparation, draggingOut: s.isDraggingOut ? true : nil, maskHint: s.showsMaskHint ? true : nil,
            firstRollHint: s.firstRollHint, firstRollReviewCount: s.firstRollReviewCount, libraryFolderURL: s.libraryFolderURL,
            interruptedImport: s.isLibraryWriteProtected || s.isImporting ? nil : s.interruptedImport,
            recoveryBackupDate: s.libraryRecoveryInfo?.backupDate, archive: s.archive, libraryCheck: s.libraryCheck,
            backupDate: s.backupStatus.date, protection: protection,
            backupWarning: s.backupStatus.warning != nil,
            update: updater?.readyUpdate == nil || update == .checking ? update : .ready,
            updateFailure: updateFailure, restartBlocked: s.blocksUpdateRestart,
            version: hello.version, availableVersion: updater?.readyUpdate?.manifest.version ?? "",
            enabledCommands: s.commands.filter { s.canPerform($0, updatesEnabled: updater?.canCheck == true) }.map(\.id))
    }
}

extension StudioState {
    /// Keep one copy-on-write baseline per connection. Roll header or
    /// membership changes rebase the client, so indices never cross a
    /// reorder, an undo that replaces a roll, or a navigation.
    func delta(from old: StudioState) -> StateDelta? {
        guard rolls.count == old.rolls.count else { return nil }
        var changes = [AssetReplacement]()
        for r in rolls.indices {
            var before = old.rolls[r], after = rolls[r]
            let previous = before.assets, current = after.assets
            before.assets = []
            after.assets = []
            guard before == after, previous.count == current.count else { return nil }
            for i in current.indices {
                // The client restores review flags missing in older catalogs
                // from the selected frame's proposal list on selection.
                let selected = current[i].id == selectedAssetID && old.selectedAssetID != selectedAssetID
                guard previous[i] != current[i] || selected else { continue }
                guard previous[i].id == current[i].id else { return nil }
                changes.append(.init(roll: r, index: i, asset: current[i]))
            }
        }
        var state = self
        state.rolls = []
        // A sibling can change the roll base without replacing this asset.
        state.renderRevisions = renderRevisions.filter { old.renderRevisions[$0.key] != $0.value }
        state.metadata = metadata.filter { old.metadata[$0.key] != $0.value }
        let reuseFilter = filteredAssets == old.filteredAssets
        let reuseMissing = missingOriginals == old.missingOriginals
        if reuseFilter { state.filteredAssets = [] }
        if reuseMissing { state.missingOriginals = [] }
        return StateDelta(baseRevision: old.revision, state: state, replacements: changes,
                          reuseFilter: reuseFilter, reuseMissing: reuseMissing)
    }
}

private extension StudioBridge {
    func secondDisplayState() -> SecondDisplayState {
        let s = store, photos = s.secondDisplayPhotos, settings = s.secondDisplaySettings
        let single = settings.content == .lightbox && photos.count == 1 ? photos.first.flatMap { s.asset(id: $0) } : nil
        return SecondDisplayState(
            displays: s.otherDisplays, content: settings.content,
            displayID: s.secondDisplay?.displayID ?? settings.displayID, isOpen: s.secondDisplay != nil,
            isLocked: s.secondDisplayLock != nil, photos: photos, details: single.map(s.lightboxDetails))
    }
}
