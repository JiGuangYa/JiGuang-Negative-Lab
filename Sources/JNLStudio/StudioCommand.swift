import Foundation
import JNLCore

/// Payloads are typed, so ratings, labels, crop ratios, preset identifiers
/// and orientation policies cannot be confused when crossing the UI boundary.
package enum StudioCommand: Hashable, Sendable {
    case importPhotos
    case cancelImport
    case lightCheck
    case retakes
    case scanRigs
    case cancelShare
    /// Starts or ends taking photos in from a folder.
    case tether
    case exportSelection
    case exportPrevious
    /// Photos that were changed since they were exported.
    case reexportChanged
    case exportQueue
    case contactSheet
    /// The selected photos on a printer, one to a page.
    case printPhotos
    case composeFrames
    /// Pages and pictures for any browser.
    case webAlbum
    /// The table with the exposure notes of a roll.
    case frameLog
    /// Smart albums are edited from the sidebar, or the one that is open.
    case newAlbum
    case editAlbum
    case deleteAlbum
    /// Albums filled by hand: an empty one, one with the selected photos.
    case newPhotoAlbum, albumFromSelection, renameAlbum, removeFromAlbum
    /// The selected photos in or out of an album.
    case toggleAlbum(UUID)
    /// Where the selected photos go in the order of the open album.
    case arrange(AlbumStep)
    /// What was shot, on which film and with which camera.
    case yearbook, renameFiles
    /// To another roll; the photo and all after it to a new one.
    case moveToRoll, splitRoll, goToRoll
    case recoverLibrary
    case backupNow, restoreArchive, cancelArchive
    case copy
    /// The finished photos, for other programs.
    case copyPhotos
    case externalEdit
    /// Joins overlapping shots of one frame.
    case stitch
    /// Review original exposures of the same negative under three lights.
    case threeLight
    /// Combine two or three captures of one negative at different exposure.
    case exposureBracket
    case paste
    case selectivePaste
    /// The settings of the photo that was developed last.
    case reuse
    case inspector
    case filmstrip
    case actualPixels
    case previous
    case next
    /// One row of the contact sheet up or down.
    case previousRow
    case nextRow
    case selectAll
    case deselect
    case search, palette
    /// The rolls of the sidebar.
    case filterRolls, groupRolls(RollGrouping)
    case rate(Int)
    case label(FilmColorLabel)
    case favorite
    case split
    case virtualCopy
    case lock
    case reveal
    case restore
    /// A removed roll, with the photos that went to the trash along with it.
    case restoreRoll
    case emptyTrash
    case trash
    case convert
    /// Reversal film or a negative, for the selection or a whole roll.
    case treatAsSlide, treatAsNegative, treatAsBlackAndWhite
    case reset
    case neutralBalance
    /// Against the cast of the roll; white by the density range of the roll.
    case autoBalance, rollHeadroom, matchReference, greyPair, restoreFade
    case addMask
    case heal
    case detectDust
    case finishEditing
    case savePreset
    case importPresets
    case shareRecipe
    case importRecipe
    case exportPreset
    case renamePreset
    case deletePreset
    case reanalyze
    case editAperture
    case automaticAperture
    case batch
    case cancelBatch
    case compare
    case rotateLeft
    case rotateRight
    case flip
    case level
    /// The photo in view, or a look at the selected ones; a whole roll.
    case autoLevel, levelRoll, rollWhites
    /// One film base and density range for the roll; the selected photos
    /// without it.
    case sharedRange, ownRange, whiteSource
    /// Dust that lies at the same place of every scan.
    case fixedDust
    /// Straightens by the edges of the exposed frame and cuts along them.
    case fitFrame
    case resetGeometry
    case crop
    case cropRatio(CropAspectPreset)
    case resetCrop
    /// The lines over the crop; nil takes the next kind.
    case cropGuide(CropGuide?)
    case calibrate
    case shortcuts, whatsNew, revealLog
    /// The manual, in a window on macOS and in a sheet on Windows.
    case guide
    case revealLibrary
    case histogram
    case overlay
    case clipping
    /// Faint casts at four times their strength.
    case castView
    /// How well the negative itself was exposed.
    case negativeHealth
    case densitometer
    case consistency
    case lightbox, survey
    /// The second view of the consistency panel.
    case lightGroups
    case slideshow
    case lightboxBackdrop
    case lightboxDetails
    case secondDisplay
    case secondDisplayOn(String)
    case secondDisplayContent(SecondDisplayContent)
    case secondDisplayLock
    case loupeScale
    case compareWipe
    case compareSideBySide
    case saveSnapshot
    case applySnapshot(UUID)
    case compareSnapshot(UUID)
    case updateSnapshot(UUID)
    case renameSnapshot(UUID)
    case deleteSnapshot(UUID)
    case applyPreset(UUID)
    case chooseStock(String?)
    case applyLook(UUID?)
    case applyTemplate(UUID)
    case importTemplates
    case exportTemplate(UUID)
    case deleteTemplate(UUID)
    case first
    case last
    case zoom
    case cropOrientation
    /// Puts the crop back to where it was when the tool was opened.
    case cancelCrop
    /// Moves the crop by small steps.
    case nudgeCrop(dx: Int, dy: Int)
    case brushSmaller
    case brushLarger
    case removeSpot
    case findOriginals
    case relinkPhoto
    case importRoll
    case rawPolicy(RAWOrientationPolicy)
    case convertRoll
    case exportRoll
    /// The whole roll in one file, for another computer or the archive.
    case packageRoll
    case renameRoll
    case relinkRoll
    /// The film of a roll, also one that is not in the list.
    case filmStock
    case rollHistory
    case findNewPhotos
    case revealRoll
    case removeRoll
    /// The keys of a lab printer, and what each of them does.
    case printerKeys
    /// The photo nine times, each a step further.
    case testStrip
    case burnEdges
    /// Where to dodge and burn under an enlarger.
    case printMap
    case fineTune(FineTuneControl, up: Bool)
    case clearFilter
    case undo
    case redo
    case sidebar
    /// Hides every panel around the photo until it is chosen again.
    case photoOnly
    case settings
    case checkUpdates

    private var action: String {
        switch self {
        case .importPhotos: "importPhotos"
        case .cancelImport: "cancelImport"
        case .lightCheck: "lightCheck"
        case .retakes: "retakes"
        case .scanRigs: "scanRigs"
        case .cancelShare: "cancelShare"
        case .tether: "tether"
        case .exportSelection: "exportSelection"
        case .exportPrevious: "exportPrevious"
        case .reexportChanged: "reexportChanged"
        case .exportQueue: "exportQueue"
        case .contactSheet: "contactSheet"
        case .printPhotos: "printPhotos"
        case .composeFrames: "composeFrames"
        case .webAlbum: "webAlbum"
        case .frameLog: "frameLog"
        case .newAlbum: "newAlbum"
        case .editAlbum: "editAlbum"
        case .deleteAlbum: "deleteAlbum"
        case .newPhotoAlbum: "newPhotoAlbum"
        case .albumFromSelection: "albumFromSelection"
        case .renameAlbum: "renameAlbum"
        case .removeFromAlbum: "removeFromAlbum"
        case .toggleAlbum: "toggleAlbum"
        case .arrange(let step): "arrange." + step.rawValue
        case .yearbook: "yearbook"
        case .renameFiles: "renameFiles"
        case .moveToRoll: "moveToRoll"
        case .splitRoll: "splitRoll"
        case .goToRoll: "goToRoll"
        case .backupNow: "backupNow"
        case .restoreArchive: "restoreArchive"
        case .cancelArchive: "cancelArchive"
        case .recoverLibrary: "recoverLibrary"
        case .copy: "copy"
        case .copyPhotos: "copyPhotos"
        case .externalEdit: "externalEdit"
        case .stitch: "stitch"
        case .threeLight: "threeLight"
        case .exposureBracket: "exposureBracket"
        case .paste: "paste"
        case .selectivePaste: "selectivePaste"
        case .reuse: "reuse"
        case .inspector: "inspector"
        case .filmstrip: "filmstrip"
        case .actualPixels: "actualPixels"
        case .previous: "previous"
        case .next: "next"
        case .previousRow: "previousRow"
        case .nextRow: "nextRow"
        case .selectAll: "selectAll"
        case .deselect: "deselect"
        case .search: "search"
        case .palette: "palette"
        case .filterRolls: "filterRolls"
        case .groupRolls(let grouping): "groupRolls." + grouping.rawValue
        case .rate: "rate"
        case .label: "label"
        case .favorite: "favorite"
        case .split: "split"
        case .virtualCopy: "virtualCopy"
        case .lock: "lock"
        case .reveal: "reveal"
        case .restore: "restore"
        case .restoreRoll: "restoreRoll"
        case .emptyTrash: "emptyTrash"
        case .trash: "trash"
        case .convert: "convert"
        case .treatAsSlide: "treatAsSlide"
        case .treatAsNegative: "treatAsNegative"
        case .treatAsBlackAndWhite: "treatAsBlackAndWhite"
        case .reset: "reset"
        case .neutralBalance: "neutralBalance"
        case .autoBalance: "autoBalance"
        case .rollHeadroom: "rollHeadroom"
        case .matchReference: "matchReference"
        case .greyPair: "greyPair"
        case .restoreFade: "restoreFade"
        case .addMask: "addMask"
        case .heal: "heal"
        case .detectDust: "detectDust"
        case .finishEditing: "finishEditing"
        case .savePreset: "savePreset"
        case .importPresets: "importPresets"
        case .shareRecipe: "shareRecipe"
        case .importRecipe: "importRecipe"
        case .exportPreset: "exportPreset"
        case .renamePreset: "renamePreset"
        case .deletePreset: "deletePreset"
        case .reanalyze: "reanalyze"
        case .editAperture: "editAperture"
        case .automaticAperture: "automaticAperture"
        case .batch: "batch"
        case .cancelBatch: "cancelBatch"
        case .compare: "compare"
        case .rotateLeft: "rotateLeft"
        case .rotateRight: "rotateRight"
        case .flip: "flip"
        case .level: "level"
        case .autoLevel: "autoLevel"
        case .fitFrame: "fitFrame"
        case .levelRoll: "levelRoll"
        case .rollWhites: "rollWhites"
        case .sharedRange: "sharedRange"
        case .ownRange: "ownRange"
        case .whiteSource: "whiteSource"
        case .fixedDust: "fixedDust"
        case .resetGeometry: "resetGeometry"
        case .crop: "crop"
        case .cropRatio: "cropRatio"
        case .cropGuide: "cropGuide"
        case .resetCrop: "resetCrop"
        case .calibrate: "calibrate"
        case .shortcuts: "shortcuts"
        case .guide: "guide"
        case .whatsNew: "whatsNew"
        case .revealLog: "revealLog"
        case .revealLibrary: "revealLibrary"
        case .histogram: "histogram"
        case .overlay: "overlay"
        case .clipping: "clipping"
        case .castView: "castView"
        case .negativeHealth: "negativeHealth"
        case .densitometer: "densitometer"
        case .consistency: "consistency"
        case .lightGroups: "lightGroups"
        case .lightbox: "lightbox"
        case .survey: "survey"
        case .slideshow: "slideshow"
        case .lightboxBackdrop: "lightboxBackdrop"
        case .lightboxDetails: "lightboxDetails"
        case .secondDisplay: "secondDisplay"
        case .secondDisplayOn: "secondDisplayOn"
        case .secondDisplayContent(let content): "secondDisplayContent." + content.rawValue
        case .secondDisplayLock: "secondDisplayLock"
        case .loupeScale: "loupeScale"
        case .compareWipe: "compareWipe"
        case .compareSideBySide: "compareSideBySide"
        case .saveSnapshot: "saveSnapshot"
        case .applySnapshot: "applySnapshot"
        case .compareSnapshot: "compareSnapshot"
        case .updateSnapshot: "updateSnapshot"
        case .renameSnapshot: "renameSnapshot"
        case .deleteSnapshot: "deleteSnapshot"
        case .applyPreset: "applyPreset"
        case .chooseStock: "chooseStock"
        case .applyLook: "applyLook"
        case .applyTemplate: "applyTemplate"
        case .importTemplates: "importTemplates"
        case .exportTemplate: "exportTemplate"
        case .deleteTemplate: "deleteTemplate"
        case .first: "first"
        case .last: "last"
        case .zoom: "zoom"
        case .cropOrientation: "cropOrientation"
        case .cancelCrop: "cancelCrop"
        case .nudgeCrop: "nudgeCrop"
        case .brushSmaller: "brushSmaller"
        case .brushLarger: "brushLarger"
        case .removeSpot: "removeSpot"
        case .findOriginals: "findOriginals"
        case .relinkPhoto: "relinkPhoto"
        case .importRoll: "importRoll"
        case .rawPolicy: "rawPolicy"
        case .convertRoll: "convertRoll"
        case .exportRoll: "exportRoll"
        case .packageRoll: "packageRoll"
        case .renameRoll: "renameRoll"
        case .relinkRoll: "relinkRoll"
        case .filmStock: "filmStock"
        case .rollHistory: "rollHistory"
        case .findNewPhotos: "findNewPhotos"
        case .revealRoll: "revealRoll"
        case .removeRoll: "removeRoll"
        case .printerKeys: "printerKeys"
        case .testStrip: "testStrip"
        case .burnEdges: "burnEdges"
        case .printMap: "printMap"
        case .fineTune(let control, let up): "fineTune." + control.rawValue + (up ? ".up" : ".down")
        case .clearFilter: "clearFilter"
        case .undo: "undo"
        case .redo: "redo"
        case .sidebar: "sidebar"
        case .photoOnly: "photoOnly"
        case .settings: "settings"
        case .checkUpdates: "checkUpdates"
        }
    }

    /// Dynamic menu items have distinct stable ids, but share the same title key.
    package var id: String {
        switch self {
        case .rate(let rating): action + "." + String(rating)
        case .label(let label): action + "." + String(label.rawValue)
        case .cropRatio(let preset): action + "." + preset.rawValue
        case .cropGuide(let guide): action + "." + (guide?.rawValue ?? "next")
        case .nudgeCrop(let dx, let dy): "\(action).\(dx).\(dy)"
        case .rawPolicy(let policy): action + "." + policy.rawValue
        case .applyPreset(let id), .applyTemplate(let id), .exportTemplate(let id), .deleteTemplate(let id),
             .applySnapshot(let id), .compareSnapshot(let id), .updateSnapshot(let id), .renameSnapshot(let id),
             .deleteSnapshot(let id), .toggleAlbum(let id):
            action + "." + id.uuidString
        case .chooseStock(let id): action + "." + (id ?? "none")
        case .applyLook(let id): action + "." + (id?.uuidString ?? "none")
        default: action
        }
    }

    package var titleKey: String { self == .checkUpdates ? LocalizationKey.updateCheck.rawValue : "command." + action }

    package enum Source: Equatable, Sendable {
        case menu, keyboard, sidebar, photo(UUID), roll(UUID), album(UUID)
    }
}

package extension LibraryStore {
    nonisolated static let cropNudges: [StudioCommand] = [1, 10].flatMap { step -> [StudioCommand] in
        [.nudgeCrop(dx: -step, dy: 0), .nudgeCrop(dx: step, dy: 0), .nudgeCrop(dx: 0, dy: -step), .nudgeCrop(dx: 0, dy: step)]
    }

    /// Dynamic menus are expanded from the library's live catalogue.
    var commands: [StudioCommand] {
        var result: [StudioCommand] = [
            .lightCheck, .retakes, .scanRigs, .backupNow, .restoreArchive, .cancelArchive,
            .importPhotos, .cancelImport, .tether, .exportSelection, .exportPrevious, .reexportChanged, .exportQueue, .contactSheet, .webAlbum, .printPhotos, .composeFrames, .frameLog, .newAlbum, .editAlbum, .deleteAlbum,
            .newPhotoAlbum, .albumFromSelection, .renameAlbum, .removeFromAlbum, .yearbook, .renameFiles, .moveToRoll, .splitRoll, .goToRoll, .recoverLibrary, .copyPhotos, .externalEdit, .stitch, .threeLight, .exposureBracket, .cancelShare, .copy, .paste,
            .selectivePaste, .reuse, .inspector, .filmstrip, .actualPixels, .previous, .next, .previousRow, .nextRow,
            .selectAll, .deselect, .search, .palette, .favorite, .lock, .split, .virtualCopy, .reveal, .restore, .restoreRoll,
            .emptyTrash, .trash, .convert, .treatAsNegative, .treatAsBlackAndWhite, .treatAsSlide, .reset, .neutralBalance, .autoBalance, .rollHeadroom, .matchReference, .greyPair, .restoreFade, .addMask,
            .heal, .detectDust, .finishEditing, .savePreset, .importPresets, .exportPreset, .shareRecipe, .importRecipe,
            .renamePreset, .deletePreset, .reanalyze, .editAperture, .automaticAperture, .batch,
            .cancelBatch, .compare, .rotateLeft, .rotateRight, .flip, .autoLevel, .levelRoll, .rollWhites, .whiteSource, .sharedRange, .ownRange, .fixedDust, .level, .fitFrame,
            .resetGeometry, .crop, .resetCrop, .calibrate, .shortcuts, .guide, .whatsNew, .revealLog, .revealLibrary,
            .histogram, .overlay, .clipping, .castView, .densitometer, .negativeHealth, .consistency, .lightGroups, .lightbox, .survey, .slideshow, .lightboxBackdrop, .lightboxDetails, .secondDisplay, .secondDisplayLock, .loupeScale,
            .compareWipe, .compareSideBySide, .saveSnapshot, .first, .last, .zoom, .cropOrientation, .cancelCrop,
            .brushSmaller, .brushLarger, .removeSpot, .findOriginals, .relinkPhoto, .importRoll, .convertRoll,
            .exportRoll, .packageRoll, .renameRoll, .filmStock, .rollHistory, .findNewPhotos, .relinkRoll, .revealRoll, .removeRoll, .clearFilter,
            .undo, .redo, .sidebar, .photoOnly, .settings, .checkUpdates, .importTemplates, .testStrip, .printerKeys, .burnEdges, .printMap,
        ]
        result += SecondDisplayContent.allCases.map { .secondDisplayContent($0) }
        result += [.filterRolls] + RollGrouping.allCases.map { .groupRolls($0) }
        result += AlbumStep.allCases.map { .arrange($0) } + photoAlbums.map { .toggleAlbum($0.id) }
        result += StudioCommand.fineTuning
        result += StudioOptions.ratings.map(StudioCommand.rate)
        result += StudioOptions.colorLabels.map(StudioCommand.label)
        result += StudioOptions.cropRatios.map(StudioCommand.cropRatio)
        result += [.cropGuide(nil)] + CropGuide.allCases.map { .cropGuide($0) }
        result += Self.cropNudges
        result += StudioOptions.orientationPolicies.map(StudioCommand.rawPolicy)
        result += allDevelopmentPresets.map { .applyPreset($0.id) }
        result += [.chooseStock(nil), .applyLook(nil)]
        result += filmStockProfiles.map { .chooseStock($0.id) }
        result += customColorLooks.map { .applyLook($0.id) }
        result += allFilmStripTemplates.map { .applyTemplate($0.id) }
        result += allFilmStripTemplates.map { .exportTemplate($0.id) }
        result += customFilmStripTemplates.map { .deleteTemplate($0.id) }
        for snapshot in selectedSnapshots {
            result += [.applySnapshot(snapshot.id), .compareSnapshot(snapshot.id), .updateSnapshot(snapshot.id),
                       .renameSnapshot(snapshot.id), .deleteSnapshot(snapshot.id)]
        }
        return result
    }

    private func album(for source: StudioCommand.Source) -> SmartAlbum? {
        guard case .album(let id) = source else { return selectedAlbum }
        return smartAlbums.first { $0.id == id }
    }

    private func photoAlbum(for source: StudioCommand.Source) -> PhotoAlbum? {
        guard case .album(let id) = source else { return selectedPhotoAlbum }
        return photoAlbums.first { $0.id == id }
    }

    private var canMark: Bool {
        selectedAsset != nil && selectedSection != .trash
    }

    /// Why a key does nothing right now, for the tools a photographer reaches
    /// for by key. Nil when silence is the natural answer.
    func refusal(of command: StudioCommand) -> StudioMessage? {
        switch command {
        case .convert, .reanalyze: break
        case .calibrate: if selectedAsset?.isSlide != true { return nil }
        case .backupNow, .restoreArchive:
            if archive.pending { return StudioMessage("archive.pending", safetyText("archive.pending", "备份已核对。请退出并重新打开 JNL 以恢复图库。")) }
            if archive.busy { return StudioMessage("archive.busy", safetyText("archive.busy", "正在核对备份…")) }
            if libraryLockMessage != nil || (command == .backupNow && (isLibraryWriteProtected || !protectedSideFiles.isEmpty)) {
                return StudioMessage("archive.readOnly", safetyText("archive.readOnly", "图库或附属文件只读，无法备份。"))
            }
            return nil
        case .findOriginals where missingOriginalCount == 0:
            return StudioMessage("studio.noOffline", safetyText("studio.noOffline", "没有离线原片"))
        case .rollHistory where isLibraryWriteProtected: return StudioMessage("studio.locked", "图库只读")
        case .rollHistory, .findOriginals, .packageRoll, .relinkRoll, .relinkPhoto, .importPhotos:
            return isImporting ? importRefusal : isBatchRunning ? StudioMessage("studio.waitForBatch", "批量去色罩完成后再试") : nil
        case .retakes: return StudioMessage("retake.need", "本卷至少需要两张底片原片，不计虚拟副本和已分帧的底片。")
        case .reuse: return reuseRefusal
        case .filterRolls, .groupRolls: return canArrangeRolls ? nil : StudioMessage("studio.rollsTooFew", "图库里有两卷以上胶卷时才需要筛选和分组")
        case .newAlbum, .editAlbum: return albumEditRefusal
        case .deleteAlbum where selectedAlbum != nil: return albumEditRefusal
        case .arrange: return arrangeRefusal
        case .secondDisplay, .secondDisplayOn, .secondDisplayContent: return secondDisplayRefusal
        case .secondDisplayLock: return secondDisplay == nil ? StudioMessage("studio.secondDisplayClosed", "先在第二显示器显示照片") : StudioMessage("studio.selectFirst", "先选择一张照片")
        case .lock: return lockRefusal
        case .goToRoll:
            if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
            return selectedSection == .trash ? StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库")
                : StudioMessage("studio.alreadyInRoll", "这张照片就在当前胶卷里")
        case .castView: return castViewRefusal
        case .negativeHealth: return negativeHealthRefusal
        case .printerKeys, .fineTune: return developmentRefusal
        case .burnEdges: return burnEdgesRefusal
        case .printMap: return printMapRefusal
        case .autoBalance: return colourRefusal
        case .rollHeadroom: return balanceRefusal
        case .matchReference: return matchRefusal(targets: matchTargets)
        case .greyPair: return greyPairRefusal
        case .restoreFade: return fadeRefusal
        case .sharedRange: return sharedRangeRefusal(ofRoll: nil)
        case .ownRange: return ownRangeRefusal
        case .whiteSource: return whiteSourceRefusal(ofRoll: nil)
        case .fixedDust: return fixedDustRefusal(fixedDustPhotos())
        case .composeFrames: return sequenceBlock
        case .stitch: return stitchRefusal
        case .threeLight: return threeLightRefusal
        case .exposureBracket: return exposureBracketRefusal
        case .testStrip:
            return developmentRefusal ?? StudioMessage("studio.testStripPaused", L10n.catalogueTitle(
                "windows.studio.testStripPaused", fallback: "这张照片的基础调整和白平衡都已暂停，先恢复其中一组"))
        case .exportSelection, .exportPrevious, .reexportChanged:
            if exportWaits(for: selectedAssets) { return StudioMessage("studio.exportWaits", "这卷还在去色罩，完成后再导出") }
            if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
            if let exportQueueProtectionNotice { return exportQueueProtectionNotice }
            if command == .reexportChanged { return StudioMessage("studio.nothingChanged", "没有导出后改过的照片") }
            return selectedAssets.isEmpty ? StudioMessage("studio.selectFirst", "先选择一张照片") : nil
        case .crop, .heal, .fitFrame, .editAperture, .compare, .compareWipe, .compareSideBySide, .zoom, .rate, .label, .favorite, .copyPhotos, .externalEdit, .printPhotos: break
        default: return nil
        }
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if isPhotoWaiting { return waitingRefusal }
        switch command {
        case .compare, .compareWipe, .compareSideBySide, .zoom, .rate, .label, .favorite, .copyPhotos: break
        case .convert, .reanalyze: if let hold = selectionHold() { return hold }
        case .fitFrame: if let hold = selectionHold(framing: true) { return hold }
        default: if let hold = photoHold(framing: [.crop, .heal, .editAperture].contains(command)) { return hold }
        }
        if isBatchRunning, command == .reanalyze || command == .convert && hasMultipleSelection {
            return StudioMessage("studio.waitForBatch", "批量去色罩完成后再试")
        }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if command == .convert, canConvertSelection { return nil }
        if selectedAsset?.isSlide == true, [.convert, .reanalyze, .calibrate, .fitFrame, .editAperture].contains(command) {
            return StudioMessage("studio.notForSlides", "反转片不去色罩，这一步只用于负片")
        }
        if selectedAsset.map(isSourceMissing) == true { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if previewImage == nil || !previewShowsSelectedPhoto { return StudioMessage("studio.previewLoading", "照片还在载入，请稍候") }
        if isShowingOriginal { return StudioMessage("studio.leaveOriginal", "正在查看原片，按 \\ 返回后再试") }
        if selectedAsset?.isDeveloped == false { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        return nil
    }

    var developmentRefusal: StudioMessage? {
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = photoHold() { return hold }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        return selectedAsset.map(isSourceMissing) == true ? StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") : nil
    }

    private var reuseRefusal: StudioMessage? {
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = selectionHold() { return hold }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if lastDevelopedPhoto == nil {
            return StudioMessage("studio.reuseNothing", L10n.catalogueTitle("windows.studio.reuseNothing", fallback: "还没有可沿用的调整，先调整一张照片"))
        }
        return StudioMessage("studio.reuseItself", L10n.catalogueTitle("windows.studio.reuseItself", fallback: "上次调整的就是这张照片，选择其他照片后再沿用"))
    }

    private var reuseTitle: String {
        guard let name = lastDevelopedPhoto?.filename else { return L10n.catalogueTitle("command.reuse", fallback: "沿用上次调整") }
        return String(format: L10n.catalogueTitle("command.reuseFrom", fallback: "沿用“%@”的调整"), name)
    }

    private func lockTitle(_ isLocked: Bool) -> String {
        isLocked ? L10n.catalogueTitle("command.unlock", fallback: "解锁显影") : L10n.catalogueTitle("command.lock", fallback: "锁定显影")
    }

    private var pasteTitle: String {
        guard let clipboard = adjustmentClipboard else { return L10n.text("粘贴显影设置") }
        let count = selectedAssetCount
        return count > 1
            ? L10n.text("粘贴“%@”的设置到 %@ 张", clipboard.sourceFilename, count)
            : L10n.text("粘贴“%@”的显影设置", clipboard.sourceFilename)
    }

    func title(for command: StudioCommand, source: StudioCommand.Source = .menu,
               inspectorVisible: Bool? = nil, filmstripVisible: Bool? = nil) -> String {
        if case .photo(let id) = source {
            switch command {
            case .restore: return L10n.text("恢复到图库")
            case .favorite: return asset(withID: id)?.isFavorite == true ? L10n.text("取消收藏") : L10n.text("收藏")
            case .lock: return lockTitle(selectedAssetIDs.contains(id) ? isSelectionLocked : isLocked([id]))
            case .rate(let rating): return rating == 0 ? L10n.text("无评分") : String(repeating: "★", count: min(5, max(0, rating)))
            case .label(let label): return label.title
            case .paste: return L10n.text("粘贴显影设置")
            case .split: return L10n.text("分割长条底片…")
            case .reveal: return L10n.text("在访达中显示")
            case .exportSelection: return L10n.text("导出…")
            default: break
            }
        }
        return switch command {
        case .importPhotos: L10n.text("导入胶片…")
        case .cancelImport: L10n.catalogueTitle("command.cancelImport", fallback: "取消导入")
        case .lightCheck: L10n.catalogueTitle("command.lightCheck", fallback: "翻拍光源体检…")
        case .retakes: L10n.catalogueTitle("command.retakes", fallback: "查找重复翻拍…")
        case .scanRigs: L10n.catalogueTitle("command.scanRigs", fallback: "翻拍台设置…")
        case .cancelShare: L10n.catalogueTitle("command.cancelShare", fallback: "取消准备照片")
        case .tether:
            if case .roll = source {
                L10n.catalogueTitle("command.tetherRoll", fallback: "联机翻拍到本卷…")
            } else if tether != nil {
                L10n.catalogueTitle("command.tetherStop", fallback: "结束联机翻拍")
            } else { L10n.catalogueTitle("command.tether", fallback: "联机翻拍…") }
        case .exportSelection: selectedAssetCount > 1 ? L10n.text("导出所选 %@ 张…", selectedAssetCount) : L10n.text("导出当前照片…")
        case .exportPrevious: L10n.catalogueTitle("command.exportPrevious", fallback: "按上次设置导出")
        case .reexportChanged: L10n.catalogueTitle("command.reexportChanged", fallback: "重新导出改过的照片…")
        case .exportQueue: L10n.text("显示导出队列")
        case .contactSheet: L10n.catalogueTitle("command.contactSheet", fallback: "导出接触印样…")
        case .composeFrames: L10n.catalogueTitle("command.composeFrames", fallback: "拼接照片…")
        case .printPhotos: L10n.catalogueTitle("command.printPhotos", fallback: "打印照片…")
        case .webAlbum: L10n.catalogueTitle("command.webAlbum", fallback: "导出网页相册…")
        case .frameLog: L10n.catalogueTitle("command.frameLog", fallback: "拍摄记录表…")
        case .newAlbum: L10n.catalogueTitle("command.newAlbum", fallback: "新建智能相簿…")
        case .editAlbum: L10n.catalogueTitle("command.editAlbum", fallback: "编辑相簿条件…")
        case .deleteAlbum: L10n.catalogueTitle("command.deleteAlbum", fallback: "删除相簿…")
        case .newPhotoAlbum: L10n.catalogueTitle("command.newPhotoAlbum", fallback: "新建相簿…")
        case .albumFromSelection: L10n.catalogueTitle("command.albumFromSelection", fallback: "用所选照片新建相簿…")
        case .renameAlbum: L10n.catalogueTitle("command.renameAlbum", fallback: "重命名相簿…")
        case .removeFromAlbum: L10n.catalogueTitle("command.removeFromAlbum", fallback: "移出当前相簿")
        case .toggleAlbum(let id): photoAlbums.first { $0.id == id }?.name ?? ""
        case .arrange(.earlier): L10n.catalogueTitle("command.arrange.earlier", fallback: "向前移动")
        case .arrange(.later): L10n.catalogueTitle("command.arrange.later", fallback: "向后移动")
        case .arrange(.first): L10n.catalogueTitle("command.arrange.first", fallback: "移到最前")
        case .arrange(.last): L10n.catalogueTitle("command.arrange.last", fallback: "移到最后")
        case .renameFiles: L10n.catalogueTitle("command.renameFiles", fallback: "重命名文件…")
        case .moveToRoll: L10n.catalogueTitle("command.moveToRoll", fallback: "移到胶卷…")
        case .splitRoll: L10n.catalogueTitle("command.splitRoll", fallback: "从这张起拆成新胶卷…")
        case .goToRoll: L10n.catalogueTitle("command.goToRoll", fallback: "转到所在胶卷")
        case .yearbook: L10n.catalogueTitle("command.yearbook", fallback: "胶片年鉴…")
        case .backupNow: safetyText("archive.now", "现在备份")
        case .restoreArchive: safetyText("archive.restore", "从备份文件夹恢复…")
        case .cancelArchive: archive.pending ? safetyText("archive.discard", "取消恢复") : safetyText("archive.cancel", "取消备份操作")
        case .recoverLibrary: L10n.text("恢复图库…")
        case .copy: L10n.text("拷贝显影设置")
        case .copyPhotos: L10n.catalogueTitle("command.copyPhotos", fallback: "拷贝照片")
        case .externalEdit: externalEditTitle
        case .stitch: L10n.catalogueTitle("command.stitch", fallback: "拼接翻拍")
        case .threeLight: L10n.catalogueTitle("command.threeLight", fallback: "合成 RGB 底片…")
        case .exposureBracket: L10n.catalogueTitle("command.exposureBracket", fallback: "合成包围曝光底片…")
        case .paste: pasteTitle
        case .selectivePaste: L10n.text("选择性粘贴显影设置…")
        case .reuse: reuseTitle
        case .inspector: inspectorVisible == false ? L10n.text("显示检查器") : L10n.text("隐藏检查器")
        case .filmstrip: filmstripVisible == true ? L10n.text("隐藏胶片条") : L10n.text("显示胶片条")
        case .actualPixels: L10n.text("实际像素（100%）")
        case .previous: L10n.text("上一张")
        case .next: L10n.text("下一张")
        case .previousRow: L10n.catalogueTitle("command.previousRow", fallback: "上一行")
        case .nextRow: L10n.catalogueTitle("command.nextRow", fallback: "下一行")
        case .selectAll: L10n.text("全选可见照片")
        case .deselect: L10n.text("取消选择")
        case .palette: L10n.catalogueTitle("command.palette", fallback: "命令面板")
        case .search: L10n.catalogueTitle("command.search", fallback: "搜索照片")
        case .filterRolls: L10n.catalogueTitle("command.filterRolls", fallback: "筛选胶卷")
        case .groupRolls(let grouping): grouping.title
        case .rate(let value): value == 0 ? L10n.text("无评分（0）") : String(repeating: "★", count: min(5, max(0, value))) + "（\(value)）"
        case .label(let label): label.keyboardDigit.map { "\(label.title)（\(String($0))）" } ?? label.title
        case .favorite: selectionIsFavorite ? L10n.text("取消收藏") : L10n.text("收藏")
        case .lock: lockTitle(isSelectionLocked)
        case .virtualCopy: L10n.catalogueTitle("command.virtualCopy", fallback: "创建虚拟副本")
        case .split: filmStripSplitCandidates.count > 1 ? L10n.text("批量分割所选长条…") : L10n.text("分割长条底片…")
        case .reveal: L10n.text("在访达中显示原片")
        case .restore: L10n.text("恢复所选照片")
        case .restoreRoll: L10n.catalogueTitle("command.restoreRoll", fallback: "恢复胶卷")
        case .emptyTrash: L10n.text("清空回收站…")
        case .trash: L10n.text("移到回收站")
        case .convert: conversionTitle
        case .treatAsSlide: L10n.catalogueTitle("command.treatAsSlide", fallback: "按反转片处理")
        case .treatAsNegative: L10n.catalogueTitle("command.treatAsNegative", fallback: "按彩色负片处理")
        case .treatAsBlackAndWhite: L10n.catalogueTitle("command.treatAsBlackAndWhite", fallback: "按黑白负片处理")
        case .reset: L10n.text("重置调整")
        case .neutralBalance: L10n.text("点选中性白平衡")
        case .autoBalance: L10n.catalogueTitle("command.autoBalance", fallback: "自动白平衡")
        case .rollHeadroom: L10n.catalogueTitle("command.rollHeadroom", fallback: "按本卷设白点余量")
        case .matchReference: L10n.catalogueTitle("command.matchReference", fallback: "按参考照片统一…")
        case .greyPair: L10n.catalogueTitle("command.greyPair", fallback: "两点校灰")
        case .restoreFade: L10n.catalogueTitle("command.restoreFade", fallback: "还原褪色")
        case .addMask: L10n.text("添加径向蒙版")
        case .heal: spatialEditingMode == .healSpots ? L10n.text("完成除尘") : L10n.text("除尘画笔")
        case .detectDust: metadata.mayHaveInfraredChannel ? L10n.text("红外除尘") : L10n.text("自动检测灰尘")
        case .finishEditing: isSpatialEditing ? L10n.text("完成局部编辑")
            : testStrip != nil ? L10n.catalogueTitle("windows.testStrip.finish", fallback: "完成试条")
            : showsPrinterKeys ? L10n.catalogueTitle("windows.printer.end", fallback: "收起冲印台按键")
            : showsDensitometer && !isComparing ? L10n.catalogueTitle("densitometer.end", fallback: "收起密度计")
            : isComparing ? L10n.catalogueTitle("compare.end", fallback: "结束对比")
            : L10n.catalogueTitle("windows.command.finishEditing", fallback: "完成编辑")
        case .savePreset: L10n.text("存储当前显影预设…")
        case .importPresets: L10n.text("导入显影预设…")
        case .shareRecipe: L10n.catalogueTitle("command.shareRecipe", fallback: "分享配方卡…")
        case .importRecipe: L10n.catalogueTitle("command.importRecipe", fallback: "导入配方…")
        case .exportPreset: L10n.text("导出当前显影预设…")
        case .renamePreset: L10n.text("重命名当前自定义预设…")
        case .deletePreset: L10n.text("删除当前自定义预设…")
        case .reanalyze: L10n.text("重新分析画幅与片基")
        case .editAperture: isEditingFilmAperture ? L10n.text("完成画幅微调") : L10n.text("手动微调画幅")
        case .automaticAperture: L10n.text("恢复自动画幅")
        case .batch: batchConversionTitle
        case .cancelBatch: L10n.text("取消批处理")
        case .compare: isShowingOriginal ? L10n.text("返回显影效果") : L10n.text("对比未调整原片")
        case .rotateLeft: L10n.text("逆时针旋转")
        case .rotateRight: L10n.text("顺时针旋转")
        case .flip: L10n.text("水平翻转")
        case .level: L10n.text("画线拉直…")
        case .autoLevel: L10n.catalogueTitle("command.autoLevel", fallback: "自动扶正")
        case .fitFrame: L10n.catalogueTitle("command.fitFrame", fallback: "框到画格")
        case .levelRoll: L10n.catalogueTitle("command.levelRoll", fallback: "整卷自动扶正…")
        case .rollWhites: L10n.catalogueTitle("command.rollWhites", fallback: "按整卷校正白点")
        case .sharedRange: L10n.catalogueTitle("command.sharedRange", fallback: "整卷共用片基与密度范围")
        case .ownRange: L10n.catalogueTitle("command.ownRange", fallback: "单独计算片基与密度范围")
        case .whiteSource: L10n.catalogueTitle("command.whiteSource", fallback: "白点取自另一卷…")
        case .fixedDust: L10n.catalogueTitle("command.fixedDust", fallback: "固定位置的灰尘…")
        case .resetGeometry: L10n.text("清除拉直与梯形校正")
        case .crop: spatialEditingMode == .crop ? L10n.text("完成裁剪") : L10n.text("裁剪…")
        case .cropRatio(let preset): preset.menuTitle(near: nearCropFormat)
        case .cropGuide(let guide): guide?.title ?? L10n.catalogueTitle("command.cropGuide", fallback: "切换裁剪参考线")
        case .resetCrop: L10n.text("清除裁剪")
        case .calibrate: L10n.text("色卡校准…")
        case .whatsNew: L10n.catalogueTitle("command.whatsNew", fallback: "本版新功能")
        case .revealLog: L10n.catalogueTitle("command.revealLog", fallback: "显示诊断日志")
        case .guide: L10n.catalogueTitle("command.guide", fallback: "使用手册")
        case .shortcuts: L10n.text("JiGuang Negative Lab 快捷键")
        case .revealLibrary: L10n.text("打开图库文件夹")
        case .histogram: L10n.text("显示直方图")
        case .overlay: L10n.text("显示画幅边界")
        case .clipping: L10n.catalogueTitle("command.clipping", fallback: "溢出警告")
        case .castView: L10n.catalogueTitle("command.castView", fallback: "放大偏色")
        case .negativeHealth: L10n.catalogueTitle("command.negativeHealth", fallback: "底片厚薄")
        case .densitometer: L10n.catalogueTitle("command.densitometer", fallback: "密度计")
        case .consistency: L10n.catalogueTitle("command.consistency", fallback: "整卷一致性")
        case .lightGroups: L10n.catalogueTitle("command.lightGroups", fallback: "光线分组")
        case .survey: L10n.catalogueTitle("command.survey", fallback: "并排选片")
        case .lightbox: lightbox == nil
            ? L10n.catalogueTitle("command.lightbox", fallback: "灯箱看片")
            : L10n.catalogueTitle("windows.lightbox.close", fallback: "退出灯箱")
        case .slideshow: lightbox?.isPlaying == true
            ? L10n.catalogueTitle("windows.lightbox.pause", fallback: "暂停放映")
            : L10n.catalogueTitle("command.slideshow", fallback: "幻灯片放映")
        case .lightboxBackdrop: L10n.catalogueTitle("command.lightboxBackdrop", fallback: "切换灯箱底色")
        case .lightboxDetails: L10n.catalogueTitle("command.lightboxDetails", fallback: "显示照片信息")
        case .secondDisplay:
            secondDisplay == nil
                ? L10n.catalogueTitle("command.secondDisplay", fallback: "在第二显示器显示照片")
                : L10n.catalogueTitle("command.secondDisplayClose", fallback: "关闭第二显示器上的照片")
        case .secondDisplayOn(let id): displays.first { $0.id == id }?.name ?? ""
        case .secondDisplayContent(let content): content.title
        case .secondDisplayLock: L10n.catalogueTitle("command.secondDisplayLock", fallback: "锁定这张照片")
        case .loupeScale: L10n.catalogueTitle("command.loupeScale", fallback: "切换放大镜倍率")
        case .compareWipe: L10n.catalogueTitle("command.compareWipe", fallback: "拉帘对比")
        case .compareSideBySide: L10n.catalogueTitle("command.compareSideBySide", fallback: "并排对比")
        case .saveSnapshot: L10n.catalogueTitle("command.saveSnapshot", fallback: "存储显影快照…")
        case .applySnapshot(let id): selectedSnapshots.first { $0.id == id }?.name ?? ""
        case .compareSnapshot: L10n.catalogueTitle("command.compareSnapshot", fallback: "与当前显影对比")
        case .updateSnapshot: L10n.catalogueTitle("command.updateSnapshot", fallback: "更新为当前显影")
        case .renameSnapshot: L10n.catalogueTitle("command.renameSnapshot", fallback: "重命名快照…")
        case .deleteSnapshot: L10n.catalogueTitle("command.deleteSnapshot", fallback: "删除快照")
        case .chooseStock(let id): filmStockProfiles.first { $0.id == id }.map { L10n.text($0.name) } ?? L10n.text("未指定")
        case .applyLook(let id): customColorLooks.first { $0.id == id }?.name ?? L10n.text("无 LUT")
        case .applyTemplate(let id): builtInFilmStripTemplates.first { $0.id == id }.map { L10n.text($0.name) } ?? L10n.text("应用模板")
        case .importTemplates: L10n.text("导入分帧模板…")
        case .exportTemplate: L10n.text("导出分帧模板…")
        case .deleteTemplate: L10n.text("删除模板…")
        case .applyPreset(let id): allDevelopmentPresets.first { $0.id == id }.map { L10n.text($0.name) } ?? L10n.text("应用显影预设")
        case .first: L10n.text("第一张")
        case .last: L10n.text("最后一张")
        case .zoom: L10n.catalogueTitle("command.zoom", fallback: "适合窗口 / 实际像素")
        case .cropOrientation: L10n.text("切换横竖")
        case .cancelCrop: L10n.catalogueTitle("command.cancelCrop", fallback: "放弃这次裁剪")
        case .nudgeCrop: L10n.catalogueTitle("command.nudgeCrop", fallback: "微移裁剪框")
        case .brushSmaller: L10n.text("缩小画笔")
        case .brushLarger: L10n.text("放大画笔")
        case .removeSpot: L10n.text("删除所选除尘点")
        case .findOriginals: safetyText("library.find-originals", L10n.text("找回原片…"))
        case .relinkPhoto: L10n.text("重新定位所在胶卷…")
        case .importRoll: L10n.text("导入照片到本卷…")
        case .rawPolicy(let policy): policy.title
        case .convertRoll: L10n.catalogueTitle("command.convertRoll", fallback: "整卷去色罩")
        case .exportRoll: L10n.text("导出整卷…")
        case .packageRoll: L10n.catalogueTitle("command.packageRoll", fallback: "打包胶卷…")
        case .renameRoll: L10n.text("重命名…")
        case .relinkRoll: L10n.text("重新定位原片文件夹…")
        case .filmStock: L10n.catalogueTitle("command.filmStock", fallback: "胶片型号…")
        case .rollHistory: safetyText("library.history", "恢复到以前…")
        case .findNewPhotos: L10n.catalogueTitle("command.findNewPhotos", fallback: "查找新照片…")
        case .revealRoll: L10n.text("在访达中显示文件夹")
        case .removeRoll: L10n.text("从图库移除…")
        case .testStrip: L10n.catalogueTitle("command.testStrip", fallback: "试条…")
        case .burnEdges: L10n.catalogueTitle("command.burnEdges", fallback: "压四边")
        case .printMap: L10n.catalogueTitle("command.printMap", fallback: "加减光示意图…")
        case .printerKeys: L10n.catalogueTitle("command.printerKeys", fallback: "冲印台按键")
        case .fineTune(.exposure, let up):
            up ? L10n.catalogueTitle("command.fineTune.exposure.up", fallback: "提亮")
                : L10n.catalogueTitle("command.fineTune.exposure.down", fallback: "压暗")
        case .fineTune(.contrast, let up):
            up ? L10n.catalogueTitle("command.fineTune.contrast.up", fallback: "加反差")
                : L10n.catalogueTitle("command.fineTune.contrast.down", fallback: "减反差")
        case .fineTune(.tint, let up):
            up ? L10n.catalogueTitle("command.fineTune.tint.up", fallback: "偏洋红")
                : L10n.catalogueTitle("command.fineTune.tint.down", fallback: "偏绿")
        case .fineTune(.temperature, let up):
            up ? L10n.catalogueTitle("command.fineTune.temperature.up", fallback: "偏暖")
                : L10n.catalogueTitle("command.fineTune.temperature.down", fallback: "偏冷")
        case .clearFilter: L10n.text("清除筛选")
        case .undo: historyTitle(undo: true)
        case .redo: historyTitle(undo: false)
        case .sidebar: L10n.text("边栏")
        case .photoOnly: L10n.text("只留照片")
        case .settings: L10n.text("设置")
        case .checkUpdates: L10n.string(.updateCheck)
        }
    }

    func canPerform(_ command: StudioCommand, source: StudioCommand.Source = .menu,
                    hasLayout: Bool = true, updatesEnabled: Bool = false) -> Bool {
        var roll: FilmRoll? {
            guard case .roll(let id) = source else { return nil }
            return activeRoll(id)
        }
        // A removed roll can only be restored, from its photos.
        if case .roll = source, roll == nil { return false }
        if case .photo(let id) = source {
            guard let asset = asset(withID: id) else { return false }
            if selectedSection == .trash {
                return command == .restore
                    || command == .restoreRoll && !removedRolls(of: selectedAssetIDs.contains(id) ? effectiveSelectionIDs : [id]).isEmpty && !isBatchRunning
            }
            switch command {
            case .paste: return adjustmentClipboard != nil
            case .reuse:
                guard !isHeld(id), let source = lastDevelopedPhoto?.id else { return false }
                return selectedAssetIDs.contains(id) ? canReuseDevelopment : id != source
            case .rate(let value): return StudioOptions.ratings.contains(value)
            case .label, .favorite, .copy, .trash: return true
            case .relinkPhoto: return !isBatchRunning && !isImporting && isSourceMissing(asset)
            case .split: return !isBatchRunning && !isAnalyzingFilmStrip && !asset.isVirtualFrame && !isSourceMissing(asset)
            case .virtualCopy: return !isBatchRunning
            case .lock: return selectedAssetIDs.contains(id) ? lockRefusal == nil : asset.isDeveloped && !isWaiting(id)
            case .autoBalance:
                return !isHeld(id) && (selectedAssetIDs.contains(id) ? colourRefusal == nil : isBalanceable(asset) && asset.isBlackAndWhite != true)
            case .matchReference: return selectedAssetIDs.contains(id) && matchRefusal(targets: matchTargets) == nil
            case .treatAsSlide, .treatAsNegative, .treatAsBlackAndWhite:
                guard let kind = command.filmKind else { return false }
                return selectedAssetIDs.contains(id) ? canTreat(as: kind) : !isHeld(id, framing: true) && asset.canBeTreated(as: kind)
            case .moveToRoll: return !isBatchRunning && !isLibraryWriteProtected
            case .splitRoll: return canSplitRoll(at: id)
            case .goToRoll: return canGoToRoll(of: id)
            case .albumFromSelection: return canEditPhotoAlbums
            case .toggleAlbum(let album): return canEditPhotoAlbums && photoAlbums.contains { $0.id == album }
            case .removeFromAlbum: return canEditPhotoAlbums && selectedPhotoAlbum != nil
            case .arrange: return showsAlbumOrder && canEditPhotoAlbums
            case .reveal: return !isSourceMissing(asset)
            case .composeFrames: return selectedAssetIDs.contains(id) && sequenceBlock == nil
            case .copyPhotos, .printPhotos: return !isBatchRunning
            case .stitch: return selectedAssetIDs.contains(id) && stitchRefusal == nil
            case .threeLight: return selectedAssetIDs.contains(id) && threeLightRefusal == nil
            case .exposureBracket: return selectedAssetIDs.contains(id) && exposureBracketRefusal == nil
            case .externalEdit: return !isBatchRunning && !isLibraryWriteProtected && !isSourceMissing(asset)
            case .exportSelection, .exportPrevious:
                return !exportWaits(for: selectedAssetIDs.contains(id) ? selectedAssets : [asset]) && exportQueueWriteProtection == nil
            case .reexportChanged: return canReexportChanged(source)
            default: return false
            }
        }
        return switch command {
        case .importPhotos: !isBatchRunning && !isImporting && interruptedImport == nil
        case .lightCheck: activeFlatFieldProfile?.isValid == true && !isImportingFlatField
        case .retakes: canFindRetakes(roll?.id)
        case .scanRigs: true
        case .cancelImport: isImporting && importProgress?.isCancelling != true
        case .cancelShare: shareTask != nil
        case .tether:
            if case .roll = source { roll != nil && tether == nil } else { true }
        case .exportSelection, .exportPrevious: canExportSelection && !exportWaits(for: selectedAssets) && exportQueueWriteProtection == nil
        case .reexportChanged: canReexportChanged(source)
        case .exportQueue: true
        case .contactSheet:
            if case .roll = source {
                !isBatchRunning && roll?.assets.contains { $0.trashedAt == nil } == true
            } else { canMakeContactSheet }
        case .webAlbum:
            if case .roll(let id) = source { canMakeWebAlbum(ofRoll: id) } else { canMakeWebAlbum }
        case .backupNow, .restoreArchive: refusal(of: command) == nil
        case .cancelArchive: archive.busy || archive.pending
        case .recoverLibrary: canRecoverLibrary
        case .copy: canCopyAdjustments
        case .copyPhotos: selectedAsset != nil && selectedSection != .trash && !isBatchRunning
        case .externalEdit: canEditExternally
        case .stitch: stitchRefusal == nil
        case .threeLight: threeLightRefusal == nil
        case .exposureBracket: exposureBracketRefusal == nil
        case .printPhotos: canPrintPhotos
        case .composeFrames: sequenceBlock == nil
        case .paste: canPasteAdjustments
        case .selectivePaste: canPasteAdjustments
        case .reuse: canReuseDevelopment
        case .inspector: hasLayout
        case .filmstrip: hasLayout
        case .zoom where lightbox?.isSurvey == true, .actualPixels where lightbox?.isSurvey == true: true
        case .actualPixels: hasLayout && canRequestDetail && previewShowsSelectedPhoto
        case .previous: source == .keyboard || hasPreviousAsset
        case .next: source == .keyboard || hasNextAsset
        case .previousRow, .nextRow: source == .keyboard || !filteredAssets.isEmpty
        case .selectAll: !filteredAssets.isEmpty
        case .deselect: selectedAssetCount > 0
        case .palette: hasLayout
        case .search: !rolls.isEmpty
        case .filterRolls, .groupRolls: canArrangeRolls
        case .rate(let value): canMark && StudioOptions.ratings.contains(value)
        case .label: canMark
        case .favorite: canMark
        case .split: canSplitSelectedFilmStrip
        case .virtualCopy: canCreateVirtualCopies
        case .lock: lockRefusal == nil
        case .reveal: selectedAsset != nil
        case .restore: selectedSection == .trash && selectedAssetCount > 0
        case .restoreRoll: selectedSection == .trash && !isBatchRunning && !removedRolls(of: effectiveSelectionIDs).isEmpty
        case .emptyTrash: trashCount > 0 && (source != .sidebar || !isBatchRunning)
        case .trash: selectedSection != .trash && selectedAssetCount > 0 && !isBatchRunning
        case .convert: canConvertSelection
        case .treatAsSlide, .treatAsNegative, .treatAsBlackAndWhite:
            if let kind = command.filmKind {
                if case .roll = source { roll.map { canTreat(as: kind, roll: $0) } == true } else { canTreat(as: kind) }
            } else { false }
        case .reset: canDevelopSelection && !isSelectionHeld()
        case .neutralBalance: selectedAsset?.isDeveloped == true && canDevelopSelection && !isPhotoHeld()
        case .autoBalance: colourRefusal == nil
        case .rollHeadroom: balanceRefusal == nil
        case .matchReference: matchRefusal(targets: matchTargets) == nil
        case .greyPair: greyPairRefusal == nil
        case .restoreFade: fadeRefusal == nil
        case .addMask:
            selectedAsset?.isDeveloped == true && !isAwaitingRelinkPreview && canDevelopSelection
                && !isPhotoHeld()
                && (selectedAsset?.adjustments.resolvedLocalAdjustments.count ?? 0) < RadialLocalAdjustment.maximumCount
        case .heal: (canEditHealSpots || spatialEditingMode == .healSpots) && !isPhotoHeld(framing: true)
        case .detectDust:
            !isDetectingDust && !isBatchRunning && (
                canEditHealSpots && !isPhotoHeld(framing: true)
                || selectedAssets.count > 1 && selectedAssets.contains { !isHeld($0.id, framing: true) }
            )
        case .finishEditing: isSpatialEditing || isComparing || showsDensitometer || showsPrinterKeys || testStrip != nil
        case .savePreset: canDevelopSelection && !isPhotoWaiting
        case .importPresets: !isBatchRunning
        case .shareRecipe: canShareRecipe
        case .importRecipe: canImportRecipe
        case .exportPreset: canExportActiveDevelopmentPreset && !isBatchRunning
        case .renamePreset: canDeleteActiveDevelopmentPreset && !isBatchRunning
        case .deletePreset: canDeleteActiveDevelopmentPreset && !isBatchRunning
        case .reanalyze: canDevelopSelection && selectedAsset?.isConverted == true && !isBatchRunning && !isSelectionHeld()
        case .editAperture: filmAnalysis != nil && selectedAsset?.isConverted == true && canDevelopSelection && !isPhotoHeld(framing: true)
        case .automaticAperture: filmAnalysis?.isManuallyAdjusted == true && !isPhotoHeld(framing: true)
        case .batch: !batchConversionCandidates.isEmpty && !isBatchRunning
        case .cancelBatch: isBatchRunning
        case .compare where source == .keyboard: selectedAsset != nil && (!isRendering || canInterruptOriginal)
        case .compare: !isRendering && canDevelopSelection
        case .rotateLeft: canDevelopSelection && !isSelectionHeld(framing: true)
        case .rotateRight: canDevelopSelection && !isSelectionHeld(framing: true)
        case .flip: canDevelopSelection && !isSelectionHeld(framing: true)
        case .level: canDevelopSelection && !isPhotoHeld(framing: true) && previewImage != nil
        case .autoLevel: canLevelSelection
        case .fitFrame: canFitFrame
        case .sharedRange: sharedRangeRefusal(ofRoll: roll?.id) == nil
        case .ownRange: ownRangeRefusal == nil
        case .whiteSource: whiteSourceRefusal(ofRoll: roll?.id) == nil
        case .rollWhites: canTakeRollWhites(ofRoll: roll?.id)
        case .fixedDust: fixedDustRefusal(fixedDustPhotos(ofRoll: roll?.id)) == nil
        case .levelRoll:
            if case .roll(let id) = source { canLevel(roll: id) } else { canLevelRoll }
        case .resetGeometry: selectedAsset?.adjustments.hasGeometryCorrection == true && !isPhotoHeld(framing: true)
        case .crop: (canEditCrop || spatialEditingMode == .crop) && !isPhotoHeld(framing: true)
        case .cropRatio: canEditCrop && !isPhotoHeld(framing: true)
        case .resetCrop: selectedAsset?.adjustments.crop != nil && !isPhotoHeld(framing: true)
        case .cropGuide: true
        case .calibrate: canCalibrateColorChecker && !isPhotoHeld()
        case .whatsNew: currentRelease != nil
        case .revealLog: true
        case .shortcuts, .guide: true
        case .revealLibrary: true
        case .histogram: true
        case .clipping: true
        case .castView: canShowCastView
        case .negativeHealth: canShowNegativeHealth
        case .densitometer: showsDensitometer || selectedAsset != nil && !isComparing && lightbox == nil
        case .frameLog:
            if case .roll(let id) = source { canShowFrameLog(ofRoll: id) } else { canShowFrameLog() }
        case .newAlbum: canEditAlbums && !activeRolls.isEmpty
        case .editAlbum: canEditAlbums && album(for: source) != nil
        case .deleteAlbum: canEditAlbums && album(for: source) != nil || canEditPhotoAlbums && photoAlbum(for: source) != nil
        case .newPhotoAlbum: canEditPhotoAlbums && !activeRolls.isEmpty
        case .renameAlbum: canEditPhotoAlbums && photoAlbum(for: source) != nil
        case .albumFromSelection: canEditPhotoAlbums && canMark
        case .toggleAlbum(let id): canEditPhotoAlbums && canMark && photoAlbums.contains { $0.id == id }
        case .removeFromAlbum: canEditPhotoAlbums && canMark && selectedPhotoAlbum != nil
        case .arrange: arrangeRefusal == nil
        case .renameFiles: canRenameFiles
        case .moveToRoll: canMovePhotos
        case .splitRoll: canSplitRoll(at: selectedAssetID)
        case .goToRoll: canGoToRoll(of: selectedAssetID)
        case .yearbook: canShowYearbook
        case .lightGroups: canShowConsistency
        case .consistency:
            if case .roll = source { roll?.assets.contains { $0.trashedAt == nil && $0.isSlide != true } == true } else { canShowConsistency }
        case .survey: canSurvey
        case .lightbox: lightbox != nil || canOpenLightbox
        case .slideshow: lightbox == nil ? canOpenLightbox : lightbox?.isSurvey != true && lightboxPhotos.count > 1
        case .lightboxBackdrop, .lightboxDetails: lightbox != nil
        case .secondDisplay, .secondDisplayContent: secondDisplay != nil || secondDisplayRefusal == nil
        case .secondDisplayOn(let id): otherDisplays.contains { $0.id == id } && (secondDisplay != nil || selectedAsset != nil)
        case .secondDisplayLock: canLockSecondDisplay
        case .loupeScale: lightbox != nil && lightbox?.isSurvey != true
        case .compareWipe, .compareSideBySide: canCompare
        case .saveSnapshot: canSaveSnapshot
        case .applySnapshot(let id): canEditSnapshots && !isPhotoHeld() && selectedSnapshots.contains { $0.id == id }
        case .compareSnapshot(let id), .updateSnapshot(let id), .renameSnapshot(let id), .deleteSnapshot(let id):
            canEditSnapshots && selectedSnapshots.contains { $0.id == id }
        case .overlay: filmAnalysis != nil && selectedAsset?.adjustments.preserveSprockets == true
        case .applyPreset(let id):
            canDevelopSelection && !isSelectionHeld() && allDevelopmentPresets.contains { $0.id == id }
        case .chooseStock(let id):
            control(.stock).isEnabled(in: self) && (id == nil || filmStockProfiles.contains { $0.id == id })
        case .applyLook(let id):
            control(.lut).isEnabled(in: self) && (id == nil || customColorLooks.contains { $0.id == id })
        case .applyTemplate(let id):
            filmStripSplitDraft != nil && allFilmStripTemplates.contains { $0.id == id && $0.hasUsableLayout }
        case .importTemplates: !isBatchRunning
        case .exportTemplate(let id): !isBatchRunning && allFilmStripTemplates.contains { $0.id == id }
        case .deleteTemplate(let id): customFilmStripTemplates.contains { $0.id == id }
        case .first: true
        case .last: true
        case .zoom: previewImage != nil
        case .cropOrientation, .cancelCrop, .nudgeCrop: spatialEditingMode == .crop
        case .brushSmaller: spatialEditingMode == .healSpots
        case .brushLarger: spatialEditingMode == .healSpots
        case .removeSpot: spatialEditingMode == .healSpots && selectedHealSpotID != nil
        case .relinkPhoto: false
        case .importRoll: roll != nil && !isBatchRunning && !isImporting && interruptedImport == nil
        case .rawPolicy: roll != nil && !isBatchRunning
        case .convertRoll: !isBatchRunning && roll?.assets.contains { $0.trashedAt == nil && !$0.isDeveloped } == true
        case .exportRoll: roll.map { roll in roll.assets.contains { $0.trashedAt == nil } && !exportWaits(for: roll.assets) } == true
        case .packageRoll: !isBatchRunning && !isImporting && roll?.assets.contains { $0.trashedAt == nil } == true
        case .renameRoll: roll != nil && !isBatchRunning
        case .findOriginals: !isBatchRunning && !isImporting && missingOriginalCount > 0
        case .relinkRoll: roll != nil && !isBatchRunning && !isImporting
        case .filmStock: roll != nil && !isBatchRunning
        case .rollHistory: roll != nil && !isBatchRunning && !isImporting && !isLibraryWriteProtected
        case .findNewPhotos: roll.flatMap(newPhotosFolder(of:)) != nil && !isBatchRunning && !isImporting && !isLibraryWriteProtected
        case .revealRoll: roll?.sourceFolder != nil
        case .removeRoll: roll != nil && !isBatchRunning
        case .clearFilter: libraryFilter.isActive
        case .testStrip: testStrip != nil || canOpenTestStrip
        case .burnEdges: canBurnEdges
        case .printMap: canPrintMap
        case .printerKeys: showsPrinterKeys || canFineTune
        case .fineTune: canFineTune
        case .undo: testStrip != nil || (undoManager?.canUndo == true)
        case .redo: undoManager?.canRedo == true
        case .sidebar: hasLayout
        case .photoOnly: hasLayout && (isPhotoOnly || !activeRolls.isEmpty)
        case .settings: true
        case .checkUpdates: updatesEnabled
        }
    }

    /// Single entry point for store actions. Host-only commands return false.
    /// Resolve the context target immediately so an asynchronous preview or a
    /// later click cannot redirect the command to another photo.
    @discardableResult
    func perform(_ command: StudioCommand, source: StudioCommand.Source = .menu,
                 extending: Bool = false, stripState: FilmStripSplitState? = nil, albumStem: String? = nil) -> Bool {
        guard canPerform(command, source: source) else {
            // A menu greys the item out; a key would do nothing without a word.
            guard source == .keyboard, let reason = refusal(of: command) else { return false }
            statusNotice = reason
            return true
        }
        if lightbox != nil, !staysInLightbox(command) { closeLightbox() }
        if testStrip != nil, !command.staysInTestStrip {
            cancelTestStrip()
            // The picks are what one would take back here, not the edit before.
            if command == .undo { return true }
        }
        var photo: UUID?
        var roll: FilmRoll?
        switch source {
        case .photo(let id):
            photo = id
            if command != .relinkPhoto,
               command == .copy || command == .reveal || !selectedAssetIDs.contains(id) {
                selectAssetWithoutWaiting(id)
            }
        case .roll(let id): roll = activeRoll(id)
        default: break
        }
        switch command {
        case .importPhotos: importWithPanel()
        case .cancelImport: cancelImport()
        case .lightCheck: if let profile = activeFlatFieldProfile { showLightCheck(profile) }
        case .retakes: findRetakes(roll?.id)
        case .scanRigs: openScanRigs(roll?.id)
        case .cancelShare: cancelShare()
        case .tether: if tether != nil { stopTether() } else { beginTether(into: roll?.id) }
        case .exportSelection: exportSelection()
        case .exportPrevious: beginExport(selectedAssets, previous: true)
        case .reexportChanged: reexportChanged(source)
        case .exportQueue: isShowingExportQueue = true
        case .contactSheet: if let roll { beginContactSheet(ofRoll: roll.id) } else { beginContactSheet() }
        case .webAlbum: if let roll { beginWebAlbum(ofRoll: roll.id) } else { beginWebAlbum() }
        case .frameLog: showFrameLog(ofRoll: roll?.id)
        case .newAlbum: newAlbum()
        case .renameFiles: beginRename()
        case .moveToRoll: beginMove()
        case .splitRoll: beginSplit(at: photo ?? selectedAssetID)
        case .goToRoll: goToRoll(of: photo ?? selectedAssetID)
        case .yearbook: showYearbook()
        case .editAlbum: if let album = album(for: source) { editAlbum(album.id) }
        case .deleteAlbum:
            if let album = photoAlbum(for: source) { deletePhotoAlbumWithConfirmation(album.id) }
            else if let album = album(for: source) { deleteAlbumWithConfirmation(album.id) }
        case .newPhotoAlbum: newPhotoAlbum(collecting: false, stem: albumStem)
        case .albumFromSelection: newPhotoAlbum(collecting: true, stem: albumStem)
        case .renameAlbum: if let album = photoAlbum(for: source) { renamePhotoAlbumWithPrompt(album.id) }
        case .toggleAlbum(let id): toggleAlbum(id)
        case .removeFromAlbum: removeSelectionFromAlbum()
        case .arrange(let step): arrange(step)
        case .backupNow: backUpNow()
        case .restoreArchive: chooseRestoreArchive()
        case .cancelArchive: cancelArchive()
        case .recoverLibrary: presentLibraryRecovery()
        case .copy: copyAdjustments()
        case .copyPhotos: copyPhotos()
        case .externalEdit: editExternally()
        case .stitch: stitchSelection()
        case .threeLight: reviewThreeLight()
        case .exposureBracket: reviewExposureBracket()
        case .printPhotos: beginPhotoPrint()
        case .composeFrames: beginFrameSequence()
        case .paste: pasteAdjustments()
        case .selectivePaste: pasteAdjustmentsSelectively()
        case .reuse: reuseLastDevelopment()
        case .inspector: return false // Host UI
        case .filmstrip: return false // Host UI
        case .zoom where lightbox?.isSurvey == true, .actualPixels where lightbox?.isSurvey == true:
            surveyZoomRequest = (surveyZoomRequest.number &+ 1, command == .actualPixels)
        case .actualPixels: actualPixelsRequest &+= 1
        case .previous where lightbox != nil: stepLightbox(-1)
        case .next where lightbox != nil: stepLightbox(1)
        case .first where lightbox != nil: showLightboxBoundary(last: false)
        case .last where lightbox != nil: showLightboxBoundary(last: true)
        case .trash where lightbox != nil: trashInLightbox()
        case .compare where lightbox != nil: lightbox?.showsOriginal.toggle()
        case .previous: Task { await self.selectAdjacentAsset(offset: -1, extendingSelection: extending) }
        case .next: Task { await self.selectAdjacentAsset(offset: 1, extendingSelection: extending) }
        case .previousRow: Task { await self.selectAdjacentRow(down: false, extendingSelection: extending) }
        case .nextRow: Task { await self.selectAdjacentRow(down: true, extendingSelection: extending) }
        case .selectAll: selectAllVisible()
        case .deselect: clearSelection()
        case .palette: showsCommandPalette = true
        case .search: searchRequest &+= 1
        case .filterRolls: wantsRollFilter = true
        case .groupRolls(let grouping): rollGrouping = grouping
        case .rate(let value): setRating(value)
        case .label(let label): setColorLabel(label)
        case .favorite: toggleFavoriteForSelection()
        case .split: beginFilmStripSplit()
        case .virtualCopy: createVirtualCopies()
        case .lock: toggleLock()
        case .reveal: revealSelectedOriginal()
        case .restore: restoreSelectionFromTrash()
        case .restoreRoll: restoreRollsOfSelection()
        case .emptyTrash: emptyTrashWithConfirmation()
        case .trash: moveSelectionToTrash()
        case .convert: convertSelected()
        case .treatAsSlide, .treatAsNegative, .treatAsBlackAndWhite:
            guard let kind = command.filmKind else { return false }
            if let roll { treatRoll(roll.id, as: kind) } else { treatSelection(as: kind) }
        case .reset: resetSelected()
        case .neutralBalance: beginNeutralWhiteBalanceSampling()
        case .autoBalance: balanceSelection()
        case .rollHeadroom: takeRollHeadroom()
        case .matchReference: beginMatch()
        case .greyPair: beginGreyPair()
        case .restoreFade: beginFade()
        case .addMask: addRadialLocalAdjustment()
        case .heal: toggleHealSpotEditing()
        case .detectDust: detectDust()
        case .finishEditing:
            if testStrip != nil { finishTestStrip() }
            else if let perspectiveCorners { applyPerspective(perspectiveCorners) }
            else if isSpatialEditing { finishSpatialEditing() } else if showsPrinterKeys { endPrinterKeys() } else if isComparing { endComparison() } else { endDensitometer() }
        case .savePreset: saveCurrentDevelopmentPresetWithPrompt()
        case .importPresets: importDevelopmentPresetWithPanel()
        case .shareRecipe: beginSharingRecipe()
        case .importRecipe: beginOpeningRecipe()
        case .exportPreset: exportActiveDevelopmentPresetWithPanel()
        case .renamePreset: renameActiveDevelopmentPresetWithPrompt()
        case .deletePreset: deleteActiveDevelopmentPresetWithConfirmation()
        case .reanalyze: reanalyzeSelectedFilm()
        case .editAperture:
            if isEditingFilmAperture {
                finishManualApertureEditing()
            } else {
                beginManualApertureEditing()
            }
        case .automaticAperture: restoreAutomaticAperture()
        case .batch: startBatchConversion()
        case .cancelBatch: cancelBatchOperation()
        case .compare: toggleOriginalPreview()
        case .rotateLeft: rotateSelection(clockwise: false)
        case .rotateRight: rotateSelection(clockwise: true)
        case .flip: flipSelectionHorizontally()
        case .level: beginStraightenLine()
        case .autoLevel: levelSelection()
        case .fitFrame: fitFrame()
        case .sharedRange: toggleSharedRange(ofRoll: roll?.id)
        case .ownRange: toggleOwnRange()
        case .whiteSource: beginWhiteSource(ofRoll: roll?.id)
        case .rollWhites: takeRollWhites(ofRoll: roll?.id)
        case .fixedDust: beginFixedDust(ofRoll: roll?.id)
        case .levelRoll: if let roll { beginLevel(ofRoll: roll.id) } else { beginLevelRoll() }
        case .resetGeometry: resetGeometryCorrection()
        case .crop: toggleCropEditing()
        case .cropRatio(let preset): setCropAspect(preset)
        case .cropGuide(let guide): setCropGuide(guide ?? cropGuide.next)
        case .resetCrop: resetCrop()
        case .calibrate: beginColorCheckerCalibration()
        case .whatsNew: releaseNotes = currentRelease
        case .revealLog: revealLog()
        case .shortcuts: return false // Host UI
        case .guide: openGuide()
        case .revealLibrary: platform.reveal(libraryFolderURL)
        case .histogram: showHistogram.toggle()
        case .overlay: showFilmAnalysisOverlay.toggle()
        case .clipping: toggleClippingOverlay()
        case .castView: toggleCastView()
        case .negativeHealth: toggleNegativeHealth()
        case .densitometer: toggleDensitometer()
        case .consistency: if let roll { showConsistency(ofRoll: roll.id) } else { toggleConsistency() }
        case .lightGroups: toggleLightGroups()
        case .survey: openLightbox(survey: true)
        case .lightbox: toggleLightbox()
        case .slideshow: toggleSlideshow()
        case .lightboxBackdrop:
            let all = LightboxBackdrop.allCases
            lightboxSettings.backdrop = all[(all.firstIndex(of: lightboxSettings.backdrop)! + 1) % all.count]
        case .lightboxDetails: lightboxSettings.showsDetails.toggle()
        case .secondDisplay: toggleSecondDisplay()
        case .secondDisplayOn(let id): openSecondDisplay(on: id)
        case .secondDisplayContent(let content): showOnSecondDisplay(content)
        case .secondDisplayLock: toggleSecondDisplayLock()
        case .loupeScale:
            let all = LightboxSettings.loupeScales
            lightboxSettings.loupeScale = all[((all.firstIndex(of: lightboxSettings.loupeScale) ?? -1) + 1) % all.count]
        case .compareWipe: toggleComparison(.wipe)
        case .compareSideBySide: toggleComparison(.sideBySide)
        case .saveSnapshot: saveSnapshotWithPrompt()
        case .applySnapshot(let id): applySnapshot(id)
        case .compareSnapshot(let id): beginComparison(comparison?.layout ?? .wipe, with: .snapshot(id))
        case .updateSnapshot(let id): updateSnapshot(id)
        case .renameSnapshot(let id): renameSnapshotWithPrompt(id)
        case .deleteSnapshot(let id): deleteSnapshot(id)
        case .applyPreset(let id): applyDevelopmentPreset(id)
        case .chooseStock(let id):
            if let id { setSelectedFilmStock(id) } else { clearSelectedFilmStock() }
        case .applyLook(let id): applyColorLook(id)
        case .applyTemplate(let id):
            guard let stripState, let draft = filmStripSplitDraft,
                  let template = allFilmStripTemplates.first(where: { $0.id == id }) else { return false }
            stripState.apply(template, to: draft)
        case .importTemplates: importFilmStripTemplatesWithPanel()
        case .exportTemplate(let id): exportFilmStripTemplateWithPanel(id)
        case .deleteTemplate(let id): deleteFilmStripTemplateWithConfirmation(id)
        case .first: Task { await self.selectBoundaryAsset(last: false) }
        case .last: Task { await self.selectBoundaryAsset(last: true) }
        case .zoom: zoomToggleRequest &+= 1
        case .cancelCrop: cancelCropEditing()
        case .nudgeCrop(let dx, let dy): nudgeCrop(dx: dx, dy: dy)
        case .cropOrientation: toggleCropOrientation()
        case .brushSmaller: stepHealBrushRadius(larger: false)
        case .brushLarger: stepHealBrushRadius(larger: true)
        case .removeSpot: removeSelectedHealSpot()
        case .findOriginals: chooseOriginals()
        case .relinkPhoto: if let photo { relinkRollContainingAsset(photo) }
        case .importRoll: if let roll { importWithPanel(into: roll.id) }
        case .rawPolicy(let policy): if let roll { setRAWOrientationPolicy(policy, for: roll.id) }
        case .convertRoll: if let roll { Task { await self.convertRoll(roll.id) } }
        case .exportRoll: if let roll { Task { await self.exportRoll(roll.id) } }
        case .packageRoll: if let roll { Task { await self.packageRoll(roll.id) } }
        case .renameRoll: if let roll { renameRollWithPrompt(roll.id) }
        case .filmStock: beginFilmStock(ofRoll: roll?.id)
        case .rollHistory: if let roll { openRollHistory(roll.id) }
        case .findNewPhotos: if let roll { findNewPhotos(ofRoll: roll.id) }
        case .relinkRoll: if let roll { relinkRollWithPanel(roll.id) }
        case .revealRoll: if let folder = roll?.sourceFolder { platform.reveal(folder) }
        case .removeRoll: if let roll { removeRollWithConfirmation(roll.id) }
        case .clearFilter: clearLibraryFilter()
        case .testStrip: if testStrip == nil { openTestStrip() } else { finishTestStrip() }
        case .printerKeys: togglePrinterKeys()
        case .burnEdges: burnEdges()
        case .printMap: beginPrintMap()
        case .fineTune(let control, let up): fineTune(control, up: up)
        case .undo: undoManager?.undo()
        case .redo: undoManager?.redo()
        case .sidebar: return false // Host UI
        case .photoOnly: togglePhotoOnly()
        case .settings: return false // Host UI
        case .checkUpdates: return false // Host UI
        }
        return true
    }
}
