// Provisional bridge DTOs. Dates are seconds since the Swift reference date.
// NormalizedPoint and NormalizedRect have their origin in the lower left.
export type UUID = string
export type NormalizedPoint = { x: number; y: number }
export type NormalizedRect = NormalizedPoint & { width: number; height: number }
export type RGBValue = { red: number; green: number; blue: number }
export type DensityReference = {
  linearRGB: RGBValue
  point?: NormalizedPoint
  sourceAssetID?: UUID
  sourceFlatFieldRevision?: UUID
  sampledAt: number
}
export interface DensityCalibration {
  filmBase?: DensityReference
  maximumDensity?: DensityReference
  crosstalkStrength?: number
  crosstalkMatrix?: { row0: RGBValue; row1: RGBValue; row2: RGBValue }
  channelSlope?: RGBValue
  colorChart?: {
    meanDeltaE: number
    maxDeltaE: number
    uncalibratedMeanDeltaE: number
    sourceAssetID?: UUID
    fittedAt: number
  }
}
export type TonalColorAdjustment = { hueDegrees: number; amount: number }
export type ThreeWayColorGrading = Record<'shadows' | 'midtones' | 'highlights', TonalColorAdjustment>
export interface RadialLocalAdjustment {
  id: UUID
  name: string
  isEnabled: boolean
  mask: { center: NormalizedPoint; radiusX: number; radiusY: number; feather: number }
  tone: {
    exposure: number
    contrast: number
    saturation: number
    temperature: number
    tint: number
    exposureModel?: 'encodedLegacy' | 'linearV1'
  }
}
export interface HealSpot {
  id: UUID
  points: NormalizedPoint[]
  radius: number
  source: NormalizedPoint
  isSourceManual: boolean
  feather: number
  opacity: number
  mode: 'clone' | 'heal'
  origin: 'manual' | 'automatic' | 'infrared'
  isEnabled: boolean
  isPendingReview?: boolean
}
export type CropAspectPreset =
  | 'original'
  | 'ratio3x2'
  | 'ratio4x3'
  | 'ratio5x4'
  | 'square'
  | 'ratio16x9'
  | 'ratio6x7'
  | 'free'
export interface FrameCrop {
  aspect: CropAspectPreset
  orientation: 'landscape' | 'portrait'
  rect: NormalizedRect
}
export interface FilmAdjustments {
  exposure: number
  contrast: number
  highlights: number
  shadows: number
  whites: number
  blacks: number
  temperature: number
  tint: number
  saturation: number
  gamma: number
  preserveSprockets: boolean
  borderTone: 'warmWhite' | 'charcoal' | 'transparent'
  rotationQuarterTurns?: number
  isHorizontallyFlipped?: boolean
  colorGrading?: ThreeWayColorGrading
  colorLookID?: UUID
  neutralWhiteBalance?: {
    point: NormalizedPoint
    sampledColor: RGBValue
    gains: RGBValue
    strength: number
    sampleRadius: number
    sourceFlatFieldRevision?: UUID
  }
  localAdjustments?: RadialLocalAdjustment[]
  skinProtection?: number
  negativeConversionMethod?: 'densityV1' | 'adaptiveLegacy'
  densityCalibration?: DensityCalibration
  straightenDegrees?: number
  keystoneVertical?: number
  keystoneHorizontal?: number
  healSpots?: HealSpot[]
  crop?: FrameCrop
  toneModel?: string
}
export interface FilmAnalysis {
  version: number
  aperture: NormalizedRect
  low: RGBValue
  high: RGBValue
  channelGamma: RGBValue
  filmBase: RGBValue
  confidence: number
  apertureSampleCount: number
  filmBaseSampleCount: number
  analyzedAt: number
  manualAperture?: NormalizedRect
  sourceFlatFieldRevision?: UUID
}
export interface FilmAsset {
  id: UUID
  url: string
  filename: string
  importedAt: number
  capturedAt?: number
  isFavorite: boolean
  rating: number
  colorLabel: number
  isConverted: boolean
  isEdited: boolean
  adjustments: FilmAdjustments
  filmAnalysis?: FilmAnalysis
  trashedAt?: number
  sourceCrop?: NormalizedRect
  sourceAssetID?: UUID
  sourceFrameIndex?: number
  rawSourceOrientation?: string
  rawEXIFOrientation?: number
  originalFileInfo?: { width: number; height: number; byteCount?: number; modifiedAt?: number }
}
export interface ImageMetadata {
  pixelWidth: number
  pixelHeight: number
  camera: string
  lens: string
  focalLengthMM?: number
  apertureFNumber?: number
  isoSpeed?: number
  exposureTimeSeconds?: number
  mayHaveInfraredChannel: boolean
}
export interface FlatFieldProfile {
  version: number
  id: UUID
  renderRevision: UUID
  domain: string
  decodeClass: string
  sourceFilename: string
  sourcePixelWidth: number
  sourcePixelHeight: number
  gridWidth: number
  gridHeight: number
  log2GainData: string
  diagnostics: {
    centerReference: RGBValue
    maximumCompensationEV: number
    residualTextureEV: number
    validPixelFraction: number
    clippedPixelFraction: number
  }
  isEnabled: boolean
  createdAt: number
}
export interface FilmRoll {
  id: UUID
  name: string
  createdAt: number
  sourceFolder?: string
  filmStock: string
  rawOrientationPolicy?: 'camera' | 'ignore'
  flatFieldProfile?: FlatFieldProfile
  assets: FilmAsset[]
}
export interface DevelopmentPreset {
  version: number
  id: UUID
  name: string
  summary: string
  adjustments: FilmAdjustments
  createdAt: number
  updatedAt: number
  isBuiltIn: boolean
  colorLookSourceFilename?: string
}
export type FilmStripFrame = { index: number; crop: NormalizedRect; confidence: number }
export interface FilmStripTemplate extends Omit<DevelopmentPreset, 'adjustments'> {
  axis: 'horizontal' | 'vertical'
  frames: FilmStripFrame[]
  rawCoordinates?: 'sensor' | 'sensorRotated180'
}
export type ColorLook = Pick<DevelopmentPreset, 'id' | 'name'> & {
  sourceFilename: string
  importedAt: number
  cube: { size: number; title: string; domainMin: RGBValue; domainMax: RGBValue; values: RGBValue[] }
}
export interface ExportRecipe {
  format: 'jpeg' | 'tiff'
  bitDepth: 8 | 16
  colorSpace: 'sRGB' | 'displayP3' | 'adobeRGB1998'
  jpegQuality: number
  filenameSuffix: string
  maxLongEdge?: number
  embedsMetadata?: boolean
  filenameTemplate?: string
}
export interface ExportJob {
  id: UUID
  asset: FilmAsset
  colorLook?: ColorLook
  flatFieldProfile?: FlatFieldProfile
  destinationURL: string
  recipe: ExportRecipe
  metadata?: { title: string; rating: number; colorLabel: number; filmStock?: string; rollName?: string }
  status: 'queued' | 'running' | 'completed' | 'failed' | 'cancelled'
  createdAt: number
  startedAt?: number
  finishedAt?: number
  failureMessage?: string
  cancellationRequested: boolean
}
export interface BatchOperationState {
  kind?: 'conversion'
  total: number
  completed: number
  failed: number
  currentFilename: string
  isCancelling: boolean
}
export type SpatialEditingMode =
  | 'none'
  | 'neutralWhiteBalance'
  | 'radialMask'
  | 'densityFilmBase'
  | 'densityMaximum'
  | 'straightenLine'
  | 'colorChecker'
  | 'healSpots'
  | 'crop'
  | 'aperture'
export type AssetSortOrder =
  | 'filenameAscending'
  | 'filenameDescending'
  | 'importNewest'
  | 'importOldest'
  | 'ratingDescending'
  | 'colorLabel'
export type LibrarySection =
  | 'roll'
  | 'allPhotos'
  | 'recentImports'
  | 'recentlyEdited'
  | 'trash'
  | 'favorites'
  | 'unconverted'
  | 'missingOriginals'
export interface LibraryFilter {
  minimumRating: number
  colorLabel?: number
  favoritesOnly: boolean
  developmentState: 'any' | 'converted' | 'unconverted'
}
export type Preferences = {
  appearance: 'dark' | 'light' | 'system' | 'contrast'
  autoAdvance: boolean
  previewQuality: 'standard' | 'high' | 'maximum'
  showsFilmstrip: boolean
  showHistogram: boolean
}
export interface DensityStatus {
  filmBaseOrigin: 'manual' | 'filmBorder' | 'roll' | 'frameHighlight'
  maximumSource: 'manual' | 'automatic' | 'neutralHighlight' | 'limited'
  densityRange: RGBValue
  legacyFallback?: boolean
  staleReferences?: boolean
}
export interface StudioState {
  density: Record<UUID, DensityStatus>
  stripAnalyses: Record<
    UUID,
    { frames: FilmStripFrame[]; axis: FilmStripTemplate['axis']; confidence: number }
  >
  rolls: FilmRoll[]
  missingOriginals: UUID[]
  degraded: Record<UUID, string>
  metadata: Record<UUID, ImageMetadata>
  selectedAssetID?: UUID
  selectedAssetIDs: UUID[]
  selectedRollID?: UUID
  selectedSection: LibrarySection
  searchText: string
  libraryFilter: LibraryFilter
  sortOrder: AssetSortOrder
  filteredAssets: UUID[]
  counts: Record<string, number>
  preferences: Preferences
  developmentPresets: DevelopmentPreset[]
  filmStripTemplates: FilmStripTemplate[]
  colorLooks: ColorLook[]
  activeDevelopmentPresetID?: UUID
  pasteGroups: string[]
  canUndo: boolean
  canRedo: boolean
  adjustmentClipboard?: { sourceFilename: string; sourceWasConverted: boolean; adjustments: FilmAdjustments }
  exportRecipe: ExportRecipe
  exportDestinationFolder: string
  exportJobs: ExportJob[]
  queuePaused: boolean
  batch?: BatchOperationState
  libraryFolderURL: string
  backupDate?: number
  protection?: 'locked' | 'damaged' | 'readonly' | 'saveFailed'
  backupWarning: boolean
  update: 'idle' | 'checking' | 'ready' | 'failed' | 'current'
  version: string
  availableVersion: string
}
export type StudioCommand =
  | { type: 'select'; id?: UUID; mode?: 'toggle' | 'range' | 'all' | 'single' }
  | {
      type: 'browse'
      values: Partial<
        Pick<StudioState, 'searchText' | 'sortOrder' | 'selectedRollID' | 'selectedSection' | 'libraryFilter'>
      >
    }
  | {
      type: 'mark'
      value: Partial<Pick<FilmAsset, 'rating' | 'colorLabel' | 'isFavorite'>>
      advance?: boolean
    }
  | {
      type: 'adjust'
      id: UUID
      values: Partial<FilmAdjustments>
      clear?: (keyof FilmAdjustments)[]
      group?: string
    }
  | { type: 'aperture'; rect?: NormalizedRect; group?: string }
  | {
      type:
        | 'convert'
        | 'reanalyze'
        | 'reset'
        | 'undo'
        | 'redo'
        | 'copy'
        | 'trash'
        | 'restore'
        | 'empty'
        | 'cancelBatch'
        | 'syncDensity'
        | 'syncChart'
        | 'recommend'
        | 'rotateLeft'
        | 'rotateRight'
        | 'flip'
        | 'dismissWarning'
        | 'checkUpdates'
    }
  | { type: 'paste'; groups: string[] }
  | { type: 'sample'; mode: SpatialEditingMode; points: NormalizedPoint[] }
  | { type: 'detect'; sensitivity: number }
  | { type: 'batch'; rollID?: UUID }
  | { type: 'import'; paths: string[]; rollID?: UUID }
  | {
      type: 'roll'
      id: UUID
      action:
        | 'rename'
        | 'remove'
        | 'relink'
        | 'camera'
        | 'ignore'
        | 'stock'
        | 'flat'
        | 'disable'
        | 'enable'
        | 'clear'
      value?: string
    }
  | {
      type: 'preset' | 'look' | 'template'
      action: 'apply' | 'save' | 'rename' | 'delete' | 'import' | 'export' | 'update'
      id?: UUID
      name?: string
      layout?: Pick<FilmStripTemplate, 'axis' | 'frames'>
    }
  | { type: 'split'; frames: FilmStripFrame[]; ids: UUID[] }
  | { type: 'preferences'; values: Partial<Preferences> }
  | { type: 'export'; recipe: ExportRecipe; folder: string; ids: UUID[] }
  | { type: 'queue'; action: 'cancel' | 'retry' | 'clear' | 'resume'; id?: UUID }
  | { type: 'recover'; mode: 'new' | 'backup' | 'readonly' }
export type PixelRequest = {
  assetID: UUID
  purpose: string
  revision: number
  maxDimension: number
  original: boolean
  region?: NormalizedRect
}
export interface Methods {
  'studio.hello': [{}, { capabilities: { studio: boolean } }]
  'host.setTheme': [{ mode: string }, unknown]
  'studio.state': [{}, StudioState]
  'studio.command': [StudioCommand, void]
  'studio.preview': [PixelRequest, void]
  'studio.cancel': [{ id: string }, void]
  'host.pick': [{ kind: 'import' | 'folder' | 'flat' | 'preset' | 'savePreset' | 'cube' }, string[]]
  'host.reveal': [{ url: string }, void]
  'host.restart': [{}, void]
  'host.close': [{}, void]
  'host.badge': [
    { count: number; failed: number; state?: 'none' | 'normal' | 'error' | 'paused'; percent?: number },
    void,
  ]
}
export interface Events {
  'studio.state': StudioState
  'studio.progress': BatchOperationState
  'studio.notice': { message: string }
  'host.themeChanged': {
    accent?: string
    dark: boolean
    highContrast?: boolean
    reducedTransparency?: boolean
    reducedMotion?: boolean
  }
  'host.filesDropped': { paths: string[] }
  'host.openRequested': { paths: string[] }
  'host.closeRequested': {}
  'ui.ready': {}
}
