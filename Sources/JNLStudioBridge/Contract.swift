import Foundation
import JNLCore
import JNLStudio

package let bridgeVersion = 1

enum Method: String, Codable {
    case hello = "studio.hello"
    case photoMenu = "studio.photoMenu"
    /// The rolls, albums, presets and films the command palette finds.
    case palette = "studio.palette"
    /// One reading for the pointer. It is not part of the state, which would
    /// have to be compared again for every step the pointer makes.
    case measure = "studio.measure"
    case curveTarget = "studio.curveTarget"
    case state = "studio.state"
    case command = "studio.command"
    case preview = "studio.preview"
    case cancel = "studio.cancel"
    case respond = "studio.respond"
    case close = "studio.close"
}

enum Event: String, Codable {
    case delta = "studio.delta"
    case state = "studio.state"
    case progress = "studio.progress"
    /// How far a check the user asked for has come. Not part of the state,
    /// which would have to be compared again several times a second.
    case update = "studio.update"
    /// How far an import has come. Not part of the state, for the same reason.
    case importing = "studio.importing"
    case startup = "studio.startup"
    case notice = "studio.notice"
    /// The user came back by a click on a system notification.
    case opened = "studio.opened"
    case prompt = "studio.prompt"
    case error = "studio.error"
}

struct Capabilities: Codable {
    let studio: Bool
    let sharedBuffers: Bool
    let pixelURL: Bool
}

struct Hello: Codable {
    let version: String
    let build: Int
    let bridgeVersion: Int
    let webView2: String
    let capabilities: Capabilities
}

struct Prompt: Codable {
    let id: UUID
    let title: [StudioPhrase]
    let message: [StudioPhrase]
    let accept: [StudioPhrase]
    /// A second way to go on; answered with `alternative`.
    let alternative: [StudioPhrase]?
    let cancel: [StudioPhrase]
    let initialText: [StudioPhrase]?
    let warning: Bool
    let candidates: [String]?
}

struct Progress: Codable {
    let revision: Int
    let batch: BatchOperationState?
}

enum NoticeAction: String, Codable {
    case reveal, queue, failures, undo, convertRoll, convertAll, reanalyze, blackAndWhite, unlock, locked
}

enum FailuresAction: String, Codable {
    case open, close, retry
}

struct FailuresCommand: Codable {
    let action: FailuresAction
}

struct FailedPhoto: Codable {
    let id: UUID
    let filename: String
    let reason: [StudioPhrase]
}

/// Present while the list is open.
struct FailuresState: Codable {
    let work: BatchFailureWork
    let photos: [FailedPhoto]
}

/// Empty once the import is over.
struct Importing: Codable {
    let progress: ImportProgress?
}

struct Notice: Codable {
    let message: [StudioPhrase]
    /// Offered inside the notice of a finished export or batch.
    let action: NoticeAction?
}

struct Opened: Codable {
    /// Something in the export queue wants attention.
    let queue: Bool
}

struct Answer: Codable {
    let id: UUID
    let text: String?
    /// The second way of `Prompt.alternative`.
    let alternative: Bool?
}

struct Cancel: Codable {
    let id: UUID
}

struct StudioError: Codable, LocalizedError {
    let code: String
    let message: String
    var details: [StudioPhrase]?
    var errorDescription: String? { message }

    static func localized(_ code: String, _ notice: StudioMessage) -> Self {
        Self(code: code, message: code, details: notice.parts)
    }

    static let invalid = Self(code: "invalid_params", message: "Invalid or stale Studio request.")
    static let unavailable = Self(code: "not_available", message: "This operation is unavailable.")
}

package struct PixelRequest: Codable, Sendable {
    package let assetID: UUID
    package let renderRevision: Int
    package let purpose: String
    package let revision: Int
    package let maxDimension: Int
    package let original: Bool
    package let region: NormalizedRect?
    package let editing: String?
    package var maskID: UUID?
    package let draft: Bool?
    /// One side of a comparison, as a finished picture: "current" for the
    /// photo itself, or "original", "snapshot:<id>", "preset:<id>" or
    /// "photo:<id>" for what it is compared with.
    package let reference: String?
    /// The finished picture on this gallery sheet, for the export settings.
    package let frame: ExportFrame?
    /// A page of the contact sheet being prepared. The asset is ignored.
    package let contactSheet: ContactSheetRecipe?
    package let page: Int?
    /// A page of the photos being printed. The asset is ignored.
    package let photoPrint: PhotoPrintSettings?
    /// A picture of the recipe panel, instead of the photo itself.
    package let recipe: RecipePicture?
    /// A cell of the open test strip.
    package let strip: TestStripValues?
    /// The page of dodging and burning being prepared.
    package let printMap: Bool?
    /// A photo in the open matching panel.
    package let match: MatchPicture?
    package var proofToken: UUID?
    package var sequenceToken: UUID?

    /// The composed preview is an opaque sRGB print raster. Keep the
    /// existing display pipeline for every other preview purpose.
    package var previewColorSpace: String { sequenceToken == nil ? "display-p3" : "srgb" }
}

enum Appearance: String, Codable {
    case dark, light, system, contrast
}

struct Preferences: Codable {
    /// Absent means the system language.
    var language: InterfaceLanguage?
    var appearance: Appearance
    var autoAdvance: Bool
    var previewQuality: PreviewQuality
    var showsFilmstrip: Bool
    var showHistogram: Bool
    var photoScope: PhotoScope?
    var foldedSections: [DevelopmentSection]?
    var showClipping: Bool?
    var brush: Double?
    var sensitivity: Double?
    var layout: WorkspaceLayout?
    var presetPreview: Bool?
    var convertsImports: Bool?
    var balancesColour: Bool?
    var keepsQuietScenes: Bool?
    var exportAuthor: String?
    var exportCopyright: String?
    /// Absent means the sharing size.
    var dragOut: DragOutFormat?
    /// Absent means the standard size.
    var textSize: InterfaceTextSize?
    /// Name of the program photos are retouched in.
    var editor: String?
    /// Absent means on.
    var notifies: Bool?
    /// View-only printer/paper soft proof. Absent for sessions that never
    /// configured a profile so older bridge consumers remain unchanged.
    var softProof: SoftProofPreferences?
}

/// How the window was left: which panes show and how wide they are.
struct WorkspaceLayout: Codable {
    let sidebar: Bool
    let inspector: Bool
    let sidebarWidth: Double
    let contactWidth: Double
    let inspectorWidth: Double
    let thumbnail: Double
}

struct PreferencePatch: Codable {
    var language: InterfaceLanguage?
    let layout: WorkspaceLayout?
    let appearance: Appearance?
    let autoAdvance: Bool?
    let previewQuality: PreviewQuality?
    let showsFilmstrip: Bool?
    let showHistogram: Bool?
    let brush: Double?
    let sensitivity: Double?
    let photoScope: PhotoScope?
    let foldedSections: [DevelopmentSection]?
    let showClipping: Bool?
    let cropGuide: CropGuide?
    let presetPreview: Bool?
    let convertsImports: Bool?
    let balancesColour: Bool?
    let keepsQuietScenes: Bool?
    let exportAuthor: String?
    let exportCopyright: String?
    /// A command chosen in the palette.
    let recentCommand: String?
    let dragOut: DragOutFormat?
    let textSize: InterfaceTextSize?
    let notifies: Bool?
    let softProof: SoftProofPatch?
    let pickSoftProof: Bool?
}

struct SoftProofPatch: Codable {
    let enabled: Bool?
    let profilePath: String?
    let intent: SoftProofIntent?
    let gamutWarning: Bool?
}

enum Maximum: String, Codable {
    case manual, automatic, neutralHighlight, limited, roll
}

struct DensityStatus: Codable {
    let filmBaseOrigin: DensityFilmBaseOrigin
    let maximumSource: Maximum
    let densityRange: RGBValue
    let legacyFallback: Bool?
    let staleReferences: Bool?
    let sharedRange: SharedRangeRole?
}

enum Protection: String, Codable {
    case locked, damaged, readonly, saveFailed
}

enum UpdateStatus: String, Codable {
    case idle, checking, ready, failed, current
}

// Never transmit a 65³ LUT or duplicate one for each queued export.
struct CubeSummary: Codable {
    let size: Int
    let title: String
    let domainMin: RGBValue
    let domainMax: RGBValue
}

struct LookSummary: Codable {
    let id: UUID
    let name: String
    let sourceFilename: String
    let importedAt: Date
    let cube: CubeSummary

    init(_ look: ColorLook) {
        id = look.id
        name = look.name
        sourceFilename = look.sourceFilename
        importedAt = look.importedAt
        cube = CubeSummary(size: look.cube.size, title: look.cube.title,
                           domainMin: look.cube.domainMin, domainMax: look.cube.domainMax)
    }
}

struct JobSummary: Codable {
    let id: UUID
    let asset: FilmAsset
    let colorLook: LookSummary?
    let flatFieldProfile: FlatFieldProfile?
    let destinationURL: URL
    let recipe: ExportRecipe
    let metadata: ExportMetadata?
    let status: ExportJobStatus
    let createdAt: Date
    let startedAt: Date?
    let finishedAt: Date?
    let failureMessage: String?
    let cancellationRequested: Bool
    let skipped: Bool?
    let retryBlocked: Bool?

    init(_ job: ExportJob) {
        id = job.id
        asset = job.asset
        colorLook = job.colorLook.map(LookSummary.init)
        flatFieldProfile = job.flatFieldProfile
        destinationURL = job.destinationURL
        recipe = job.recipe
        metadata = job.metadata
        status = job.status
        createdAt = job.createdAt
        startedAt = job.startedAt
        finishedAt = job.finishedAt
        failureMessage = job.failureMessage
        cancellationRequested = job.cancellationRequested
        skipped = job.skipped
        retryBlocked = job.hasMissingSnapshot
    }
}

struct ContactSheetState: Codable {
    let count: Int
    let title: String
    let revision: Int
    let printed: Int?
    let files: [String]
    /// What became of the sheet that went to a printer last.
    let sent: [StudioPhrase]?
}

struct FrameSequenceState: Codable {
    let token: UUID
    let order: [UUID]
    let revision: Int
    let settings: FrameSequenceSettings
    let prepared: Int
    let preparing: Bool
    let canUndo: Bool
    let width: Int?
    let height: Int?
    let problem: [StudioPhrase]?
    let exportBlock: [StudioPhrase]?
}

struct PhotoPrintState: Codable {
    let sequence: FrameSequenceState?
    let sequenceBlock: [StudioPhrase]?
    let count: Int
    let offline: [String]
    let undeveloped: [String]
    let printed: Int?
    /// Name, width and height in millimetres of the paper in the preview.
    let paper: String
    let width: Double
    let height: Double
}

struct WebAlbumState: Codable {
    /// The first photos, for the preview.
    let photos: [UUID]
    let count: Int
    let leftOut: Int
    let title: String
    let details: String
    let note: String
    let written: Int?
    let file: String?
}

struct LevelLineState: Codable {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double
}

struct LevelFrameState: Codable {
    let id: UUID
    let status: LevelStatus
    /// From how the photo is now.
    let turn: Double?
    /// The turn the photo already has.
    let current: Double
    let reference: LevelReference?
    let isIncluded: Bool
    let lines: [LevelLineState]
}

struct AutoLevelState: Codable {
    let title: String
    let leftOut: Int
    let reference: LevelReference
    let frames: [LevelFrameState]
}

struct FixedDustFindState: Codable {
    let id: Int
    /// On the scan, from its top left corner.
    let path: [NormalizedPoint]
    /// Of the shorter side.
    let radius: Double
    /// Photos that would be repaired there.
    let photos: Int
    let isIncluded: Bool
}

/// The open look at dust that lies at the same place of every scan.
struct FixedDustState: Codable {
    let title: String
    let phase: FixedDustPhase
    let seen: Int
    let total: Int
    let summary: String
    let summaryParts: [StudioPhrase]?
    /// Width / height of the scans.
    let aspect: Double
    let finds: [FixedDustFindState]
    /// Photos that change with the chosen places.
    let changes: Int
}

struct MatchFrameState: Codable {
    let id: UUID
    let status: MatchStatus
    /// What the photo gets, in words.
    let label: String
    let labelParts: [StudioPhrase]?
    /// Changes with the picture after matching. Absent while there is none.
    let picture: String?
}

/// The open tool against faded dyes.
struct FadeState: Codable {
    let phase: FadePhase
    let summary: String
    let summaryParts: [StudioPhrase]?
    let strength: Double
    let isBusy: Bool
    /// Photos that can be measured together, 0 if there is only this one.
    let group: Int
    /// They are the selected ones, not the roll.
    let isSelection: Bool
    /// Photos that would take the values of the group once it is measured.
    let targets: Int
}

/// The open two-point grey tool.
struct GreyPairState: Codable {
    /// On the scan. At most two.
    let points: [NormalizedPoint]
    /// Which of them is the dark one.
    let dark: Int?
    let summary: String
    let summaryParts: [StudioPhrase]?
    let isRefused: Bool
    /// How many other selected photos can take the same curves.
    let targets: Int
}

struct MatchState: Codable {
    let reference: UUID
    let brightness: Bool
    let colour: Bool
    let strength: Double
    let changes: Int
    let summary: String
    let summaryParts: [StudioPhrase]?
    let frames: [MatchFrameState]
}

struct TetherDraftState: Codable {
    let folder: String?
    let problem: TetherProblem?
    let existing: Int
    let includesExisting: Bool
    /// The roll that is open, if any.
    let roll: String?
    let usesRoll: Bool
    let name: String
    let canStart: Bool
}

struct TetherFailureState: Codable {
    let filename: String
    let reason: TetherFailure
}

struct TetherSessionState: Codable {
    let folder: String
    let roll: String
    let status: TetherStatus
    let received: Int
    let unseen: Int
    let failures: [TetherFailureState]
    let exported: Int
    let exportFailed: Int
    let outdated: Int
    let stopped: TetherExportProblem?
    /// About the photo that came in last.
    let warnings: [ScanWarning]?
}

struct TetherState: Codable {
    let settings: TetherSettings
    let autoExports: Bool
    let recipeName: String
    let destination: String?
    let exportProblem: TetherExportProblem?
    let draft: TetherDraftState?
    let session: TetherSessionState?
}

struct RecipeValue: Codable {
    let title: [StudioPhrase]
    let value: [StudioPhrase]
}

struct FrameLogState: Codable {
    let rollID: UUID
    let rows: [FrameLogRow]
    let numbering: FrameNumbering
    let preview: FrameImportPreview?
    let isReading: Bool
    /// The answer to the last action.
    let notice: [StudioPhrase]?
    let isWarning: Bool
}

/// The notes of the selected photo, in the order of `FrameRecordField`.
struct RecordState: Codable {
    let values: [String]
    let exposureValue: String?
}

struct AlbumDraftState: Codable {
    let album: SmartAlbum
    let isNew: Bool
    /// Photos that fit the rules as they are now.
    let count: Int
    let canSave: Bool
    /// What the library already knows, per text field.
    let suggestions: [String: [String]]
    /// Parts of the search that no rule finds in just the same way.
    let leftOut: [String]
}

struct LightGroupsState: Codable {
    let groups: [LightGroup]
    let ungrouped: Int
    let note: [StudioPhrase]
    /// The one that is selected.
    let selected: Int?
    let matchRefusal: [StudioPhrase]?
}

/// The film base and density range the frames of the roll share.
struct SharedRangeState: Codable {
    let isOn: Bool
    let shared: Int
    let alone: Int
    /// Why the roll cannot share them.
    let refusal: [StudioPhrase]?
}

struct WhiteSourceChoice: Codable {
    let id: UUID
    let name: String
    let filmStock: String
    let frames: Int
    let hasSameStock: Bool
    let hasSameCamera: Bool
}

/// The open panel “white from another roll”.
struct WhiteSourceState: Codable {
    let title: String
    let current: String?
    let choices: [WhiteSourceChoice]
    let selected: UUID?
    let isSearching: Bool
    /// Photos to look at before and after.
    let samples: [UUID]
    let changes: Int
    let summary: String
    let summaryParts: [StudioPhrase]?
}

struct ConsistencyState: Codable {
    let rollID: UUID
    let report: RollConsistencyReport
    /// The result in a sentence, followed by what may have caused it.
    let notes: [[StudioPhrase]]
    /// Frames still to be measured.
    let pending: Int
    /// Developed frames without a white of their own that could take the roll's.
    let withoutWhite: Int
    let range: SharedRangeState
    /// The roll that lends its white.
    let whiteSource: String?
    /// Why the outliers cannot be matched to the photo in view.
    let matchRefusal: [StudioPhrase]?
    /// The frame of the previewed photo.
    let current: UUID?
    /// Present while the frames are shown by their light.
    let lights: LightGroupsState?
}

struct DensitometerState: Codable {
    /// False while a tool, or another picture, is on screen.
    let isReady: Bool
    /// The share of the picture in each zone; empty until it is measured.
    let zones: [Double]
    /// The zone tinted in the picture.
    let zone: Int?
    let spots: [DensitometerSpotState]
    let range: DensitometerRange?
    /// Where zero density comes from. Missing for a positive scan.
    let base: DensityFilmBaseOrigin?
}

struct DensitometerSpotState: Codable {
    let id: UUID
    /// Relative to the picture on screen (top left).
    let x: Double
    let y: Double
    let reading: DensityReading?
}

struct PhotoSize: Codable {
    let width: Int
    let height: Int
}

struct LightboxState: Codable {
    let viewID: UUID
    let survey: [UUID]?
    /// Of the finished photos at 100 %, in the order of `survey`; zero while unknown.
    let surveySizes: [PhotoSize]?
    let isPlaying: Bool
    let showsOriginal: Bool
    /// The photo on screen, counted from one, and how many there are.
    let position: Int
    let count: Int
    /// Roll, film and camera of the photo.
    let details: [String]
    let mark: LightboxMark?
}

struct VideoExportState: Codable {
    let phase: SlideshowVideoPhase
    let progress: Double
    let output: String?
    let error: String?
    let count: Int
    let settings: SlideshowVideoSettings
}

struct RecipeState: Codable {
    let mode: RecipeMode
    let revision: Int
    /// The photo on the card, or the one the recipe is tried on.
    let assetID: UUID?
    let name: String
    let note: String
    /// The film of the photo's roll.
    let rollStock: String
    let includesFilmStock: Bool
    /// The film the recipe was made for.
    let filmStock: String
    let values: [RecipeValue]
    let link: String?
    let isRead: Bool
    let failure: [StudioPhrase]?
    let isBusy: Bool
    let lacksColorLook: Bool
    let isForAnotherFilm: Bool
    let canApply: Bool
    let file: String?
    let preset: String?
}

struct StudioState: Codable {
    let bridgeVersion: Int
    let revision: Int
    let picture: PictureMap?
    let wholePicture: PictureMap?
    /// The lines over the crop, on the crop.
    let cropGuide: CropGuide
    let cropGuideLines: [CropGuideLine]?
    let nearCropFormat: CropAspectPreset?
    let cropWidth: Int?
    let cropHeight: Int?
    let histogram: HistogramData?
    let healProposals: [UUID]?
    let stripRevision: Int?
    let density: [String: DensityStatus]
    let stripReady: UUID?
    let stripLayout: StripLayout?
    let stripAnalyses: [String: FilmStripSegmentation]
    var rolls: [FilmRoll]
    var missingOriginals: [UUID]
    /// Nearby folders that may be a renamed source location. The user must
    /// choose a candidate before any relink occurs.
    let renamedFolderOffer: RenamedFolderOffer?
    /// Edited since their last export.
    let changedExports: [UUID]
    let degraded: [String: String]
    /// Hints about how a photo was scanned. Absent without any.
    let scanWarnings: [String: [ScanWarning]]?
    /// One roll-level capture hint per affected roll.
    let rollExposureHints: [String: String]?
    var renderRevisions: [String: Int]
    var metadata: [String: ImageMetadata]
    let selectedAssetID: UUID?
    let selectedAssetIDs: [UUID]
    let selectedRollID: UUID?
    let selectedSection: LibrarySection
    let searchText: String
    let shortcutOverrides: [String: ShortcutBinding]
    let shortcutIssue: [StudioPhrase]?
    /// The sidebar: which rolls show, and under which headings.
    let rollList: RollList
    let selectedAlbumID: UUID?
    let smartAlbums: [SmartAlbum]
    let albumEditRefusal: [StudioPhrase]?
    let photoAlbums: [PhotoAlbumState]
    /// The open album shows its own order. Absent when it does not.
    let albumOrder: Bool?
    let albumDraft: AlbumDraftState?
    let yearbook: Yearbook?
    let renameDraft: RenameDraft?
    let moveDraft: MoveDraft?
    let stockDraft: FilmStockDraft?
    let newPhotosDraft: NewPhotosDraft?
    let threeLightDraft: ThreeLightDraft?
    let threeLightRefusal: [StudioPhrase]?
    let exposureBracketDraft: ExposureBracketDraft?
    let exposureBracketRefusal: [StudioPhrase]?
    let rollHistory: RollHistory?
    let filmStocks: [FilmStockChoice]
    /// The roll whose development record could be taken over.
    let processingSource: String?
    let releaseNotes: ReleaseNotes?
    let libraryFilter: LibraryFilter
    let sortOrder: AssetSortOrder
    var filteredAssets: [UUID]
    let counts: [String: Int]
    let preferences: Preferences
    let developmentPresets: [DevelopmentPreset]
    let filmStripTemplates: [FilmStripTemplate]
    let colorLooks: [LookSummary]
    let activeDevelopmentPresetID: UUID?
    let pasteGroups: [String]
    let linkDevelopment: Bool?
    let presetAmount: Double?
    let editHistory: [EditStep]?
    let editPosition: Int?
    let undoTarget: [StudioPhrase]?
    let redoTarget: [StudioPhrase]?
    let canUndo: Bool
    let canRedo: Bool
    let adjustmentClipboard: AdjustmentClipboard?
    let lastDevelopedID: UUID?
    let printer: PrinterKeys?
    let testStrip: TestStripState?
    let exportDraftIDs: [UUID]?
    let exportDateNotice: [StudioPhrase]?
    let exportSetupReason: [StudioPhrase]?
    let previousExportSummary: String?
    /// What was asked for as well but cannot be exported yet.
    let exportSkipped: ExportSkipped?
    let exportSameName: SameNamePolicy
    let exportPreflight: ExportPreflight?
    let exportProof: ExportProofState?
    let exportProofBlock: ExportProofFailure?
    let exportProofEstimate: ExportProofEstimate?
    let exportRecipe: ExportRecipe
    let exportPlans: ExportPlans
    let exportDestinationFolder: String
    let exportSettingsFolder: String?
    let exportJobs: [JobSummary]
    let contactSheet: ContactSheetState?
    let contactSheetRecipe: ContactSheetRecipe
    let photoPrint: PhotoPrintState?
    let photoPrintSettings: PhotoPrintSettings
    let sequenceExportProgress: Double?
    let webAlbum: WebAlbumState?
    let webAlbumRecipe: WebAlbumRecipe
    let recipe: RecipeState?
    let consistency: ConsistencyState?
    let failures: FailuresState?
    let densitometer: DensitometerState?
    /// Casts are shown at four times their strength.
    let castView: Bool?
    /// The filter to begin with under an enlarger, for black-and-white film.
    let paperAdvice: [StudioPhrase]?
    let negative: NegativeState?
    let filmEdge: FilmEdgeState?
    let filmEdgeMount: FilmEdgeMountState?
    let printMap: PrintMapState?
    let printMapSettings: PrintMapSettings
    let autoLevel: AutoLevelState?
    let copyCheck: CopyCheck?
    let lightCheck: LightCheck?
    let fixedDust: FixedDustState?
    let whiteSource: WhiteSourceState?
    let retakes: RetakeSession?
    let scanRigs: ScanRigState?
    let defaultRigName: String?
    let match: MatchState?
    let fade: FadeState?
    let greyPair: GreyPairState?
    let tether: TetherState?
    let frameLog: FrameLogState?
    let record: RecordState?
    let lightbox: LightboxState?
    let lightboxSettings: LightboxSettings
    let videoExport: VideoExportState?
    let secondDisplay: SecondDisplayState
    let queuePaused: Bool
    let queueProblem: [StudioPhrase]?
    let batch: BatchOperationState?
    /// Photos on their way to the clipboard or to another program.
    let sharing: SharePreparation?
    /// JNL's own photos are being dragged, so the window takes no drop.
    let draggingOut: Bool?
    /// The line that explains the orange mask, under the first roll.
    let maskHint: Bool?
    let firstRollHint: FirstRollHint?
    let firstRollReviewCount: Int?
    let libraryFolderURL: URL
    let interruptedImport: InterruptedImport?
    let recoveryBackupDate: Date?
    let archive: ArchiveStatus
    let libraryCheck: LibraryCheckReport?
    let backupDate: Date?
    let protection: Protection?
    let backupWarning: Bool
    let update: UpdateStatus
    let updateFailure: String?
    let restartBlocked: Bool?
    let version: String
    let availableVersion: String
    let enabledCommands: [String]?
}

struct AssetReplacement: Codable {
    let roll: Int
    let index: Int
    let asset: FilmAsset
}

/// The small state fields are replaced together, including absent optionals.
/// Only the library-sized collections have incremental semantics.
struct StateDelta: Codable {
    let baseRevision: Int
    let state: StudioState
    let replacements: [AssetReplacement]
    let reuseFilter: Bool
    let reuseMissing: Bool
}

struct RigSummary: Codable {
    let id: UUID
    let name: String
    let policy: RAWOrientationPolicy
    let turns: Int
    let flipped: Bool
    let flat: String?
    let created: Date?
    let preset: String?
    let presetKey: String?
}

struct ScanRigState: Codable {
    let items: [RigSummary]
    let defaultID: UUID?
    let target: String?
    let canSave: Bool
    let canApply: Bool
    let canEdit: Bool
    let full: Bool
    let progress: ImportProgress?
}

enum CopyCheckAction: String, Codable {
    case open, latest, focus, blank, cancel, close
}

struct CopyCheckCommand: Codable {
    let action: CopyCheckAction
}

enum LightCheckAction: String, Codable {
    case open, compare, save, close
}

struct LightCheckCommand: Codable {
    let action: LightCheckAction
    let labels: [String: String]?
}

enum RetakesAction: String, Codable {
    case open, dismiss, survey, keep, close
}

struct RetakesCommand: Codable {
    let action: RetakesAction
    let rollID: UUID?
    let groupID: UUID?
    let keepID: UUID?
    let sourceID: UUID?
}

enum ScanRigsAction: String, Codable {
    case open, save, choose, apply, delete, close
}

struct ScanRigsCommand: Codable {
    let action: ScanRigsAction
    let id: UUID?
    let rollID: UUID?
    let name: String?
    let presetID: UUID?
}

enum CommandName: String, Codable {
    case copyCheck, lightCheck
    case fixedDust, whiteSource
    case retakes
    case scanRigs
    case photo, crop, cropDrag, resetGeometry, prepareExport, checkExport, cancelExport, exportProof
    case firstRoll
    case select, browse, mark, lock, adjust, aperture, convert, treatAsSlide, treatAsNegative, treatAsBlackAndWhite, reanalyze, autoBalance, rollHeadroom, match, greyPair, fade, reset, undo, redo
    case archive, libraryCheck
    case findOriginals, copy, trash, restore, restoreRoll, empty, cancelBatch, cancelImport, cancelShare, copyPhotos, externalEdit, stitch, threeLight, exposureBracket, chooseEditor, dragOut, syncDensity, syncChart, recommend
    case rotateLeft, rotateRight, flip, dismissWarning, checkUpdates, hideUpdate, restartUpdate, paste, sample
    case heal, level, detect, batch, `import`, resolveImport, roll, preset, look, template, split, preferences
    case export, queue, recover, analyzeStrip, editStrip, rollArchive, processing, snapshot, virtualCopy, contactSheet, photoPrint, recipe, consistency, lightbox, frameLog, words, album, yearbook, webAlbum, exportPlan, densitometer, autoLevel, tether
    case castView, negative, filmEdge, printMap, burnEdges, movePhotos, filmStock, rollHistory, newPhotos, explain, rollList, photoAlbum, reuse, printerKeys, fineTune, speedEdit, testStrip, jumpToStep, renameFiles, shortcut, whatsNew, closeNotes, revealLog, failures, openPlace, goToRoll, secondDisplay, videoExport
}

enum ArchiveAction: String, Codable {
    case choose, now, stop, restore, cancel
}

struct ArchiveCommand: Codable {
    let action: ArchiveAction
}

enum LibraryCheckAction: String, Codable {
    case start, cancel, apply, close
}

struct LibraryCheckCommand: Codable {
    let action: LibraryCheckAction
    let rollID: UUID?
    let checksums: Bool?
    let id: UUID?
    let change: LibraryCheckChange?
}

enum TestStripAction: String, Codable {
    case open, close, finish, take, focus, move, page, step
}

struct TestStripCommand: Codable {
    let action: TestStripAction
    /// The cell, row by row, for `take` and `focus`.
    let index: Int?
    let dx: Int?
    let dy: Int?
    let page: TestStripPage?
    let step: TestStripStep?
}

struct FineTuneCommand: Codable {
    let control: FineTuneControl
    let up: Bool
    /// A third of the step.
    let fine: Bool?
    /// One press of the key.
    let group: UUID?
}

/// A held key and a wheel, a drag or the arrows.
struct SpeedEditCommand: Codable {
    let control: SpeedEditControl
    /// So much further than the last one, in the unit the control shows.
    let by: Double?
    let reset: Bool?
    /// The hold: all it changes is one undo step.
    let group: UUID
}

/// The selection either way, or this photo unlocked.
struct LockCommand: Codable {
    let unlock: UUID?
}

struct JumpToStepCommand: Codable {
    let id: UUID
}

struct CommandHeader: Codable {
    let type: CommandName
}

enum Selection: String, Codable {
    case single, toggle, range, all
}

struct PhotoTarget: Codable {
    let id: UUID
}

struct PaletteQuery: Codable {
    let text: String
}

struct PaletteResults: Codable {
    let places: [PalettePlace]
    /// Commands chosen before, newest first.
    let recentCommands: [String]
}

struct OpenPlaceCommand: Codable {
    let target: PaletteTarget
    let id: String
}

struct PhotoMenu: Codable {
    let commands: [String]
}

struct CurvePress: Codable {
    let id: UUID
    let x: Double
    let y: Double
    let channel: CurveChannel
}

struct Measurement: Codable {
    let reading: DensityReading?
}

enum DensitometerAction: String, Codable {
    case toggle, add, move, remove, clear, zone
}

struct DensitometerCommand: Codable {
    let action: DensitometerAction
    let id: UUID?
    /// Relative to the picture on screen (top left).
    let x: Double?
    let y: Double?
    let zone: Int?
}

enum PrintMapAction: String, Codable {
    case open, edit, save, reveal, close
}

struct PrintMapCommand: Codable {
    let action: PrintMapAction
    let settings: PrintMapSettings?
}

struct BurnEdgesCommand: Codable {
    /// The new mask of the photo in view.
    let id: UUID?
}

struct PrintMapLineState: Codable {
    let action: [StudioPhrase]
    let time: [StudioPhrase]
}

struct PrintMapState: Codable {
    let assetID: UUID
    let lines: [PrintMapLineState]
    let revision: Int
    let isBusy: Bool
    let file: String?
}

enum NegativeAction: String, Codable {
    case toggle, measure, measureRoll, stop
}

struct NegativeCommand: Codable {
    let action: NegativeAction
}

enum FilmEdgeAction: String, Codable {
    case chooseSource, clearSource, setChoice, cancelMeasurement
}

struct FilmEdgeCommand: Codable {
    let action: FilmEdgeAction
    let sourceID: UUID?
    let choice: FilmEdgeChoice?
    let format: FilmEdgeFormat?
}

struct FilmEdgeState: Codable {
    let measurement: FilmEdgeMeasurementStatus
    let sourceAssetID: UUID?
    let sourceFormat: FilmEdgeFormat?
    let blocked: String?
    let sourceAvailable: Bool
    /// Frames of the roll that can lend their edge, the likely ones first.
    let candidates: [UUID]
}

/// The film around the picture on the stage. The picture keeps its place and
/// size; the film lies behind it and sticks out on all sides.
struct FilmEdgeMountState: Codable {
    let canvas: FilmEdgePixelSize
    let pictureFrame: NormalizedRect
    let tone: BorderTone
    let film: String
    let paper: String
    /// An SVG path, in percent of the canvas from its top left.
    let holes: String
}

/// How the negative itself was exposed, for the section under the histogram.
struct NegativeState: Codable {
    let status: NegativeStatus
    let verdict: NegativeVerdict?
    let summary: [StudioPhrase]
    let thinnest: Double?
    let densest: Double?
    let bareShare: Double?
    let roll: [StudioPhrase]?
    let unmeasured: Int
    let pending: Int?
    /// The lines to copy.
    let lines: [[StudioPhrase]]
    let isOpen: Bool
}

/// The full-screen photo on another display.
struct SecondDisplayState: Codable, Equatable {
    /// Where it can go.
    let displays: [ConnectedDisplay]
    let content: SecondDisplayContent
    let displayID: String?
    let isOpen: Bool
    let isLocked: Bool
    let photos: [UUID]
    /// What the lightbox tells about a single photo.
    let details: [String]?
}

enum SecondDisplayAction: String, Codable {
    case toggle, close, display, content, lock
}

struct SecondDisplayCommand: Codable {
    let action: SecondDisplayAction
    let display: String?
    let content: SecondDisplayContent?
}

struct CastViewCommand: Codable {
    /// Switches over without it.
    let on: Bool?
}

struct PhotoCommand: Codable {
    let id: UUID
    let action: String
}

enum CropAction: String, Codable {
    case open, ratio, orientation, nudge, cancel, perspective
}

struct CropCommand: Codable {
    let id: UUID
    let action: CropAction
    let corners: [NormalizedPoint]?
    let aspect: CropAspectPreset?
    /// Arrow-key steps.
    let dx: Int?
    let dy: Int?
}

enum CropGrip: String, Codable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case move, straighten
}

/// CSS pixels from the top-left corner of the picture.
struct CanvasPoint: Codable {
    let x: Double
    let y: Double
}

struct CropDragCommand: Codable {
    let id: UUID
    let group: UUID
    let grip: CropGrip
    let start: CanvasPoint
    let point: CanvasPoint
    let width: Double
    let height: Double
    let keepsShape: Bool
    let fromCenter: Bool
}

struct FirstRollCommand: Codable {
    let hint: FirstRollHint
    let action: FirstRollAction
}

struct PrepareExportCommand: Codable {
    let previous: Bool?
    let rollID: UUID?
    /// Only what was changed since its last export.
    let changed: Bool?
    /// Shows the last exported file of this photo instead.
    let reveal: UUID?
    /// What to do with the photos the open panel leaves out.
    let skipped: SkippedExportAction?
}

enum SkippedExportAction: String, Codable {
    case convert, select
}

enum ContactSheetAction: String, Codable {
    case open, print, send, cancel, reveal, close
}

enum PhotoPrintAction: String, Codable {
    case open, print, cancel, close
    case compose, earlier, later, changeSequence, undoSequence, exportSequence, printSequence
}

struct PhotoPrintCommand: Codable {
    let action: PhotoPrintAction
    let token: UUID?
    let frame: UUID?
    let sequence: FrameSequenceSettings?
    let group: UUID?
    let margin: Double?
    let settings: PhotoPrintSettings?
}

struct ContactSheetCommand: Codable {
    let action: ContactSheetAction
    let rollID: UUID?
    let recipe: ContactSheetRecipe?
}

enum ExportPlanAction: String, Codable {
    case select, subfolders, rollFolders, save, update, rename, delete
}

struct ExportPlanCommand: Codable {
    let action: ExportPlanAction
    let id: UUID?
    let recipe: ExportRecipe?
    let value: Bool?
}

enum WebAlbumAction: String, Codable {
    case open, write, cancel, reveal, close
}

struct WebAlbumCommand: Codable {
    let action: WebAlbumAction
    let rollID: UUID?
    let recipe: WebAlbumRecipe?
    let title: String?
    let note: String?
}

enum AutoLevelAction: String, Codable {
    case photo, fit, open, reference, include, all, apply, close
}

struct AutoLevelCommand: Codable {
    let action: AutoLevelAction
    let rollID: UUID?
    let id: UUID?
    let reference: LevelReference?
    let value: Bool?
}

enum FixedDustAction: String, Codable {
    case open, include, all, apply, close
}

struct FixedDustCommand: Codable {
    let action: FixedDustAction
    let rollID: UUID?
    let id: Int?
    let value: Bool?
}

enum WhiteSourceAction: String, Codable {
    /// `remove` gives the roll its own white again.
    case open, choose, apply, remove, close
}

struct WhiteSourceCommand: Codable {
    let action: WhiteSourceAction
    let rollID: UUID?
    let id: UUID?
}

enum FadeAction: String, Codable {
    /// `group` measures several photos, `apply` writes the result to them.
    case open, strength, group, apply, keep, discard
}

struct FadeCommand: Codable {
    let action: FadeAction
    let value: Double?
}

enum GreyPairAction: String, Codable {
    case open, place, move, nudge, keep, discard, apply
}

struct GreyPairCommand: Codable {
    let action: GreyPairAction
    /// On the scan.
    let point: NormalizedPoint?
    let index: Int?
    /// Shares of the picture as it is shown.
    let dx: Double?
    let dy: Double?
}

enum MatchAction: String, Codable {
    case open, outliers, settings, apply, close
}

struct MatchCommand: Codable {
    let action: MatchAction
    let brightness: Bool?
    let colour: Bool?
    let strength: Double?
}

enum TetherAction: String, Codable {
    case open, choose, draft, settings, destination, reexport, start, stop, newest, reveal, close
}

struct TetherCommand: Codable {
    let action: TetherAction
    let rollID: UUID?
    let name: String?
    let usesRoll: Bool?
    let includesExisting: Bool?
    let settings: TetherSettings?
    let sameName: SameNamePolicy?
}

struct ShortcutCommand: Codable {
    let slot: String?
    let binding: ShortcutBinding?
    let resetAll: Bool?
}

enum FilmStockAction: String, Codable {
    case open, apply, close
}

enum RollHistoryAction: String, Codable {
    case open, inspect, restore, close
}

struct RollHistoryCommand: Codable {
    let action: RollHistoryAction
    let rollID: UUID?
    let date: Date?
}

enum ThreeLightAction: String, Codable {
    case open, combine, close
}

struct ThreeLightCommand: Codable {
    let action: ThreeLightAction
    let id: UUID?
    let orders: [String]?
    let gains: [Double]?
}

enum ExposureBracketAction: String, Codable {
    case open, combine, close
}

struct ExposureBracketCommand: Codable {
    let action: ExposureBracketAction
    let id: UUID?
}

enum NewPhotosAction: String, Codable {
    case open, toggle, add, close
}

struct NewPhotosCommand: Codable {
    let action: NewPhotosAction
    let rollID: UUID?
    /// One of the files on offer.
    let file: String?
}

struct FilmStockCommand: Codable {
    let action: FilmStockAction
    let rollID: UUID?
    let name: String?
    let family: FilmStockFamily?
}

enum MovePhotosAction: String, Codable {
    case open, split, change, apply, close
}

struct MovePhotosCommand: Codable {
    let action: MovePhotosAction
    /// Nil is a new roll.
    let rollID: UUID?
    let name: String?
}

enum RenameFilesAction: String, Codable {
    case open, preview, apply, close
}

struct RenameFilesCommand: Codable {
    let action: RenameFilesAction
    let template: String?
}

enum RecipeAction: String, Codable {
    case share, open, edit, read, choose, copied, save, reveal, apply, preset, close
}

struct RecipeCommand: Codable {
    let action: RecipeAction
    let name: String?
    let note: String?
    let includesFilmStock: Bool?
    /// A pasted link, for `read`.
    let text: String?
}

enum FrameLogAction: String, Codable {
    case reviewImport, applyImport, cancelImport
    case open, close, set, fill, fillDates, number, `import`, export
}

struct FrameLogCommand: Codable {
    let action: FrameLogAction
    let rollID: UUID?
    let offset: Int?
    let overwrite: Bool?
    /// One frame of the table. Without it, `set` writes to the selection.
    let id: UUID?
    let field: FrameRecordField?
    let text: String?
    let numbering: FrameNumbering?
}

enum WordsAction: String, Codable {
    case set, rename, renamePrompt, delete, readSidecar
}

struct WordsCommand: Codable {
    let action: WordsAction
    let id: UUID?
    let title: String?
    let caption: String?
    let keywords: [String]?
    let addKeywords: [String]?
    let removeKeywords: [String]?
    let old: String?
    let new: String?
}

enum AlbumAction: String, Codable {
    case new, edit, change, save, cancel, delete
}

struct AlbumCommand: Codable {
    let action: AlbumAction
    let id: UUID?
    let album: SmartAlbum?
    /// The name in the language of the user interface if none was typed.
    let name: String?
}

enum YearbookAction: String, Codable {
    case open, close, album
}

struct YearbookCommand: Codable {
    let action: YearbookAction
    /// Opens this year; without it all years.
    let year: Int?
    let kind: YearbookKind?
    let label: String?
}

enum ConsistencyAction: String, Codable {
    case open, close, select, outliers
    /// Lends the white of the roll to frames without one.
    case whites
    /// One film base and density range for the roll, or each its own again.
    case range
    /// Takes the selected photos out of it, or back in.
    case ownRange
    /// Shows the frames in similar light, or the chart again.
    case groups
    /// Selects the photos of one group.
    case group
    /// Lets the photo in view set the colour for the others of its group.
    case matchGroup
}

struct ConsistencyCommand: Codable {
    let action: ConsistencyAction
    let rollID: UUID?
    /// The frame to `select`.
    let id: UUID?
    /// One kind of `outliers`. All of them without it.
    let issue: RollConsistencyIssue?
    /// Which `group`, counted from zero.
    let index: Int?
}

enum LightboxAction: String, Codable {
    case open, close, previous, next, first, last, play, pause, compare, settings, survey, focus, remove
}

struct LightboxCommand: Codable {
    let action: LightboxAction
    /// A survey photo for focus/remove, or the lightbox view for a held comparison.
    let id: UUID?
    let settings: LightboxSettings?
}

enum VideoExportAction: String, Codable {
    case open, start, cancel, retry
}

struct VideoExportCommand: Codable {
    let action: VideoExportAction
    let settings: SlideshowVideoSettings?
    let folder: String?
    let rollID: UUID?
    let albumID: UUID?
    let ids: [UUID]?
}

enum RowStep: String, Codable {
    case up, down
}

enum DragOutPlace: String, Codable {
    /// Over the page, where another window may lie; back over the page.
    case inside, back
}

/// Without a photo, the button went up again.
struct DragOutCommand: Codable {
    let id: UUID?
    let place: DragOutPlace?
}

struct SelectCommand: Codable {
    let id: UUID?
    let mode: Selection?
    /// The photo above or below, with this many photos per row.
    let row: RowStep?
    let columns: Int?
}

/// A key was pressed whose command is not available.
struct ExplainCommand: Codable {
    let action: String
}

enum RollListAction: String, Codable {
    case filter, group, toggle, open
}

/// Filters the rolls, sorts them into groups, folds a group and opens the
/// first roll found.
struct RollListCommand: Codable {
    let action: RollListAction
    /// The text of the filter, or the group to fold.
    let value: String?
    let grouping: RollGrouping?
}

/// The photos stay with Studio: this is sent with every change.
struct PhotoAlbumState: Codable {
    let id: UUID
    let name: String
    /// Every selected photo is in it.
    let holds: Bool
}

enum PhotoAlbumAction: String, Codable {
    case create, collect, rename, delete, toggle, remove, arrange
    /// The ends of a drag: into an album, between two photos, on a roll.
    case add, place, roll
}

struct PhotoAlbumCommand: Codable {
    /// The UI's localized stem, for avoiding collisions with existing names.
    let stem: String?
    let action: PhotoAlbumAction
    /// The album, or the roll.
    let id: UUID?
    /// The one that was dragged. The selection comes along if it belongs to it.
    let photo: UUID?
    let step: AlbumStep?
    /// The photo to drop it next to; the end of the album without one.
    let target: UUID?
    let after: Bool?
}

struct BrowseValues: Codable {
    let searchText: String?
    let sortOrder: AssetSortOrder?
    /// Back to the order of the album.
    let albumOrder: Bool?
    let selectedRollID: UUID?
    let selectedSection: LibrarySection?
    let selectedAlbumID: UUID?
    let libraryFilter: LibraryFilter?
}

struct BrowseCommand: Codable {
    let values: BrowseValues
}

struct MarkValues: Codable {
    let rating: Int?
    let colorLabel: Int?
    let isFavorite: Bool?
}

struct MarkCommand: Codable {
    let value: MarkValues
    let advance: Bool?
}

struct AdjustCommand: Codable {
    let id: UUID
    let values: AdjustmentPatch
    let clear: [String]?
    let group: String?
}

/// Empty, it brings back the frame that was found.
struct ApertureCommand: Codable {
    /// The side or corner that is dragged and the frame when it was grabbed,
    /// on the upright scan as it is shown. The distance is a share of that.
    let handle: CropGrip?
    let start: NormalizedRect?
    let dx: Double?
    let dy: Double?
    /// The side that is set by number, seen on the photo as it is turned.
    let edge: FilmApertureEdge?
    let value: Double?
    let group: String?
}

struct PasteCommand: Codable {
    let groups: [String]
}

struct SampleCommand: Codable {
    let mode: SpatialEditingMode
    let points: [NormalizedPoint]
}

enum HealAction: String, Codable {
    case add, move, source, properties, repick, remove, accept, discard, removeDetected, clear
}

struct HealProperties: Codable {
    let isEnabled: Bool?
    let mode: HealSpotMode?
    let radius: Double?
    let feather: Double?
    let opacity: Double?
}

struct HealCommand: Codable {
    let values: HealProperties?
    let assetID: UUID
    let action: HealAction
    let id: UUID?
    let spot: HealSpot?
    let point: NormalizedPoint?
    let group: String?
}

struct LevelCommand: Codable {
    let assetID: UUID
    let dx: Double
    let dy: Double
}

struct DetectCommand: Codable {
    let sensitivity: Double
}

struct BatchCommand: Codable {
    let rollID: UUID?
}

struct ResolveImportCommand: Codable {
    let id: UUID
    let discard: Bool
}

struct ImportCommand: Codable {
    let paths: [String]
    let rollID: UUID?
}

enum RollAction: String, Codable {
    case rename, remove, relink, relinkAll, camera, ignore, stock, flat, disable, enable, clear, slide, negative, blackAndWhite, package
}

struct RollArchiveCommand: Codable {
    let rollID: UUID
    let field: RollArchiveField?
    let filmCamera: String?
    let filmLens: String?
    let ratedISO: Int?
    let rollNotes: String?
}

enum ProcessingAction: String, Codable {
    case set, `repeat`
}

struct ProcessingCommand: Codable {
    let action: ProcessingAction
    let rollID: UUID
    let field: ProcessingField?
    let text: String?
}

struct RollCommand: Codable {
    let id: UUID
    let action: RollAction
    let value: String?
    let relinkTargets: [RenamedFolderRelinkTarget]?
}

struct StripLayout: Codable {
    let axis: FilmStripAxis
    let frames: [FilmStripFrame]
    let templateID: UUID?
    let recommendedTemplateID: UUID?
    let orientationWarning: Bool
    let automatic: Bool
    let batchPerStrip: Bool
    let count: Int
    let leading: Double
    let trailing: Double
    let cross: Double
    let gap: Double
    let targetCount: Int
    let replacing: Int
    let canCommit: Bool
}

struct EditStripCommand: Codable {
    let revision: Int
    let templateID: UUID?
    let automatic: Bool?
    let batchPerStrip: Bool?
    let axis: FilmStripAxis?
    let count: Int?
    let leading: Double?
    let trailing: Double?
    let gap: Double?
    let cross: Double?
    let edge: FilmStripFrameEdge?
    let frame: Int?
    let position: Double?
}

enum CatalogAction: String, Codable {
    case apply, save, rename, delete, `import`, export, update
}

struct CatalogCommand: Codable {
    let action: CatalogAction
    let id: UUID?
    let name: String?
    let paths: [String]?
    let revision: Int?
}

struct SplitCommand: Codable {
    let revision: Int
    let cancel: Bool?
}

struct PreferencesCommand: Codable {
    let values: PreferencePatch
}

struct ExportCommand: Codable {
    let recipe: ExportRecipe
    let folder: String
    let ids: [UUID]
    let sameName: SameNamePolicy?
}

/// Counts what the open export panel would do with these settings.
struct CheckExportCommand: Codable {
    let recipe: ExportRecipe
    let folder: String
    let sameName: SameNamePolicy?
    /// Open the native picker. A normal preflight never changes consent.
    let chooseFolder: Bool?
}

/// No folder and no write authority. Omitting the recipe cancels just this token.
struct ExportProofCommand: Codable {
    let token: UUID
    let recipe: ExportRecipe?
    let assetID: UUID?
    let renderRevision: Int?
    let x: Double?
    let y: Double?
}

struct CancelExportCommand: Codable {
    /// Discard only the Settings tab's uncommitted selection.
    let settings: Bool?
}

enum QueueAction: String, Codable {
    case cancel, retry, retryFailed, moveWaiting, clear, resume, follow
}

struct QueueCommand: Codable {
    let action: QueueAction
    let id: UUID?
}

enum Recovery: String, Codable {
    case new, backup, readonly
}

struct RecoverCommand: Codable {
    let mode: Recovery
}
