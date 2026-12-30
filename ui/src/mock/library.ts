import { albumsOf, openAlbum } from './photoAlbums'
import { equalFrames } from '../bridge/helpers'
import { exposures, order, rows } from './frameLog'
import { exportState, matcher, searchQuery } from './albums'
import { t } from '../i18n'
import { developed } from '../film'
import { contactSheet, photoPrint, webAlbum, defaults, lightboxSettings, recipe, frame, stocks, standard } from '../bridge/generated/spec'
import type {
  StudioState,
  FilmRoll,
  FilmAsset,
  FilmAdjustments,
  FilmStripTemplate,
  ImageMetadata,
  FilmAnalysis,
  ColorLook,
} from '../bridge/generated/studio'
export const id = () => crypto.randomUUID()
export const now = () => Date.now() / 1000 - 978307200
export const rgb = (red: number, green: number, blue: number) => ({ red, green, blue })
export const layoutKey = 'jnl.mock.layout'
export function analysis(): FilmAnalysis {
  return {
    version: 2,
    aperture: frame,
    low: rgb(0.018, 0.01, 0.008),
    high: rgb(0.77, 0.48, 0.23),
    channelGamma: rgb(1, 1, 1),
    filmBase: rgb(0.89, 0.57, 0.31),
    confidence: 0.96,
    apertureSampleCount: 16840,
    filmBaseSampleCount: 1276,
    analyzedAt: now(),
  }
}
export const scene = (filename: string) => Number(filename.match(/\d+(?=\.)/)?.[0] ?? 1) % 12
export function makeRoll(name: string, index: number, count: number, paths?: string[]): FilmRoll {
  const sourceFolder = 'file:///D:/Scans/' + name + '/'
  const assets = Array.from({ length: count }, (_, i): FilmAsset => {
    const filename =
      paths?.[i]?.split(/[\\/]/).pop() ||
      ['KAM', 'ALP', 'SIL', 'LAB'][index] + '_' + String(i + 1).padStart(3, '0') + '.tif'
    const isConverted = !paths && i % 6 !== 4 && i % 12 !== 6
    const wide = scene(filename) === 7
    return {
      id: id(),
      url: paths?.[i] || sourceFolder + filename,
      filename,
      importedAt: now() - index * 4 * 86400 - count + i,
      capturedAt: 815903040 - index * 86400 + i * 61,
      isFavorite: !paths && i % 6 === 0,
      rating: paths ? 0 : [4, 3, 0, 5, 0, 2][i % 6],
      colorLabel: paths ? 0 : [1, 0, 0, 5, 0, 4][i % 6],
      isEdited: isConverted,
      isConverted,
      rawEXIFOrientation: /\.(nef|cr3|arw|dng)$/i.test(filename) ? 6 : 1,
      adjustments: /.(nef|cr3|arw|dng)$/i.test(filename)
        ? { ...defaults, geometryOrder: 'scanFirst', rotationQuarterTurns: 1 }
        : { ...defaults, geometryOrder: 'scanFirst' },
      filmAnalysis: isConverted ? analysis() : undefined,
      originalFileInfo: { width: wide ? 10800 : 5400, height: wide ? 1500 : 3600 },
    }
  })
  return {
    id: id(),
    name,
    sourceFolder,
    assets,
    createdAt: now(),
    filmStock: stocks[[2, 7, 12, 0][index]],
    rawOrientationPolicy: 'camera',
  }
}
export function metadata(assets: FilmAsset[]): Record<string, ImageMetadata> {
  return Object.fromEntries(
    assets.map((a) => [
      a.id,
      {
        sourceOrientation: 1,
        orientedPixelWidth: a.originalFileInfo!.width,
        orientedPixelHeight: a.originalFileInfo!.height,
        pixelWidth: a.originalFileInfo!.width,
        pixelHeight: a.originalFileInfo!.height,
        camera: 'Nikon Z 7II',
        lens: 'NIKKOR Z MC 105mm f/2.8 VR S',
        focalLengthMM: 105,
        apertureFNumber: 8,
        isoSpeed: 64,
        exposureTimeSeconds: 1 / 80,
        mayHaveInfraredChannel: scene(a.filename) === 2,
      },
    ]),
  )
}

export function look(name: string): ColorLook {
  return {
    id: id(),
    name,
    sourceFilename: name + '.cube',
    importedAt: now(),
    cube: {
      title: name,
      size: 2,
      domainMin: rgb(0, 0, 0),
      domainMax: rgb(1, 1, 1),
    },
  }
}
export function density(assets: FilmAsset[]): StudioState['density'] {
  return Object.fromEntries(
    assets.map((a, i) => [
      a.id,
      {
        filmBaseOrigin: i % 8 === 1 ? 'roll' : i % 8 === 2 ? 'frameHighlight' : 'filmBorder',
        maximumSource: i % 8 === 3 ? 'neutralHighlight' : i % 8 === 4 ? 'limited' : 'automatic',
        densityRange: rgb(1.64, 1.48, 1.39),
        legacyFallback: i % 12 === 7,
      },
    ]),
  )
}
export function strips(assets: FilmAsset[]): StudioState['stripAnalyses'] {
  return Object.fromEntries(
    assets
      .filter((a) => scene(a.filename) === 7)
      .map((a) => [a.id, {
        version: 1, axis: 'horizontal', frames: equalFrames(a.filename.startsWith('ALP_') ? 4 : 6), confidence: 0.94,
      }]),
  )
}
export function makeLibrary(q: URLSearchParams): StudioState {
  const requestedCount = Number(q.get('count'))
  const largeCount = Number.isSafeInteger(requestedCount) && requestedCount > 0 ? requestedCount : 5000
  const rolls = q.has('empty')
    ? []
    : [
        makeRoll(t('coast'), 0, q.has('large') ? largeCount : 18),
        makeRoll(t('alps'), 1, 12),
        makeRoll(t('silver'), 2, 10),
        makeRoll(t('lab'), 3, 8),
      ]
  const first = rolls[0]?.assets[0]
  const assets = rolls.flatMap((r) => r.assets)
  const developmentPresets = [
    [0.25, 0.08, -0.2, 0.15, 0.08, -0.06, -400, -5, 0, 0.88],
    [0.15, 0.04, -0.12, 0.08, 0.04, -0.03, 0, 0, 0.04, 0.94],
    [0.3, -0.02, -0.28, 0.22, 0.03, -0.02, -550, -8, -0.04, 0.9],
    [0.2, 0.18, -0.12, 0.05, 0.12, -0.15, -80, -2, 0.06, 0.84],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
  ].map(
    ([exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, saturation, gamma], i) => ({
      id: '9A00000' + (i + 1) + '-4A4E-4C42-9000-00000000000' + (i + 1),
      version: 1,
      name: t('preset' + i),
      summary: t('summary' + i),
      createdAt: now(),
      updatedAt: now(),
      isBuiltIn: true,
      adjustments: {
        ...defaults,
        exposure,
        contrast,
        highlights,
        shadows,
        whites,
        blacks,
        temperature,
        tint,
        saturation,
        gamma,
      },
    }),
  )
  const filmStripTemplates = [6, 4, 3].map(
    (n): FilmStripTemplate => ({
      id: id(),
      version: 1,
      name: t('stripTemplate', n === 3 ? '120' : t('millimeters', 35), n),
      summary: '',
      axis: 'horizontal',
      frames: equalFrames(n),
      isBuiltIn: true,
      createdAt: now(),
      updatedAt: now(),
    }),
  )
  if (first && q.has('missingLUT')) first.adjustments = { ...defaults, colorLookID: id() }
  if (assets[1] && q.has('checkup')) {
    assets[1].filename = ''
    assets[2].sourceSHA256 = assets[2].id.replaceAll('-', '').repeat(2)
    assets[2].originalFileInfo!.modifiedAt = 810000000
  }
  return {
    bridgeVersion: 1,
    revision: 0,
    renderRevisions: Object.fromEntries(assets.map((a) => [a.id, 0])),
    rolls,
    density: density(assets),
    stripAnalyses: strips(assets),
    metadata: metadata(assets),
    changedExports: [],
    missingOriginals: assets.length ? [assets[8].id, assets.at(-1)!.id] : [],
    scanWarnings: assets.length ? { [assets[2].id]: ['clipped'], [assets[13].id]: ['underexposed', 'soft'] } : undefined,
    degraded: assets.length ? { [assets[9].id]: t('heal.brush') } : {},
    selectedAssetID: first?.id,
    selectedAssetIDs: first ? [first.id] : [],
    selectedRollID: rolls[0]?.id,
    selectedSection: 'roll',
    rollList: { filter: '', grouping: 'none', groups: [] },
    smartAlbums: [],
    photoAlbums: [],
    filmStocks: [],
    searchText: '',
    shortcutOverrides: {},
    sortOrder: 'filenameAscending',
    libraryFilter: { minimumRating: 0, favoritesOnly: false, developmentState: 'any' },
    filteredAssets: [],
    counts: {},
    preferences: {
      appearance: q.get('theme') === 'light' ? 'light' : 'dark',
      ...(q.has('text') && { textSize: q.get('text') as 'large' | 'larger' }),
      autoAdvance: false,
      previewQuality: 'standard',
      showsFilmstrip: q.has('strip'),
      showHistogram: true,
      presetPreview: true,
      balancesColour: true,
      keepsQuietScenes: true,
      ...(q.has('softproof') && {
        softProof: {
          enabled: q.get('softproof') !== 'off',
          profilePath: 'D:/Profiles/JNL-Synthetic.icc',
          profileName: 'JNL-Synthetic.icc',
          intent: 1 as const,
          gamutWarning: q.has('softproof-gamut'),
          available: !q.has('softproof-missing'),
        },
      }),
      foldedSections: JSON.parse(globalThis.sessionStorage?.getItem('jnl.mock.folded') ?? '[]'),
      photoScope: JSON.parse(globalThis.sessionStorage?.getItem('jnl.mock.scope') ?? '"histogram"'),
      layout: JSON.parse(globalThis.sessionStorage?.getItem(layoutKey) ?? 'null') ?? undefined,
    },
    developmentPresets,
    filmStripTemplates,
    colorLooks: [look('Tungsten 80A'), look('Summer Print'), look('Bleach Bypass')],
    pasteGroups: standard,
    cropGuide: 'thirds',
    canUndo: false,
    canRedo: false,
    exportRecipe: recipe,
    exportPlans: {
      plans: [
        { id: 'E0000000-0000-4000-8000-000000000001', name: 'TIFF 16-bit', recipe: { ...recipe, format: 'tiff', bitDepth: 16, colorSpace: 'displayP3', jpegQuality: 1 } },
        { id: 'E0000000-0000-4000-8000-000000000002', name: 'JPEG 2048 px', recipe: { ...recipe, maxLongEdge: 2048 } },
      ],
      selected: [],
      usesSubfolders: true,
    },
    contactSheetRecipe: contactSheet,
    photoPrintSettings: photoPrint,
    printMapSettings: { seconds: 10, format: 'png' },
    webAlbumRecipe: webAlbum,
    lightboxSettings,
    secondDisplay: {
      displays: q.has('onedisplay') ? [] : [
        { id: 'studio', name: 'DELL U2723QE', hasWorkspace: false },
        { id: 'wall', name: 'LG TV', hasWorkspace: false },
      ],
      content: 'photo', isOpen: false, isLocked: false, photos: [],
    },
    exportDestinationFolder: 'D:/JNL Exports',
    exportSameName: 'rename',
    exportJobs: [],
    queuePaused: q.has('paused'),
    libraryFolderURL: 'D:/JNL/Library',
    archive: { busy: false, pending: false, sameVolume: false, overdue: false },
    backupDate: 818400000,
    recoveryBackupDate: 818400000,
    protection: q.has('locked')
      ? 'locked'
      : q.has('damaged')
        ? 'damaged'
        : q.has('unsaved')
          ? 'saveFailed'
          : undefined,
    backupWarning: q.has('warning'),
    update: q.has('update') ? 'ready' : q.has('updating') ? 'checking' : 'idle',
    version: '0.24.0',
    availableVersion: '0.25.0',
  }
}

export function paste(target: FilmAdjustments, source: FilmAdjustments, groups = standard): FilmAdjustments {
  const fields: Record<string, (keyof FilmAdjustments)[]> = {
    conversion: ['negativeConversionMethod', 'densityCalibration', 'paperResponse', 'gamma', 'saturation'],
    tone: ['exposure', 'contrast', 'highlights', 'shadows', 'whites', 'blacks', 'toneModel', 'highlightRollOff', 'shadowRollOff'],
    curve: ['toneCurve'],
    white: ['temperature', 'tint'],
    mono: ['monochrome'],
    grade: ['colorGrading', 'colorMixer'],
    lut: ['colorLookID'],
    skin: ['skinProtection'],
    border: ['preserveSprockets', 'borderTone'],
    masks: ['localAdjustments'],
    orientation: [
      'rotationQuarterTurns',
      'isHorizontallyFlipped',
      'straightenDegrees',
      'keystoneHorizontal',
      'keystoneVertical',
    ],
    crop: ['crop'],
    heal: ['healSpots'],
  }
  const next = { ...target }
  for (const group of groups)
    for (const k of fields[group]) Object.assign(next, { [k]: structuredClone(source[k]) })
  if (groups.includes('conversion'))
    for (const ref of [next.densityCalibration?.filmBase, next.densityCalibration?.maximumDensity])
      if (ref) {
        delete ref.point
        delete ref.sourceAssetID
      }
  return next
}
export function browse(s: StudioState) {
  const counts: Record<string, number> = {}
  const visible: FilmAsset[] = []
  const missing = new Set(s.missingOriginals),
    filter = s.libraryFilter,
    search = searchQuery(s.searchText, missing, s.exportRecipe)
  const albums = s.smartAlbums.map((album) => [album.id, matcher(album, missing, s.exportRecipe)] as const)
  for (const r of s.rolls)
    for (const a of r.assets) {
      const entries = a.trashedAt
        ? ['trash']
        : [
            r.id,
            'allPhotos',
            ...(a.importedAt >= now() - 7 * 86400 ? ['recentImports'] : []),
            ...(a.isEdited ? ['recentlyEdited'] : []),
            ...(a.isFavorite ? ['favorites'] : []),
            ...(!developed(a) ? ['unconverted'] : []),
            ...(missing.has(a.id) ? ['missingOriginals'] : []),
            ...albums.flatMap(([id, matches]) => (matches(a, r) ? [id] : [])),
            ...albumsOf(s).filter((x) => x.photos.includes(a.id)).map((x) => x.id),
          ]
      for (const key of entries) counts[key] = (counts[key] || 0) + 1
      if (!entries.includes(s.selectedSection === 'roll' ? s.selectedRollID! : s.selectedSection === 'smartAlbum' ? s.selectedAlbumID! : s.selectedSection)) continue
      if (
        a.rating < filter.minimumRating ||
        (filter.favoritesOnly && !a.isFavorite) ||
        (filter.lockedOnly && !a.isLocked) ||
        (filter.colorLabel !== undefined && filter.colorLabel !== a.colorLabel) ||
        (filter.exportState !== undefined && filter.exportState !== exportState(a, s.exportRecipe)) ||
        (filter.developmentState !== 'any' && (filter.developmentState === 'converted') !== developed(a))
      )
        continue
      if (!search.rules.every((match) => match(a, r))) continue
      if (search.phrases.length) {
        const iso = r.ratedISO ? 'ISO ' + r.ratedISO : undefined
        const { record } = a
        const fields = [record?.lens, record?.place ?? record?.trackPlace, record?.note, record?.exposedAt, a.filename, r.name, r.filmStock, r.filmCamera, r.filmLens, r.rollNotes, iso,
          r.processing?.sleeve, r.processing?.developer, r.processing?.lab]
        if (!search.phrases.every((text) => fields.some((n) => n?.toLowerCase().includes(text)))) continue
      }
      visible.push(a)
    }
  const masters = new Map(s.rolls.flatMap((r) => r.assets.map((a) => [a.id, a.filename])))
  const byName = (a: FilmAsset, b: FilmAsset) =>
    (masters.get(a.copyOf ?? '') ?? a.filename).localeCompare(masters.get(b.copyOf ?? '') ?? b.filename) ||
    (a.copyIndex ?? 0) - (b.copyIndex ?? 0)
  const places = new Map(
    s.sortOrder !== 'frameNumber' ? [] : s.rolls.flatMap((r, index) => {
      const at = new Map(exposures(r).map((a, i) => [a.id, index * 1e4 + (a.record?.number ? order(a.record.number) : i + 1)]))
      return r.assets.map((a) => [a.id, at.get(a.copyOf ?? a.id) ?? 0] as const)
    }),
  )
  visible.sort((a, b) => {
    switch (s.sortOrder) {
      case 'filenameAscending':
        return byName(a, b)
      case 'filenameDescending':
        return byName(b, a)
      case 'importNewest':
        return b.importedAt - a.importedAt
      case 'importOldest':
        return a.importedAt - b.importedAt
      case 'ratingDescending':
        return b.rating - a.rating
      case 'colorLabel':
        return a.colorLabel - b.colorLabel
      case 'frameNumber':
        return places.get(a.id)! - places.get(b.id)! || (a.copyIndex ?? 0) - (b.copyIndex ?? 0)
    }
  })
  const own = openAlbum(s)
  if (own && s.albumOrder) visible.sort((a, b) => own.photos.indexOf(a.id) - own.photos.indexOf(b.id))
  const ids = visible.map((a) => a.id)
  const set = new Set(ids)
  const selected = s.selectedAssetIDs.filter((i) => set.has(i))
  const chosen = selected.includes(s.selectedAssetID!) ? s.selectedAssetID : selected[0]
  const log = s.frameLog && s.rolls.find((r) => r.id === s.frameLog!.rollID)
  return {
    ...s,
    changedExports: s.rolls.flatMap((r) => r.assets.filter((a) => exportState(a, s.exportRecipe) === 'changed').map((a) => a.id)),
    frameLog: log && s.frameLog && { ...s.frameLog, rows: rows(log) },
    filteredAssets: ids,
    counts,
    selectedAssetIDs: selected,
    selectedAssetID: chosen,
  }
}
