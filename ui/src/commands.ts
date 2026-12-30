import {
  client,
  subscribe,
  get,
  ui,
  command,
  sheet,
  confirmAction,
  studioPrompt,
  adjust, revise,
  current,
  currentRoll,
  tool,
  fail,
  type UI,
  isActive,
  isEmpty,
  opened,
  notice,
  waiting, held as holds,
} from './store'
import { studioText, t } from './i18n'
import type {
  StudioCommand,
  FilmAsset,
  FilmRoll,
  RadialLocalAdjustment,
  LightboxSettings,
  SecondDisplayContent,
  FineTuneControl,
  SpeedEditControl,
  CropAspectPreset,
  RollGrouping,
  AlbumStep,
  NormalizedPoint,
} from './bridge/generated/studio'
import { menuSpecs, shortcutSpecs, ranges, maskLimit, lightboxBackdrops, loupeScales, type MenuRow } from './bridge/generated/spec'
import { canvasKeys, cropGuides, snapshotLimits, sequenceBounds } from './bridge/generated/spec'
import { comparing, layout, toggle } from './comparison'
import { clamp, composing } from './design/Controls'
import { balanceable, developed, filmKind, fixedDustPhotos, monochrome, sharesRange, stitchable, stitchPart, threeLightShots, exposureBracketShots } from './film'
// Studio owns the key catalogue. Keep only the Windows presentation names,
// keyboard aliases and the binding between command IDs and view actions here.
const kinds = {
  'edit.negative': 'negative', 'edit.black-and-white': 'blackAndWhite', 'edit.slide': 'slide',
  'library.negatives': 'negative', 'library.black-and-white': 'blackAndWhite', 'library.slides': 'slide',
} as const
const features: Record<string, string> = {
  importPhotos: 'shell.import',
  cancelImport: 'shell.cancel-import',
  backupNow: 'archive.now',
  restoreArchive: 'archive.restore',
  cancelArchive: 'archive.cancel',
  findOriginals: 'library.find-originals',
  lightCheck: 'rig.light',
  retakes: 'rig.retakes',
  fixedDust: 'dust.fixed',
  sharedRange: 'consistency.range',
  ownRange: 'inspector.develop.own-range',
  whiteSource: 'consistency.white-source',
  scanRigs: 'rig.setup',
  tether: 'tether.setup',
  exportSelection: 'export.setup',
  exportPrevious: 'export.previous',
  reexportChanged: 'export.changed',
  exportQueue: 'queue.show',
  contactSheet: 'print.sheet',
  printPhotos: 'photoprint.show',
  composeFrames: 'sequence.compose',
  webAlbum: 'webalbum.show',
  frameLog: 'record.open',
  newAlbum: 'album.new',
  editAlbum: 'album.edit',
  deleteAlbum: 'album.delete',
  newPhotoAlbum: 'album.create',
  albumFromSelection: 'album.collect',
  renameAlbum: 'album.rename',
  removeFromAlbum: 'album.remove',
  'arrange.earlier': 'album.earlier',
  'arrange.later': 'album.later',
  'arrange.first': 'album.first',
  'arrange.last': 'album.last',
  renameFiles: 'photo.rename',
  moveToRoll: 'photo.move',
  splitRoll: 'photo.split-roll',
  goToRoll: 'photo.show-roll',
  yearbook: 'yearbook.show',
  copy: 'edit.copy',
  copyPhotos: 'edit.copy-photos',
  externalEdit: 'edit.external',
  stitch: 'photo.stitch',
  threeLight: 'photo.three-light',
  exposureBracket: 'photo.exposure-bracket',
  cancelShare: 'share.cancel',
  paste: 'edit.paste',
  selectivePaste: 'edit.selective',
  reuse: 'edit.reuse',
  printerKeys: 'edit.printer-keys',
  testStrip: 'edit.test-strip',
  sidebar: 'shell.sidebar',
  photoOnly: 'shell.photo-only',
  inspector: 'shell.inspector',
  filmstrip: 'shell.filmstrip',
  actualPixels: 'preview.detail',
  histogram: 'shell.histogram',
  clipping: 'preview.clipping',
  castView: 'preview.cast',
  negativeHealth: 'inspector.negative',
  densitometer: 'preview.densitometer',
  consistency: 'consistency.show',
  lightGroups: 'consistency.groups',
  rollWhites: 'consistency.whites',
  survey: 'lightbox.survey',
  lightbox: 'lightbox.open',
  slideshow: 'lightbox.play',
  lightboxBackdrop: 'lightbox.backdrop',
  lightboxDetails: 'lightbox.details',
  secondDisplay: 'second-display.window',
  'secondDisplayContent.photo': 'second-display.photo',
  'secondDisplayContent.comparison': 'second-display.comparison',
  'secondDisplayContent.lightbox': 'second-display.lightbox',
  secondDisplayLock: 'second-display.lock',
  loupeScale: 'lightbox.zoom',
  compareWipe: 'compare.wipe',
  compareSideBySide: 'compare.side',
  saveSnapshot: 'snapshot.save',
  virtualCopy: 'version.create',
  selectAll: 'contact.all',
  deselect: 'contact.clear',
  palette: 'palette',
  search: 'workspace.search',
  filterRolls: 'library.roll-filter',
  'groupRolls.none': 'library.group-none',
  'groupRolls.year': 'library.group-year',
  'groupRolls.stock': 'library.group-stock',
  reveal: 'contact.reveal',
  convert: 'edit.convert',
  neutralBalance: 'inspector.local.sample',
  autoBalance: 'inspector.develop.auto-balance',
  rollHeadroom: 'inspector.develop.roll-headroom',
  matchReference: 'match.show',
  greyPair: 'inspector.local.grey-pair',
  restoreFade: 'inspector.curve.fade',
  addMask: 'inspector.local.add',
  burnEdges: 'inspector.local.edges',
  printMap: 'inspector.local.print-map',
  savePreset: 'preset.save',
  batch: 'edit.batch',
  cancelBatch: 'edit.cancel',
  compare: 'preview.compare',
  rotateLeft: 'preview.hud.rotate-left',
  rotateRight: 'preview.hud.rotate-right',
  level: 'inspector.frame.line',
  autoLevel: 'inspector.frame.level',
  levelRoll: 'level.show',
  fitFrame: 'inspector.frame.fit',
  'cropGuide.next': 'canvas.guide',
  shortcuts: 'shell.help',
  guide: 'shell.guide',
  whatsNew: 'shell.whats-new',
  revealLog: 'shell.reveal-log',
  settings: 'shell.settings',
  checkUpdates: 'update.check',
  undo: 'edit.undo',
  redo: 'edit.redo',
  previous: 'preview.hud.previous',
  next: 'preview.hud.next',
  previousRow: 'previousRow',
  nextRow: 'nextRow',
  first: 'first',
  last: 'last',
  favorite: 'contact.favorite',
  zoom: 'preview.zoom',
  crop: 'inspector.frame.crop',
  resetGeometry: 'inspector.frame.reset',
  heal: 'heal.brush',
  cropOrientation: 'inspector.frame.orientation',
  cancelCrop: 'canvas.cancel',
  brushSmaller: 'smaller',
  brushLarger: 'larger',
  trash: 'contact.trash',
  removeSpot: 'heal.delete',
  finishEditing: 'edit.finish',
  split: 'inspector.frame.split',
  reset: 'edit.reset',
  restore: 'contact.restore',
  restoreRoll: 'contact.restore-roll',
  exportPreset: 'preset.export',
  importPresets: 'preset.import',
  shareRecipe: 'recipe.share',
  importRecipe: 'recipe.open',
  importTemplates: 'split.import-templates',
  deletePreset: 'preset.delete',
  renamePreset: 'preset.rename',
  lock: 'edit.lock',
  treatAsSlide: 'edit.slide',
  treatAsNegative: 'edit.negative',
  treatAsBlackAndWhite: 'edit.black-and-white',
  reanalyze: 'inspector.frame.reanalyze',
  editAperture: 'inspector.frame.manual',
  automaticAperture: 'inspector.frame.auto',
  flip: 'preview.hud.flip',
  emptyTrash: 'library.empty',
  recoverLibrary: 'protection.recover',
  revealLibrary: 'settings.library',
  detectDust: 'heal.detect',
  overlay: 'inspector.frame.bounds',
  resetCrop: 'inspector.frame.clear',
  calibrate: 'inspector.develop.chart',
}
/** The same for a whole roll. */
const rollFeatures: Record<string, string> = {
  importRoll: 'library.add',
  tether: 'library.tether',
  treatAsSlide: 'library.slides',
  treatAsNegative: 'library.negatives',
  treatAsBlackAndWhite: 'library.black-and-white',
  convertRoll: 'library.batch',
  exportRoll: 'library.export',
  reexportChanged: 'library.export-changed',
  contactSheet: 'library.contact-sheet',
  webAlbum: 'library.web-album',
  packageRoll: 'library.package',
  renameRoll: 'library.rename',
  filmStock: 'library.stock',
  rollHistory: 'library.history',
  findNewPhotos: 'library.new-photos',
  relinkRoll: 'library.relink',
  revealRoll: 'library.folder',
  removeRoll: 'library.remove',
}
const rollRows = new Map(Object.entries(rollFeatures).map(([roll, name]) => [name, { roll }]))
/** A command for one roll, worded as in the menus. */
export const rollCommand = (name: string, r?: FilmRoll) => {
  const row = rollRows.get(name)
  return { label: t(row ? rowTitle(row) : name), disabled: !canRoll(name, r), onClick: () => rollAction(name, r!) }
}
const fineTuning = (id: string) => id.startsWith('fineTune.')
/** What a menu row or a key stands for here. */
const featureOf = (id: string) => (fineTuning(id) ? id : features[id])
const commandIDs = new Map(Object.entries(features).map(([id, feature]) => [feature, id]))
const keyNames: Record<string, string> = {
  left: 'ArrowLeft',
  right: 'ArrowRight',
  home: 'Home',
  end: 'End',
  escape: 'Escape',
  return: 'Enter',
  delete: 'Delete',
  up: 'ArrowUp',
  down: 'ArrowDown',
  pageup: 'PageUp',
  pagedown: 'PageDown',
}
export const shortcuts: Record<string, string> = {}
/** Keys that mean something else, or only something, in the lightbox. */
export const lightboxKeys: Record<string, string> = {}
/** The same for an open crop: Escape discards it and the arrows nudge it. */
export const cropKeys: Record<string, string> = {}
export const shortcutSlots: Record<string, string> = {}
/** The keys of a lab printer, while they are on. */
export const printerKeys: Record<string, string> = {}
/** What a letter changes while it is held down. */
export const speedEditKeys: Record<string, SpeedEditControl> = {}
/** Commands without a key, to give them one in the settings. */
export const keyless: Record<string, string> = {}
let installed = ''
function installKeys() {
  const overrides = get().state.shortcutOverrides
  const next = JSON.stringify(overrides ?? {})
  if (installed === next) return
  installed = next
  for (const table of [shortcuts, lightboxKeys, cropKeys, printerKeys, speedEditKeys, shortcutSlots, keyless])
    for (const key of Object.keys(table)) delete table[key]
  for (const spec of shortcutSpecs) {
    const { id, scope, slot } = spec
    const { key, modifiers } = overrides?.[slot] ?? spec
    const chord =
      (modifiers & 1 ? 'Ctrl+' : '') +
      (modifiers & 12 ? 'Alt+' : '') +
      (modifiers & 2 ? 'Shift+' : '') +
      (keyNames[key] ?? key)
    const name = id.startsWith('speedEdit.')
      ? 'inspector.' + id.slice(10)
      : id.startsWith('rate.')
      ? 'rating' + id.slice(5)
      : id.startsWith('label.')
        ? 'label' + id.slice(6)
        : id.startsWith('nudgeCrop.')
          ? id
          : modifiers & 2 && ['previous', 'next', 'previousRow', 'nextRow', 'first', 'last'].includes(id)
            ? id + 'Range'
            : featureOf(id)
    if (!name) throw Error('No action for ' + id)
    if (!key) {
      keyless[slot] = name
      continue
    }
    if (slot) shortcutSlots[(scope === 'lightbox' ? 'lightbox:' : scope === 'speedEdit' ? 'hold:' : '') + chord] = slot
    if (scope === 'speedEdit') speedEditKeys[chord] = id.slice(10) as SpeedEditControl
    else if (scope === 'lightbox') lightboxKeys[chord] = name
    else if (scope === 'crop') cropKeys[chord] = name
    else if (scope === 'printer') printerKeys[chord] = name
    else shortcuts[chord] = name
  }
  Object.assign(shortcuts, {
    'Ctrl+y': 'edit.redo',
    Backspace: shortcuts.Delete,
    'Ctrl+Backspace': shortcuts['Ctrl+Delete'],
  })
}
installKeys()
subscribe(installKeys)
export const menus = Object.fromEntries(menuSpecs.map(({ id, sections }) => [id, sections]))
/** The control a submenu of choices stands for. */
export const pickers: Record<string, string> = {
  rating: 'contact.rating',
  label: 'contact.label',
  presets: 'preset.choose',
  ratio: 'inspector.frame.ratio',
  guide: 'canvas.guide',
  orientation: 'library.orientation',
}
export const rowFeature = (row: MenuRow) =>
  row.roll ? rollFeatures[row.roll] : row.command ? featureOf(row.command) : undefined
export const rowTitle = (row: MenuRow) =>
  row.menu ? 'menu.' + row.menu
    : row.command === 'checkUpdates' ? 'update.check'
      : row.roll === 'tether' ? 'command.tetherRoll'
        : row.command === 'tether' && get().state.tether?.session ? 'command.tetherStop'
          : row.command === 'lock' && lockedAll(get()) ? 'command.unlock'
            : row.command === 'secondDisplay' && get().state.secondDisplay.isOpen ? 'command.secondDisplayClose'
              : 'command.' + (row.command ?? row.roll)
const plain = (s: UI) => {
  const f = s.state.libraryFilter
  return !s.state.searchText.trim() && !f.minimumRating && !f.colorLabel && !f.favoritesOnly && !f.lockedOnly && f.developmentState === 'any' && !f.exportState
}
/** Negatives among these photos that are still to be developed. */
const pending = (s: UI, ids: string[]) =>
  ids.filter((id) => {
    const a = s.assets.get(id)
    return !!a && !developed(a) && !s.state.missingOriginals.includes(id)
  }).length
/** Follows the selection, with the number of photos that change. */
export function convertTitle(s: UI, prefix = 'edit.') {
  const count = s.state.selectedAssetIDs.length > 1 && s.state.selectedSection !== 'trash' ? pending(s, s.state.selectedAssetIDs) : 0
  return count ? t(prefix + 'convertCount', count) : t(prefix + 'convert')
}
/** Everything on screen: the whole roll unless something hides part of it. */
function batchTitle(s: UI) {
  const loose = s.state.filteredAssets.filter((id) => !stitchPart(s.assets.get(id), s.assets)),
    count = s.state.selectedSection === 'trash' ? 0 : pending(s, loose),
    key = 'command.batch' + (s.state.selectedSection === 'roll' && plain(s) ? 'Roll' : '')
  return count ? t(key + 'Count', count) : t(key)
}
/** The text of a row. One names the photo it takes its settings from. */
export const rowLabel = (row: MenuRow) => {
  if (row.command === 'undo' || row.command === 'redo') {
    const { testStrip, undoTarget, redoTarget } = get().state
    const action = row.command === 'undo' ? undoTarget : redoTarget
    const target = row.command === 'undo' && testStrip ? t('testStrip.title') : action && studioText(action)
    return target ? t('history.' + row.command, target) : t(rowTitle(row))
  }
  if (row.command === 'convert') return convertTitle(get(), 'command.')
  if (row.command === 'batch') return batchTitle(get())
  const { state, assets } = get(),
    from = row.command === 'reuse' && assets.get(state.lastDevelopedID ?? '')
  if (row.command === 'externalEdit' && state.preferences.editor) return t('command.externalEditIn', state.preferences.editor)
  if (row.command === 'cancelArchive' && state.archive.pending) return t('archive.discard')
  return from ? t('command.reuseFrom', from.filename) : t(rowTitle(row))
}
/** Everything the menus hold, with the way there, for the command palette. */
export interface Listed { name: string; row: MenuRow; path: string[] }
const listed = (sections: MenuRow[][], path: string[]): Listed[] =>
  sections.flat().flatMap((row) => {
    const name = row.menu ? pickers[row.menu] : rowFeature(row)
    return [
      ...(name && name !== 'library.orientation' ? [{ name, row, path }] : []),
      ...listed(row.sections ?? [], [...path, 'menu.' + row.menu]),
    ]
  })
export const allCommands = menuSpecs.flatMap(({ id, sections }) => listed(sections, ['menu.' + id]))
export const keyTitle = (name: string) =>
  name
    .split('+')
    .map((k) => (k.length === 1 ? k.toUpperCase() : t('key.' + k)))
    .join('+')
export const keyOf = (name: string) => {
  const key = Object.keys(shortcuts).find((k) => shortcuts[k] === name)
  return key && keyTitle(key)
}
// For looking and marking. Everything else belongs to the workspace and
// brings it back first, as StudioCommand.staysInLightbox does.
const staysInLightbox = (name: string) =>
  /^(lightbox|second-display|rating|label|previous|next|first|last|preview\.hud|contact\.(favorite|trash)$|share\.cancel$|edit\.(undo|redo|convert|copy-photos|copy|paste|reuse|cancel)$)/.test(name) ||
  ['preview.compare', 'preview.clipping'].includes(name) ||
  (!!get().state.lightbox?.survey && ['preview.zoom', 'preview.detail'].includes(name))
function lightboxShortcut(e: KeyboardEvent, key: string) {
  if (e.ctrlKey || e.altKey) return e.repeat ? undefined : shortcuts[key]
  // Without a loupe, its key zooms as it does in the workspace.
  const survey = !!get().state.lightbox?.survey
  const name = survey && lightboxKeys[key] === 'lightbox.zoom' ? shortcuts[key] : (lightboxKeys[key] ?? shortcuts[key])
  if (!name) return
  // Keys of the hidden workspace are swallowed, so nothing happens out of
  // sight and the lightbox does not end by accident.
  if (!staysInLightbox(name) || (e.repeat && !/previous|next/.test(name))) e.preventDefault()
  else return name
}
/** Longer than a tap: the key was held down to look. */
export const holdMilliseconds = 350
// A clicked button keeps the focus, but the next Space is not meant for it.
let tabbed = false
document.addEventListener('keydown', (e) => (tabbed ||= e.key === 'Tab'), true)
document.addEventListener('pointerdown', () => (tabbed = false), true)
/** Space moves the photo. It still presses a control reached by keyboard. */
export function takesHand(e: KeyboardEvent) {
  const el = e.target
  return (
    e.key === ' ' && !e.ctrlKey && !e.altKey && !e.metaKey && !get().state.lightbox && !!get().state.selectedAssetID &&
    !(el instanceof HTMLElement &&
      el.closest('textarea,select,input:not([type=range],[type=checkbox]),[contenteditable=true],dialog' + (tabbed ? ',:focus' : '')))
  )
}
/** Tools, the lightbox and the original need the keys for themselves. */
export const showsPrinter = (s: UI): boolean =>
  !!s.state.printer && !s.state.testStrip && !s.state.lightbox && s.tool === 'none' && can('edit.printer-keys')
export function fineTune(name: string, fine = false, group?: string) {
  const [, control, direction] = name.split('.')
  ui({ compare: false })
  void command({ type: 'fineTune', control: control as FineTuneControl, up: direction === 'up', fine, group })
}
/** The step of a printer key, never while something is typed. */
export function printerStep(e: KeyboardEvent) {
  if (e.defaultPrevented || e.isComposing || e.metaKey || e.ctrlKey || e.altKey || !showsPrinter(get())) return
  const el = e.target
  if (el instanceof HTMLElement &&
    el.closest('textarea,select,input:not([type=range],[type=checkbox]),[contenteditable=true],dialog,[role=menu]')) return
  return printerKeys[e.key.toLowerCase()]
}
/** Everything else puts the test strip away without a change. */
const staysInStrip = (name: string) =>
  name.startsWith('second-display.') || ['edit.test-strip', 'preview.cast', 'edit.finish', 'shell.palette', 'shell.help', 'shell.guide', 'shell.settings', 'shell.photo-only', 'shell.sidebar', 'shell.inspector',
    'shell.filmstrip', 'shell.histogram', 'workspace.search'].includes(name)
/** The strip takes every key; nothing happens behind it. */
export function stripKey(e: KeyboardEvent): boolean {
  const s = get(), strip = s.state.testStrip, el = e.target
  if (!strip || s.state.lightbox || e.isComposing || e.metaKey || e.ctrlKey || e.altKey) return false
  if (el instanceof HTMLElement && el.closest('textarea,select,input,[contenteditable=true],dialog,[role=menu]')) return false
  const run = (values: { action: 'move' | 'take' | 'close' | 'finish'; dx?: number; dy?: number; index?: number }) => {
    if (!e.repeat || values.action === 'move') void command({ type: 'testStrip', ...values })
    return true
  }
  switch (e.key) {
    case 'ArrowLeft': return run({ action: 'move', dx: -1 })
    case 'ArrowRight': return run({ action: 'move', dx: 1 })
    case 'ArrowUp': return run({ action: 'move', dy: -1 })
    case 'ArrowDown': return run({ action: 'move', dy: 1 })
    case 'Escape': return run({ action: 'close' })
    case 'Enter':
    case ' ':
      // A button with the focus is pressed as everywhere else.
      if (el instanceof HTMLElement && el.closest('button')) return false
      return run(strip.focus === 4 ? { action: 'finish' } : { action: 'take', index: strip.focus })
  }
  if (shortcuts[e.key.toLowerCase()] === 'edit.test-strip') return run({ action: 'finish' })
  if (shortcuts[e.key.toLowerCase()] === 'preview.cast') return false
  return e.key.length === 1 || e.key === 'Delete' || e.key === 'Backspace'
}
const greyKeys: Record<string, [number, number]> = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }
export function shortcut(e: KeyboardEvent) {
  if (e.defaultPrevented || composing(e) || e.metaKey) return
  const el = e.target
  if (
    el instanceof HTMLElement &&
    el.closest('textarea,input:not([type=range],[type=checkbox]),[contenteditable=true],dialog')
  )
    return
  if (el instanceof HTMLSelectElement && (!e.ctrlKey || e.key === 'ArrowDown')) return
  if (el instanceof HTMLElement && el.closest('button,input') && e.key === 'Enter' && (tabbed || get().tool === 'none'))
    return
  if (el instanceof HTMLInputElement && /^(Arrow|Home|End)/.test(e.key)) return
  const key =
    (e.ctrlKey ? 'Ctrl+' : '') +
    (e.altKey ? 'Alt+' : '') +
    (e.shiftKey ? 'Shift+' : '') +
    (e.key.length === 1 ? e.key.toLowerCase() : e.key)
  if (get().state.lightbox) return lightboxShortcut(e, key)
  if (get().tool === 'greyPair') {
    const way = greyKeys[e.key]
    if (way && !e.ctrlKey && !e.altKey && get().state.greyPair?.points.length) {
      const step = e.shiftKey ? 0.01 : 0.002
      e.preventDefault()
      return void command({ type: 'greyPair', action: 'nudge', dx: way[0] * step, dy: way[1] * step })
    }
    if (key === 'Escape') return 'canvas.grey-discard'
    if (key === 'Enter') return 'edit.finish'
  }
  if (get().tool === 'fade') {
    if (key === 'Escape') return 'canvas.fade-discard'
    if (key === 'Enter') return 'edit.finish'
  }
  const name = (get().tool === 'crop' && cropKeys[key]) || shortcuts[key]
  if (e.repeat && !key.includes('Arrow') && !['[', ']'].includes(key)) return
  if (['smaller', 'larger'].includes(name) && get().tool !== 'healSpots') return
  if (name === 'contact.trash' && get().tool === 'healSpots') return e.ctrlKey ? undefined : 'heal.delete'
  return name
}
/** The magnified cast is never compared with anything. */
function endCast() {
  if (get().state.castView) void command({ type: 'castView', on: false })
}
/** Counts through the lightbox also without the keyboard. */
export function mark(
  value: Partial<Pick<FilmAsset, 'rating' | 'colorLabel' | 'isFavorite'>>,
  advance = false,
) {
  void command({ type: 'mark', value, advance: advance || !!get().state.lightbox })
}
export function cropTo(aspect: CropAspectPreset) {
  const a = current(get())
  if (!a) return
  if (get().tool !== 'crop') tool('crop')
  void command({ type: 'crop', id: a.id, action: 'ratio', aspect })
}
export function nudgeCorner(points: NormalizedPoint[], index: number, dx: number, dy: number) {
  return points.map((p, i) => i === index
    ? { x: clamp(p.x + dx / canvasKeys.steps), y: clamp(p.y + dy / canvasKeys.steps) } : p)
}
export const activeJobs = () => get().state.exportJobs.some((j) => ['queued', 'running'].includes(j.status))
/** The roll of the photo in view, otherwise the opened one. */
export const rollInView = (s: UI) =>
  currentRoll(s) ??
  (s.state.selectedSection === 'roll' ? s.state.rolls.find((r) => r.id === s.state.selectedRollID) : undefined)
export function canFindRetakes(r?: FilmRoll) {
  return !!r && !r.removedAt && r.assets.filter((a) => !a.trashedAt && !a.copyOf && !a.sourceAssetID && !a.isSlide).length >= 2
}
export const canFindFixedDust = (r?: FilmRoll) => {
  const photos = fixedDustPhotos(get().state, r, rollInView(get()))
  return photos.length >= 4 && photos.some((a) => !holds(get(), a.id, true))
}
export function canRoll(name: string, any = rollInView(get())) {
  // A removed roll can only be restored, from its photos.
  const r = any && isActive(any) ? any : undefined
  const { batch, tether } = get().state,
    photos = r?.assets.filter((a) => !a.trashedAt) ?? []
  switch (name) {
    case 'library.add':
      return !!r && !batch && !get().importing && !get().state.interruptedImport
    case 'library.tether':
      return !!r && !tether?.session
    case 'library.history':
      return !!r && !batch && !get().importing && !get().state.protection
    case 'library.folder':
      return !!(r?.sourceFolder ?? r?.assets[0])
    case 'library.records':
      return photos.length > 0
    case 'library.consistency':
      return photos.some((a) => !a.isSlide)
    case 'library.shared-range':
      return !batch && !!r && (sharesRange(r) || photos.filter((a) => a.isConverted && !a.isSlide && !a.copyOf).length >= 3)
    case 'library.white-source':
      return !batch && !!r && (!!r.borrowedWhite || photos.some((a) => a.isConverted && filmKind(a) === 'negative'))
    case 'library.whites':
      return !batch && photos.some((a) => a.isConverted && filmKind(a) === 'negative')
    case 'library.slides':
    case 'library.negatives':
    case 'library.black-and-white': {
      const kind = kinds[name]
      return !!r && !batch && (filmKind(r) !== kind || r.assets.some((a) => filmKind(a) !== kind))
    }
    case 'library.package':
      return !batch && !get().importing && photos.length > 0
    case 'library.level':
    case 'library.contact-sheet':
      return !batch && photos.length > 0
    case 'library.batch':
      return !batch && photos.some((a) => !developed(a))
    case 'library.export-changed':
      return !batch && photos.some((a) => get().state.changedExports.includes(a.id))
    case 'library.export':
      return !batch && photos.length > 0
    case 'library.web-album':
      return !batch && photos.some(developed)
    default:
      return !!r && !batch
  }
}
/** What "export again" takes: of the selection, or else of everything on screen. */
export const changedPhotos = ({ selectedAssetIDs, filteredAssets, changedExports }: UI['state']) =>
  (selectedAssetIDs.length > 1 ? selectedAssetIDs : filteredAssets).filter((id) => changedExports.includes(id))
/** The album filled by hand that is open. */
export const ownAlbum = ({ state }: UI) =>
  state.selectedSection === 'smartAlbum' ? state.photoAlbums.find((x) => x.id === state.selectedAlbumID) : undefined
const steps: Record<string, AlbumStep> = {
  'album.earlier': 'earlier', 'album.later': 'later', 'album.first': 'first', 'album.last': 'last',
}
/** Why the photos of an album cannot be arranged, as LibraryStore says it. */
export const arrangeRefusal = (s: UI) =>
  !ownAlbum(s) ? t('studio.arrangeInAlbum') : !s.state.albumOrder ? t('studio.arrangeOrder')
    : !current(s) ? t('studio.selectFirst') : s.state.protection ? t('studio.locked') : undefined
/** Why there is no photo on another display. */
export const secondDisplayRefusal = (s: UI) =>
  !s.state.secondDisplay.displays.length ? t('studio.noSecondDisplay') : !current(s) ? t('studio.selectFirst') : undefined
export const albumEditRefusal = ({ state }: UI) => state.albumEditRefusal ? studioText(state.albumEditRefusal)
  : state.protection === 'locked' || state.protection === 'damaged' ? t('studio.locked') : undefined
/** Why a menu row is greyed out, where that is not plain to see. */
export const rowRefusal = (name: string, s: UI) =>
  name === 'photo.three-light' ? (s.state.threeLightRefusal ? studioText(s.state.threeLightRefusal) : t(s.state.sharing ? 'rgb.busy' : 'rgb.select'))
    : name === 'photo.exposure-bracket' ? (s.state.exposureBracketRefusal ? studioText(s.state.exposureBracketRefusal) : t(s.state.sharing ? 'bracket.busy' : 'bracket.select'))
    : name === 'second-display.lock' && !s.state.secondDisplay.isOpen ? t('studio.secondDisplayClosed')
      : name === 'album.new' || name === 'album.edit' || (name === 'album.delete' && !ownAlbum(s)) ? albumEditRefusal(s)
        : name.startsWith('second-display.') ? secondDisplayRefusal(s)
          : steps[name] ? arrangeRefusal(s) : undefined
/** The check mark of a menu row, or undefined for a plain command. */
export function checked(name: string, s: UI): boolean | undefined {
  const { state } = s
  switch (name) {
    case 'shell.photo-only': return s.photoOnly
    case 'shell.sidebar': return s.sidebar && !s.photoOnly
    case 'shell.inspector': return s.inspector && !s.photoOnly
    case 'shell.filmstrip': return state.preferences.showsFilmstrip && !s.photoOnly
    case 'second-display.photo':
    case 'second-display.comparison':
    case 'second-display.lightbox': return state.secondDisplay.content === name.slice(15)
    case 'second-display.lock': return state.secondDisplay.isLocked
    case 'shell.histogram': return state.preferences.showHistogram
    case 'preview.clipping': return state.preferences.showClipping
    case 'preview.cast': return !!state.castView
    case 'preview.densitometer': return !!state.densitometer
    case 'inspector.negative': return !!state.negative?.isOpen
    case 'edit.printer-keys': return showsPrinter(s)
    case 'edit.test-strip': return !!s.state.testStrip
    case 'preview.compare': return s.compare
    case 'compare.wipe': return comparing(s) && layout(s) === 'wipe'
    case 'compare.side': return comparing(s) && layout(s) === 'sideBySide'
    case 'consistency.show': return !!state.consistency
    case 'consistency.range': return sharesRange(rollInView(get()))
    case 'inspector.develop.own-range': return state.density[state.selectedAssetID ?? '']?.sharedRange === 'alone'
    case 'consistency.groups': return !!state.consistency?.lights
    case 'contact.favorite': return !!current(s)?.isFavorite
    case 'inspector.frame.crop': return s.tool === 'crop'
    case 'heal.brush': return s.tool === 'healSpots'
    case 'inspector.frame.bounds': return s.overlay
    case 'library.group-none':
    case 'library.group-year':
    case 'library.group-stock': return state.rollList.grouping === name.slice(14)
    case 'edit.slide':
    case 'edit.negative':
    case 'edit.black-and-white': return !!current(s) && filmKind(current(s)!) === kinds[name]
    case 'library.slides':
    case 'library.negatives':
    case 'library.black-and-white': return !!rollInView(s) && filmKind(rollInView(s)!) === kinds[name]
  }
}
/** Photos of a roll that is still being developed: its colours settle at the end. */
const exportWaits = (s: UI, ids: string[]) => {
  const rolls = new Set((s.state.batch?.waiting ?? []).map((id) => s.rollFor.get(id)?.id))
  return !!s.state.batch && ids.some((id) => rolls.has(s.rollFor.get(id)?.id))
}
/** Changes what all versions of a photo have in common. */
const shared = /^(edit\.(slide|negative|black-and-white)|heal\.|inspector\.frame\.|preview\.hud\.(rotate|flip))/
/** Those that can be locked are, so the command unlocks. */
export const lockedAll = (s: UI, ids = s.state.selectedAssetIDs) => {
  const photos = ids.map((id) => s.assets.get(id)).filter((x) => !!x && developed(x) && !waiting(s, x.id))
  return photos.length > 0 && photos.every((x) => x!.isLocked)
}
export function can(name: string) {
  if (rollRows.has(name)) return canRoll(name)
  const s = get(),
    state = s.state,
    a = current(s),
    busy = !!state.batch,
    trash = state.selectedSection === 'trash',
    framing = shared.test(name),
    /** Nothing selected can change: it is locked, or the batch has not come to it. */
    held = !!a && state.selectedAssetIDs.every((id) => holds(s, id, framing)),
    editable = !!a && !holds(s, a.id, framing) && !trash && !state.missingOriginals.includes(a.id),
    /** Looked at, compared and kept, whether it is locked or not. */
    viewable = !!a && !waiting(s, a.id) && !trash && !state.missingOriginals.includes(a.id)
  if (fineTuning(name) || name === 'edit.printer-keys') return editable
  if (name === 'edit.test-strip' && !state.enabledCommands) {
    const paused = a?.adjustments.pausedSections ?? []
    return editable && !(paused.includes('tone') && (paused.includes('whiteBalance') || a.adjustments.monochrome?.isEnabled))
  }
  const id = commandIDs.get(name)
  // Spatial tools and their Enter/Delete routing belong to the active canvas.
  if (
    state.enabledCommands &&
    id &&
    !['finishEditing', 'removeSpot', 'cropOrientation', 'cancelCrop', 'brushSmaller', 'brushLarger'].includes(id) &&
    !state.enabledCommands.includes(id)
  )
    return false
  const custom = state.developmentPresets.some(
    (p) => p.id === state.activeDevelopmentPresetID && !p.isBuiltIn,
  )
  if (
    name.startsWith('rating') ||
    name.startsWith('label') ||
    ['contact.rating', 'contact.label', 'contact.favorite'].includes(name)
  )
    return !!a && !trash
  switch (name) {
    case 'shell.photo-only':
    case 'shell.inspector':
    case 'shell.filmstrip':
      return !isEmpty(s)
    case 'second-display.window':
    case 'second-display.display':
    case 'second-display.photo':
    case 'second-display.comparison':
    case 'second-display.lightbox':
      return state.secondDisplay.isOpen || !secondDisplayRefusal(s)
    case 'second-display.lock':
      return state.secondDisplay.isOpen && (state.secondDisplay.isLocked || (!!a && !trash))
    case 'album.new':
      return state.rolls.some(isActive) && !albumEditRefusal(s)
    case 'photo.rename':
      return !!a && !trash && !busy && !state.protection && !state.tether?.session && !activeJobs()
    case 'photo.show-roll':
      return !!a && !trash && (state.selectedSection !== 'roll' || state.selectedRollID !== s.rollFor.get(a.id)?.id)
    case 'photo.move':
      return !!a && !trash && !busy && !state.protection
    case 'photo.split-roll':
      return !!a && !trash && !busy && !state.protection && currentRoll(s)?.assets.find((x) => !x.trashedAt)?.id !== a.id
    case 'yearbook.show':
      return state.rolls.length > 0
    case 'album.edit':
      return state.selectedSection === 'smartAlbum' && !ownAlbum(s) && !albumEditRefusal(s)
    case 'album.delete':
      return state.selectedSection === 'smartAlbum' && (ownAlbum(s) ? !state.protection : !albumEditRefusal(s))
    case 'album.create':
      return state.rolls.some(isActive) && !state.protection
    case 'album.rename':
      return !!ownAlbum(s) && !state.protection
    case 'album.collect':
    case 'album.toggle':
      return !!a && !trash && !state.protection
    case 'album.remove':
      return !!a && !!ownAlbum(s) && !state.protection
    case 'album.earlier':
    case 'album.later':
    case 'album.first':
    case 'album.last':
      return !arrangeRefusal(s)
    case 'edit.undo':
      return state.canUndo || !!state.testStrip
    case 'edit.redo':
      return state.canRedo
    case 'contact.all':
      return !!state.filteredAssets.length
    case 'contact.clear':
    case 'preview.compare':
    case 'contact.reveal':
    case 'preview.zoom':
    case 'preview.detail':
      return !!a
    case 'edit.copy':
      return !!a && !trash
    case 'edit.copy-photos':
    case 'photoprint.show':
      return !!a && !trash && !busy
    case 'edit.external':
      return !!a && !trash && !busy && !state.protection
    case 'photo.three-light':
      return state.enabledCommands?.includes('threeLight') ?? !!threeLightShots(state)
    case 'photo.exposure-bracket':
      return state.enabledCommands?.includes('exposureBracket') ?? !!exposureBracketShots(state)
    case 'sequence.compose':
      return !trash && !busy && state.selectedAssetIDs.length >= sequenceBounds.min &&
        state.selectedAssetIDs.length <= sequenceBounds.max && state.selectedAssetIDs.every((key) => {
          const item = s.assets.get(key)
          return !!item && developed(item) && !state.missingOriginals.includes(key)
        })
    case 'photo.stitch':
      return !trash && !busy && !state.protection && stitchable(state)
    case 'share.cancel':
      return !!state.sharing
    case 'edit.paste':
    case 'edit.selective':
      return !!state.adjustmentClipboard && !!a && !held && !trash && !state.missingOriginals.includes(a.id)
    case 'edit.convert':
      return (state.selectedAssetIDs.length < 2 ? !held : !busy) && !trash && state.selectedAssetIDs.some((id) => !!s.assets.get(id) && !s.assets.get(id)!.isSlide && !state.missingOriginals.includes(id))
    case 'edit.slide':
    case 'edit.negative':
    case 'edit.black-and-white':
      return !!a && !held && !trash && state.selectedAssetIDs.some((id) => !!s.assets.get(id) && filmKind(s.assets.get(id)!) !== kinds[name] && (name === 'edit.slide' || !s.assets.get(id)!.retouchedFrom))
    case 'edit.lock':
      return !!a && !trash && state.selectedAssetIDs.some((id) => !!s.assets.get(id) && developed(s.assets.get(id)!) && !waiting(s, id))
    case 'edit.reuse':
      return !!state.lastDevelopedID && !held && !trash && state.selectedAssetIDs.some((id) => id !== state.lastDevelopedID)
    case 'inspector.develop.auto-balance':
    case 'inspector.develop.roll-headroom':
      return !!a && !held && !trash && state.selectedAssetIDs.some((id) => balanceable(s.assets.get(id)))
    case 'match.show':
      return !!a && developed(a) && !waiting(s, a.id) && !trash && state.selectedAssetIDs.some((id) => id !== a.id && s.assets.has(id) && developed(s.assets.get(id)!))
    case 'edit.cancel':
      return busy
    case 'edit.finish':
      return s.tool !== 'none' || comparing(s) || !!state.densitometer || showsPrinter(s) || !!state.testStrip
    case 'preview.cast':
      return !!a && developed(a) && !monochrome(a) && !s.compare && !comparing(s) && !state.lightbox &&
        !state.missingOriginals.includes(a.id)
    case 'inspector.negative':
      return !!state.negative
    case 'preview.densitometer':
      return !!state.densitometer || (!!a && !comparing(s) && !state.lightbox)
    case 'canvas.cancel':
      return s.tool === 'crop'
    case 'canvas.grey-discard':
      return s.tool === 'greyPair'
    case 'canvas.grey-apply':
      return s.tool === 'greyPair' && !!state.greyPair?.targets
    case 'canvas.fade-discard':
      return s.tool === 'fade'
    case 'canvas.fade-group':
      return s.tool === 'fade' && !!state.fade?.group && !state.fade.isBusy
    case 'canvas.fade-apply':
      return s.tool === 'fade' && !!state.fade?.targets
    case 'inspector.curve.fade':
    case 'inspector.local.grey-pair':
    case 'inspector.curve.grey-pair':
      return editable && developed(a!) && (!a!.adjustments.monochrome?.isEnabled || !!a!.adjustments.pausedSections?.includes('monochrome')) &&
        !a!.adjustments.pausedSections?.includes('curve')
    case 'workspace.search':
      return state.rolls.length > 0
    case 'library.roll-filter':
    case 'library.group-none':
    case 'library.group-year':
    case 'library.group-stock':
      return state.rolls.filter(isActive).length > 1
    case 'compare.wipe':
    case 'compare.side':
      return viewable
    case 'preset.save':
      return viewable
    case 'snapshot.save':
      return viewable && (a?.snapshots?.length ?? 0) < snapshotLimits.count
    case 'version.create':
      return !!a && !trash && !busy
    case 'lightbox.survey':
      return !state.lightbox && !trash && state.selectedAssetIDs.length >= 2 && state.selectedAssetIDs.length <= 9
    case 'lightbox.open':
      return !!state.lightbox || state.filteredAssets.length > 0
    case 'lightbox.play':
      return state.lightbox ? !state.lightbox.survey && state.lightbox.count > 1 : state.filteredAssets.length > 0
    case 'lightbox.previous':
      return (state.lightbox?.position ?? 0) > 1
    case 'lightbox.next':
      return !!state.lightbox && state.lightbox.position < state.lightbox.count
    case 'lightbox.close':
    case 'lightbox.backdrop':
    case 'lightbox.details':
      return !!state.lightbox
    case 'lightbox.zoom':
      return !!state.lightbox && !state.lightbox.survey
    case 'inspector.frame.level':
      return !!a && editable
    case 'level.show':
      return !trash && !!currentRoll(s)?.assets.some((x) => !x.trashedAt && !holds(s, x.id, true))
    case 'consistency.range':
      return canRoll('library.shared-range')
    case 'inspector.develop.own-range':
      return !!a && !trash && !holds(s, a.id) && ['shared', 'alone'].includes(state.density[a.id]?.sharedRange ?? '')
    case 'consistency.white-source':
      return canRoll('library.white-source')
    case 'consistency.whites':
      return canRoll('library.whites')
    case 'consistency.show':
    case 'consistency.groups':
      return !!state.consistency || !!currentRoll(s)?.assets.some((x) => !x.trashedAt)
    case 'edit.batch':
      return !busy && !trash && pending(s, state.filteredAssets) > 0
    case 'print.sheet':
      return !busy && !trash && state.filteredAssets.length > 0
    case 'webalbum.show':
      return !busy && !trash && state.rolls.some((r) => r.assets.some((x) => developed(x) && state.filteredAssets.includes(x.id)))
    case 'contact.restore':
      return !!a && trash
    case 'contact.restore-roll':
      return trash && !busy && state.selectedAssetIDs.some((id) => s.rollFor.get(id)?.removedAt)
    case 'library.orientation':
      // The roll menu is present even when the library is empty. Keep its
      // choices inert until there is a roll to update, matching Studio's
      // rawPolicy command validation and avoiding a non-null assertion in the
      // picker callback.
      return !!rollInView(s) && !busy && !trash
    case 'library.empty':
      return !!state.counts.trash
    case 'contact.trash':
      return !!a && !trash && !busy && s.tool === 'none'
    case 'protection.recover':
      return ['readonly', 'damaged'].includes(state.protection ?? '')
    case 'update.check':
      return state.update !== 'checking'
    case 'rig.light':
      return !!currentRoll(s)?.flatFieldProfile
    case 'rig.retakes':
      return !trash && canFindRetakes(rollInView(s))
    case 'dust.fixed':
      return !trash && canFindFixedDust()
    case 'rig.setup':
    case 'tether.setup':
      return true
    case 'shell.import':
      return !busy && !s.importing && !state.interruptedImport
    case 'archive.now':
      return !state.protection && !state.archive.pending && !state.archive.busy
    case 'archive.restore':
      return state.protection !== 'locked' && !state.archive.pending && !state.archive.busy
    case 'archive.cancel':
      return state.archive.busy || state.archive.pending
    case 'library.find-originals':
      return !busy && !s.importing && !!state.missingOriginals.length
    case 'shell.cancel-import':
      return state.enabledCommands ? true : !!s.importing && !s.importing.isCancelling
    case 'preset.import':
    case 'split.import-templates':
      return !busy
    case 'recipe.share':
      return viewable && developed(a!)
    case 'recipe.open':
      return !trash
    case 'split.export-template': {
      const template = state.stripLayout?.templateID
      return !!template && !busy &&
        (!state.enabledCommands || state.enabledCommands.includes('exportTemplate.' + template))
    }
    case 'export.previous':
    case 'export.setup':
      return (
        !!a &&
        !trash &&
        !exportWaits(s, state.selectedAssetIDs) &&
        state.protection !== 'locked' &&
        state.selectedAssetIDs.length > 0
      )
    case 'export.changed':
      return !trash && changedPhotos(state).length > 0 && !exportWaits(s, changedPhotos(state))
    case 'preset.rename':
    case 'preset.delete':
    case 'preset.update':
      return custom && !busy
    case 'preset.export':
      return !!state.activeDevelopmentPresetID && !busy
    case 'preview.hud.previous':
      return state.filteredAssets.indexOf(a?.id ?? '') > 0
    case 'preview.hud.next':
      return state.filteredAssets.indexOf(a?.id ?? '') < state.filteredAssets.length - 1
    case 'inspector.frame.split':
      return viewable && !busy && !a?.sourceAssetID
    case 'inspector.local.add':
      return editable && developed(a!) && (a!.adjustments.localAdjustments?.length ?? 0) < maskLimit
    case 'inspector.local.edges':
      return editable && state.selectedAssetIDs.some((id) => {
        const x = s.assets.get(id)
        return !!x && developed(x) && (x.adjustments.localAdjustments?.length ?? 0) < maskLimit
      })
    case 'inspector.local.print-map':
      return editable && !a!.isSlide && developed(a!) &&
        !!a!.adjustments.localAdjustments?.some((m) => m.isEnabled && (m.amount ?? 1) > 0 && (m.tone.exposure !== 0 || m.tone.contrast !== 0))
    case 'inspector.frame.clear':
    case 'inspector.frame.orientation':
    case 'inspector.local.sample':
    case 'inspector.frame.crop':
    case 'inspector.frame.ratio':
      return editable && developed(a!)
    case 'inspector.develop.chart':
    case 'inspector.frame.fit':
    case 'inspector.frame.bounds':
    case 'inspector.frame.manual':
    case 'inspector.frame.auto':
      return editable && !!a?.isConverted
    case 'inspector.frame.reanalyze':
      return editable && !busy && !!a?.isConverted
    default:
      return !/^(inspector|edit|preset|heal|preview.hud)\./.test(name) || editable
  }
}
export function pick(
  kind: 'import' | 'folder' | 'flat' | 'preset' | 'template' | 'cube',
  fn: (path: string, paths: string[]) => void,
) {
  void client
    .invoke('host.pick', { kind })
    .then((paths) => {
      if (paths.length) fn(paths[0], paths)
    })
    .catch(fail)
}
export function reveal(url: string) {
  void client.invoke('host.reveal', { url }).catch(fail)
}
export function rollAction(name: string, r: FilmRoll) {
  const update = (action: Extract<StudioCommand, { type: 'roll' }>['action'], value?: string) =>
    command({ type: 'roll', id: r.id, action, value })
  switch (name) {
    case 'library.add':
      pick('import', (_, paths) => command({ type: 'import', paths, rollID: r.id }))
      break
    case 'library.tether':
      void command({ type: 'tether', action: 'open', rollID: r.id })
      break
    case 'library.batch':
      void command({ type: 'batch', rollID: r.id })
      break
    case 'library.slides':
      void update('slide')
      break
    case 'library.negatives':
      void update('negative')
      break
    case 'library.black-and-white':
      void update('blackAndWhite')
      break
    case 'library.export':
      void command({ type: 'prepareExport', rollID: r.id })
      break
    case 'library.export-changed':
      void command({ type: 'prepareExport', rollID: r.id, changed: true })
      break
    case 'library.contact-sheet':
      void command({ type: 'contactSheet', action: 'open', rollID: r.id })
      break
    case 'library.web-album':
      void command({ type: 'webAlbum', action: 'open', rollID: r.id })
      break
    case 'library.package':
      void update('package')
      break
    case 'library.level':
      void command({ type: 'autoLevel', action: 'open', rollID: r.id })
      break
    case 'library.records':
      void command({ type: 'frameLog', action: 'open', rollID: r.id })
      break
    case 'library.shared-range':
      void command({ type: 'consistency', action: 'range', rollID: r.id })
      break
    case 'library.white-source':
      void command({ type: 'whiteSource', action: 'open', rollID: r.id })
      break
    case 'library.whites':
      void command({ type: 'consistency', action: 'whites', rollID: r.id })
      break
    case 'library.consistency':
      void command({ type: 'consistency', action: 'open', rollID: r.id })
      break
    case 'library.rename':
      studioPrompt(t(name), (v) => update('rename', v), undefined, r.name)
      break
    case 'library.stock':
      void command({ type: 'filmStock', action: 'open', rollID: r.id })
      break
    case 'library.history':
      void command({ type: 'rollHistory', action: 'open', rollID: r.id })
      break
    case 'library.new-photos':
      void command({ type: 'newPhotos', action: 'open', rollID: r.id })
      break
    case 'library.relink':
      pick('folder', (v) => update('relink', v))
      break
    case 'library.folder': {
      const folder = r.sourceFolder ?? r.assets[0]?.url
      if (folder) reveal(folder)
      break
    }
    case 'library.remove':
      // Nothing is lost with an empty roll, so there is nothing to ask.
      if (r.assets.some((a) => !a.trashedAt)) studioPrompt(t(name), () => update('remove'), t('removeRoll', r.name))
      else void update('remove')
      break
    case 'inspector.frame.flat':
    case 'inspector.frame.replace':
      pick('flat', (v) => update('flat', v))
      break
    case 'inspector.frame.remove':
      studioPrompt(t(name), () => update('clear'), t('safe'))
      break
  }
}
export function albumAction(name: string, id: string) {
  if (name === 'album.edit') return void command({ type: 'album', action: 'edit', id })
  // Studio asks for the name, and before it deletes.
  if (name === 'album.rename') return void command({ type: 'photoAlbum', action: 'rename', id })
  if (get().state.photoAlbums.some((x) => x.id === id)) return void command({ type: 'photoAlbum', action: 'delete', id })
  const album = get().state.smartAlbums.find((a) => a.id === id)
  studioPrompt(t(name), () => command({ type: 'album', action: 'delete', id }), t('album.deleteText', album?.name ?? ''))
}
export const lightbox = (action: Extract<StudioCommand, { type: 'lightbox' }>['action']) =>
  void command({ type: 'lightbox', action })
export const lightboxSettings = (values: Partial<LightboxSettings>) =>
  void command({ type: 'lightbox', action: 'settings', settings: { ...get().state.lightboxSettings, ...values } })
const after = <T,>(list: readonly T[], value: T) => list[(list.indexOf(value) + 1) % list.length]
let explained = false
function togglePhotoOnly() {
  const photoOnly = !get().photoOnly, key = keyOf('shell.photo-only')
  ui({ photoOnly })
  if (!photoOnly || explained || !key) return
  explained = true
  notice(t('studio.photoOnly', key))
}
/** Ends the photo on its own with one pane; the others stay hidden. */
export function showPane(pane: 'sidebar' | 'inspector' | 'filmstrip') {
  ui({ photoOnly: false, sidebar: pane === 'sidebar', inspector: pane === 'inspector' })
  const showsFilmstrip = pane === 'filmstrip'
  if (get().state.preferences.showsFilmstrip !== showsFilmstrip) void command({ type: 'preferences', values: { showsFilmstrip } })
}
export function execute(name: string, keyboard = false) {
  if (get().state.lightbox) {
    if (!staysInLightbox(name)) lightbox('close')
    else if (/^(preview\.hud\.)?(previous|next|first|last)/.test(name))
      return lightbox(name.match(/previous|next|first|last/)![0] as 'next')
  }
  // Escape first ends whatever is open over the photo.
  if (name === 'edit.finish' && keyboard && get().photoOnly && !can(name)) return togglePhotoOnly()
  if (!can(name)) {
    // A button is greyed out; a key would do nothing without a word.
    const action = fineTuning(name) ? name : commandIDs.get(name) ?? name.replace(/^rating/, 'rate.').replace(/^label/, 'label.')
    if (keyboard && get().state.enabledCommands) void command({ type: 'explain', action })
    return
  }
  if (get().state.testStrip && !staysInStrip(name)) {
    void command({ type: 'testStrip', action: 'close' })
    // The picks are what one would take back here, not the edit before.
    if (name === 'edit.undo') return
  }
  const s = get(),
    state = s.state,
    a = current(s)!,
    d = a?.adjustments,
    ids = state.filteredAssets,
    index = ids.indexOf(state.selectedAssetID ?? '')
  const preset = state.developmentPresets.find((p) => p.id === state.activeDevelopmentPresetID)
  const simple = (
    type:
      | 'convert'
      | 'undo'
      | 'redo'
      | 'copy'
      | 'reuse'
      | 'autoBalance'
      | 'rollHeadroom'
      | 'empty'
      | 'restore'
      | 'restoreRoll'
      | 'reset'
      | 'trash'
      | 'rotateLeft'
      | 'rotateRight'
      | 'flip'
      | 'virtualCopy'
      | 'cancelBatch'
      | 'findOriginals'
      | 'cancelImport'
      | 'cancelShare'
      | 'copyPhotos'
      | 'externalEdit'
      | 'stitch'
      | 'checkUpdates'
      | 'reanalyze',
  ) => void command({ type })
  if (fineTuning(name)) return fineTune(name)
  if (/^rating\d/.test(name)) return mark({ rating: +name.at(-1)! }, keyboard)
  if (/^label\d/.test(name))
    return mark({ colorLabel: +name.at(-1)! }, keyboard)
  if (
    [
      'preview.hud.previous',
      'preview.hud.next',
      'previousRange',
      'nextRange',
      'first',
      'last',
      'firstRange',
      'lastRange',
    ].includes(name)
  ) {
    const i = name.startsWith('first')
      ? 0
      : name.startsWith('last')
        ? ids.length - 1
        : index + (name.includes('previous') ? -1 : 1)
    if (ids[i])
      void command({
        type: 'select',
        id: ids[i],
        mode: name.endsWith('Range') ? 'range' : 'single',
      })
    return
  }
  if (/^(previous|next)Row/.test(name))
    return void command({
      type: 'select',
      row: name.startsWith('next') ? 'down' : 'up',
      columns: s.columns,
      mode: name.endsWith('Range') ? 'range' : 'single',
    })
  if (name.startsWith('nudgeCrop.')) {
    const [, dx, dy] = name.split('.').map(Number)
    // Outside a focused handle the first visible corner is the default.
    if (s.perspective) {
      if (can('inspector.frame.crop')) ui({ perspective: nudgeCorner(s.perspective, 0, dx, dy) })
      return
    }
    return void command({ type: 'crop', id: a.id, action: 'nudge', dx, dy })
  }
  if (rollRows.has(name)) return rollAction(name, rollInView(s)!)
  switch (name) {
    case 'shell.import':
      return pick('import', (_, paths) => command({ type: 'import', paths }))
    case 'rig.light':
      return void command({ type: 'lightCheck', action: 'open' })
    case 'dust.fixed':
      return void command({ type: 'fixedDust', action: 'open' })
    case 'rig.retakes':
      return void command({ type: 'retakes', action: 'open' })
    case 'rig.setup':
      return void command({ type: 'scanRigs', action: 'open' })
    case 'tether.setup':
      return void command({ type: 'tether', action: state.tether?.session ? 'stop' : 'open' })
    case 'shell.photo-only':
      return togglePhotoOnly()
    case 'shell.sidebar':
      if (s.photoOnly) return showPane('sidebar')
      return ui({ sidebar: !s.sidebar })
    case 'shell.inspector':
      if (s.photoOnly) return showPane('inspector')
      return ui({ inspector: !s.inspector })
    case 'shell.histogram':
      return void command({
        type: 'preferences',
        values: { showHistogram: !state.preferences.showHistogram },
      })
    case 'preview.clipping':
      return void command({
        type: 'preferences',
        values: { showClipping: !state.preferences.showClipping },
      })
    case 'preview.cast':
      return void command({ type: 'castView', on: !state.castView })
    case 'inspector.negative':
      ui({ inspector: true })
      return void command({ type: 'negative', action: 'toggle' })
    case 'preview.densitometer':
      if (!state.densitometer) ui({ compare: false, tool: 'none', ...opened() })
      return void command({ type: 'densitometer', action: 'toggle' })
    case 'shell.filmstrip':
      if (s.photoOnly) return showPane('filmstrip')
      return void command({
        type: 'preferences',
        values: { showsFilmstrip: !state.preferences.showsFilmstrip },
      })
    case 'shell.settings':
      return sheet('settings')
    case 'shell.whats-new':
      return void command({ type: 'whatsNew' })
    case 'shell.reveal-log':
      return void command({ type: 'revealLog' })
    case 'shell.guide':
      return ui({ guide: true })
    case 'shell.help':
      return sheet('help')
    case 'shell.about':
      return sheet('about')
    case 'settings.library':
      return reveal(state.libraryFolderURL)
    case 'palette':
      return sheet('palette')
    case 'update.check':
      return simple('checkUpdates')
    case 'protection.recover':
      return sheet('recover')
    case 'contact.all':
      return void command({ type: 'select', mode: 'all' })
    case 'contact.clear':
      return void command({ type: 'select' })
    case 'contact.reveal':
      return reveal(a.url)
    case 'contact.favorite':
      return mark(
        {
          isFavorite: !state.selectedAssetIDs.every((id) => s.assets.get(id)?.isFavorite),
        },
        keyboard,
      )
    case 'contact.trash':
      return simple('trash')
    case 'contact.restore':
      return simple('restore')
    case 'contact.restore-roll':
      return simple('restoreRoll')
    case 'edit.slide':
      return void command({ type: 'treatAsSlide' })
    case 'edit.lock':
      return void command({ type: 'lock' })
    case 'edit.negative':
      return void command({ type: 'treatAsNegative' })
    case 'edit.black-and-white':
      return void command({ type: 'treatAsBlackAndWhite' })
    case 'inspector.develop.auto-balance':
      ui({ compare: false, tool: 'none' })
      return simple('autoBalance')
    case 'inspector.develop.roll-headroom':
      ui({ compare: false, tool: 'none' })
      return simple('rollHeadroom')
    case 'match.show':
      ui({ compare: false, tool: 'none' })
      return void command({ type: 'match', action: 'open' })
    case 'library.empty':
      return studioPrompt(t(name), () => simple('empty'), t('safe'))
    case 'edit.finish':
      if (s.tool === 'crop' && s.perspective && a) {
        return client.invoke('studio.command', { type: 'crop', id: a.id, action: 'perspective', corners: s.perspective })
          .then(() => {
            if (get().perspective === s.perspective) ui({ perspective: undefined, tool: 'none' })
          }).catch(fail)
      }
      if (state.testStrip) return void command({ type: 'testStrip', action: 'finish' })
      if (showsPrinter(s)) return void command({ type: 'printerKeys' })
      if (s.tool === 'none' && !comparing(s) && state.densitometer)
        return void command({ type: 'densitometer', action: 'toggle' })
      return ui(s.tool === 'none' ? { comparison: undefined } : { tool: 'none' })
    case 'inspector.curve.fade':
      if (s.tool === 'fade') return ui({ tool: 'none' })
      ui({ compare: false, tool: 'none', curveTool: undefined })
      return void command({ type: 'fade', action: 'open' })
    case 'canvas.fade-group':
      return void command({ type: 'fade', action: 'group' })
    case 'canvas.fade-apply':
      return void command({ type: 'fade', action: 'apply' })
    case 'canvas.fade-discard':
      return void command({ type: 'fade', action: 'discard' })
    case 'inspector.local.grey-pair':
    case 'inspector.curve.grey-pair':
      if (s.tool === 'greyPair') return ui({ tool: 'none' })
      ui({ compare: false, tool: 'none', curveTool: undefined })
      return void command({ type: 'greyPair', action: 'open' })
    case 'canvas.grey-apply':
      return void command({ type: 'greyPair', action: 'apply' })
    case 'canvas.grey-discard':
      return void command({ type: 'greyPair', action: 'discard' })
    case 'canvas.cancel':
      void command({ type: 'crop', id: a.id, action: 'cancel' })
      return ui({ tool: 'none' })
    case 'workspace.search':
      return void document.querySelector<HTMLInputElement>('[data-feature="workspace.search"]')?.focus()
    case 'library.roll-filter':
      ui({ photoOnly: false, sidebar: true })
      // The sidebar may only just be on its way.
      return void requestAnimationFrame(() => document.querySelector<HTMLInputElement>('[data-feature="library.roll-filter"] input')?.focus())
    case 'library.group-none':
    case 'library.group-year':
    case 'library.group-stock':
      return void command({ type: 'rollList', action: 'group', grouping: name.slice(14) as RollGrouping })
    case 'edit.undo':
      return simple('undo')
    case 'edit.redo':
      return simple('redo')
    case 'edit.convert':
      ui({ compare: false })
      return simple('convert')
    case 'edit.reset':
      ui({ tool: 'none', compare: false })
      return simple('reset')
    case 'edit.batch':
      return void command({ type: 'batch' })
    case 'edit.cancel':
      return simple('cancelBatch')
    case 'archive.now':
      return void command({ type: 'archive', action: 'now' })
    case 'archive.restore':
      return void command({ type: 'archive', action: 'restore' })
    case 'archive.cancel':
      return void command({ type: 'archive', action: 'cancel' })
    case 'library.find-originals':
      return simple('findOriginals')
    case 'shell.cancel-import':
      return simple('cancelImport')
    case 'edit.copy':
      return simple('copy')
    case 'edit.copy-photos':
      return simple('copyPhotos')
    case 'edit.external':
      return simple('externalEdit')
    case 'photo.three-light':
      return void command({ type: 'threeLight', action: 'open' })
    case 'photo.exposure-bracket':
      return void command({ type: 'exposureBracket', action: 'open' })
    case 'photo.stitch':
      return simple('stitch')
    case 'share.cancel':
      return simple('cancelShare')
    case 'edit.paste':
      ui({ compare: false, tool: 'none' })
      return void command({ type: 'paste', groups: state.pasteGroups })
    case 'edit.reuse':
      ui({ compare: false, tool: 'none' })
      return simple('reuse')
    case 'edit.test-strip':
      ui({ compare: false, tool: 'none', comparison: undefined, overlay: false })
      return void command({ type: 'testStrip', action: state.testStrip ? 'finish' : 'open' })
    case 'edit.printer-keys':
      // Behind a tool they are still on.
      ui({ compare: false, tool: 'none' })
      if (s.tool === 'none' || !state.printer) void command({ type: 'printerKeys' })
      return
    case 'edit.selective':
      return sheet('selective')
    case 'export.setup':
      return void command({ type: 'prepareExport' })
    case 'export.previous':
      return void command({ type: 'prepareExport', previous: true })
    case 'export.changed':
      return void command({ type: 'prepareExport', changed: true })
    case 'print.sheet':
      return void command({ type: 'contactSheet', action: 'open' })
    case 'sequence.compose':
      return void command({ type: 'photoPrint', action: 'compose' })
    case 'photoprint.show':
      return void command({ type: 'photoPrint', action: 'open' })
    case 'webalbum.show':
      return void command({ type: 'webAlbum', action: 'open' })
    case 'level.show':
      return void command({ type: 'autoLevel', action: 'open' })
    case 'inspector.frame.level':
      return void command({ type: 'autoLevel', action: 'photo' })
    case 'inspector.frame.fit':
      return void command({ type: 'autoLevel', action: 'fit' })
    case 'canvas.guide':
      return void command({
        type: 'preferences',
        values: { cropGuide: cropGuides[(cropGuides.indexOf(state.cropGuide) + 1) % cropGuides.length] },
      })
    case 'photo.rename':
      return void command({ type: 'renameFiles', action: 'open' })
    case 'photo.show-roll':
      return void command({ type: 'goToRoll' })
    case 'photo.move':
      return void command({ type: 'movePhotos', action: 'open' })
    case 'photo.split-roll':
      return void command({ type: 'movePhotos', action: 'split' })
    case 'yearbook.show':
      return void command({ type: 'yearbook', action: 'open' })
    case 'album.new':
      return void command({ type: 'album', action: 'new' })
    case 'album.create':
    case 'album.collect':
      return void command({ type: 'photoAlbum', action: name === 'album.create' ? 'create' : 'collect', stem: t('studio.photoAlbumName') })
    case 'album.remove':
      return void command({ type: 'photoAlbum', action: 'remove' })
    case 'album.earlier':
    case 'album.later':
    case 'album.first':
    case 'album.last':
      return void command({ type: 'photoAlbum', action: 'arrange', step: steps[name] })
    case 'album.edit':
    case 'album.rename':
    case 'album.delete':
      return albumAction(name, state.selectedAlbumID!)
    case 'record.open':
      return void command({ type: 'frameLog', action: 'open' })
    case 'lightbox.survey':
      return lightbox('survey')
    case 'lightbox.open':
    case 'lightbox.close':
      return lightbox(state.lightbox ? 'close' : 'open')
    case 'lightbox.play':
      return lightbox(state.lightbox?.isPlaying ? 'pause' : 'play')
    case 'lightbox.previous':
      return lightbox('previous')
    case 'lightbox.next':
      return lightbox('next')
    case 'lightbox.backdrop':
      return lightboxSettings({ backdrop: after(lightboxBackdrops, state.lightboxSettings.backdrop) })
    case 'lightbox.details':
      return lightboxSettings({ showsDetails: !state.lightboxSettings.showsDetails })
    case 'lightbox.zoom':
      return lightboxSettings({ loupeScale: after(loupeScales, state.lightboxSettings.loupeScale) })
    case 'second-display.window':
      return void command({ type: 'secondDisplay', action: 'toggle' })
    case 'second-display.photo':
    case 'second-display.comparison':
    case 'second-display.lightbox':
      return void command({ type: 'secondDisplay', action: 'content', content: name.slice(15) as SecondDisplayContent })
    case 'second-display.lock':
      return void command({ type: 'secondDisplay', action: 'lock' })
    case 'consistency.range':
      return void command({ type: 'consistency', action: 'range', rollID: rollInView(get())?.id })
    case 'inspector.develop.own-range':
      return void command({ type: 'consistency', action: 'ownRange' })
    case 'consistency.white-source':
      return void command({ type: 'whiteSource', action: 'open', rollID: rollInView(get())?.id })
    case 'consistency.whites':
      return void command({ type: 'consistency', action: 'whites', rollID: rollInView(get())?.id })
    case 'consistency.groups':
      return void command({ type: 'consistency', action: 'groups' })
    case 'consistency.show':
      return void command({ type: 'consistency', action: state.consistency ? 'close' : 'open' })
    case 'queue.show':
      return sheet('queue')
    case 'recipe.share':
      return void command({ type: 'recipe', action: 'share' })
    case 'recipe.open':
      return void command({ type: 'recipe', action: 'open' })
    case 'preview.hud.rotate-left':
      return simple('rotateLeft')
    case 'preview.hud.rotate-right':
      return simple('rotateRight')
    case 'version.create':
      return simple('virtualCopy')
    case 'preview.hud.flip':
      return simple('flip')
    case 'preview.compare':
      if (state.lightbox) return lightbox('compare')
      endCast()
      if (comparing(s)) return ui({ comparison: { ...s.comparison!, swapped: !s.comparison!.swapped } })
      return ui({ compare: !s.compare, tool: 'none' })
    case 'compare.wipe':
      endCast()
      return toggle('wipe')
    case 'compare.side':
      endCast()
      return toggle('sideBySide')
    case 'snapshot.save':
      return studioPrompt(
        t(name),
        (v) => command({ type: 'snapshot', action: 'save', name: v }),
        t('studio.snapshotText'),
        t('studio.suggestSnapshot', (a.snapshots?.length ?? 0) + 1),
      )
    case 'preview.zoom':
      return ui(state.lightbox?.survey ? { surveyZoom: 'toggle' } : { zoomRequest: { type: 'toggle' } })
    case 'preview.detail':
      return ui(state.lightbox?.survey ? { surveyZoom: 'actual' } : { zoomRequest: { type: 'actual' } })
    case 'preset.save':
      return studioPrompt(
        t(name),
        (v) => command({ type: 'preset', action: 'save', name: v }),
        t('presetHint'),
        '',
      )
    case 'preset.export':
      return void command({ type: 'preset', action: 'export', id: preset?.id })
    case 'preset.import':
      return pick('preset', (_, paths) => command({ type: 'preset', action: 'import', paths }))
    case 'split.import-templates':
      if (state.enabledCommands) return void command({ type: 'template', action: 'import' })
      return pick('template', (_, paths) => command({ type: 'template', action: 'import', paths }))
    case 'split.export-template':
      return void command({ type: 'template', action: 'export', id: state.stripLayout?.templateID })
    case 'preset.rename':
      return studioPrompt(
        t(name),
        (v) =>
          command({
            type: 'preset',
            action: 'rename',
            id: preset?.id,
            name: v,
          }),
        undefined,
        preset?.name,
      )
    case 'preset.update':
    case 'preset.delete':
      return (name === 'preset.update' ? confirmAction : studioPrompt)(
        t(name),
        () =>
          command({
            type: 'preset',
            action: name === 'preset.update' ? 'update' : 'delete',
            id: preset?.id,
          }),
        preset?.name,
      )
    case 'inspector.local.edges': {
      const id = crypto.randomUUID().toUpperCase()
      void command({ type: 'burnEdges', id })
      return ui({ mask: id, maskPart: 0, tool: 'none', tab: 'local', inspector: true, compare: false })
    }
    case 'inspector.local.print-map':
      return void command({ type: 'printMap', action: 'open' })
    case 'inspector.local.add': {
      const items = d.localAdjustments ?? []
      const mask: RadialLocalAdjustment = {
        id: crypto.randomUUID().toUpperCase(),
        name: t('mask', items.length + 1),
        isEnabled: true,
        mask: {
          center: { x: 0.5, y: 0.5 },
          radiusX: 0.24,
          radiusY: 0.32,
          feather: 0.55,
        },
        tone: {
          exposure: 0,
          contrast: 0,
          saturation: 0,
          temperature: 0,
          tint: 0,
          exposureModel: 'linearV1',
        },
      }
      revise('localAdjustments', (all) => [...(all ?? []), mask])
      return ui({
        tool: 'radialMask',
        mask: mask.id,
        maskPart: 0,
        tab: 'local',
        ...opened(),
        compare: false,
      })
    }
    case 'inspector.local.sample':
      return tool('neutralWhiteBalance', 'local')
    case 'inspector.develop.dmin':
      return tool('densityFilmBase', 'develop')
    case 'inspector.develop.dmax':
      return tool('densityMaximum', 'develop')
    case 'inspector.develop.chart':
      return tool('colorChecker', 'develop')
    case 'inspector.frame.manual':
      return tool('aperture', 'frame')
    case 'inspector.frame.auto':
      return void command({ type: 'aperture' })
    case 'inspector.frame.bounds':
      return ui({ overlay: !s.overlay })
    case 'inspector.frame.reanalyze':
      return simple('reanalyze')
    case 'inspector.frame.crop':
      return tool('crop', 'frame')
    case 'inspector.frame.clear':
      return adjust({ crop: undefined })
    case 'inspector.frame.orientation':
      return void command({ type: 'crop', id: a.id, action: 'orientation' })
    case 'inspector.frame.line':
      return tool('straightenLine', 'frame')
    case 'inspector.frame.reset':
      return void command({ type: 'resetGeometry' })
    case 'inspector.frame.split':
      return void command({ type: 'analyzeStrip' })
    case 'heal.brush':
      return tool('healSpots', 'local')
    case 'heal.detect':
    case 'heal.infrared':
      ui({
        tool: 'healSpots',
        tab: 'local',
        ...opened(),
        compare: false,
        spot: undefined,
      })
      return void command({ type: 'detect', sensitivity: s.sensitivity })
    case 'heal.delete':
      if (s.spot && d.healSpots?.some((h) => h.id === s.spot)) void command({ type: 'heal', assetID: a.id, action: 'remove', id: s.spot })
      return
    case 'smaller':
    case 'larger':
      return command({
        type: 'preferences',
        values: { brush: clamp(s.brush * (name === 'larger' ? 1.2 : 1 / 1.2), ranges.brush[0], ranges.brush[1]) },
      })
  }
}
