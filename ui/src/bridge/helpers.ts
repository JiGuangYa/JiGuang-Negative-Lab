import { albumFields, dngEncoding, flatEncoding } from './generated/spec'
import type {
  FilmStripFrame, NormalizedPoint, HealSpot, FilmAsset, FilmRoll, SmartAlbumField, SmartAlbumRule, StudioState,
} from './generated/studio'
export const albumField = (id: SmartAlbumField) => albumFields.find((f) => f.id === id)!
/** Every push that can be written down, from -3 to +5 stops in thirds. */
export const pushes = albumField('push').choices
export const needsValue = (r: Pick<SmartAlbumRule, 'field' | 'comparison'>) =>
  r.field !== 'favorite' && r.comparison !== 'isEmpty' && r.comparison !== 'isFilled'
export function equalFrames(
  count: number,
  vertical = false,
  start = 0.012,
  end = 0.012,
  cross = 0.08,
  gap = 0.012,
): FilmStripFrame[] {
  const size = (1 - start - end - gap * (count - 1)) / count
  return Array.from({ length: count }, (_, i) => {
    const pos = start + (size + gap) * i
    return {
      index: i + 1,
      confidence: 0.94,
      crop: vertical
        ? { x: cross, y: 1 - pos - size, width: 1 - 2 * cross, height: size }
        : { x: pos, y: cross, width: size, height: 1 - 2 * cross },
    }
  })
}
export function spot(points: NormalizedPoint[], radius: number, mode: HealSpot['mode']): HealSpot {
  const { x, y } = points[0]
  return {
    id: crypto.randomUUID().toUpperCase(),
    points,
    radius,
    mode,
    source: { x: x + (x > 0.5 ? -1 : 1) * Math.max(0.055, radius * 2.2), y },
    isSourceManual: false,
    feather: 0.35,
    opacity: 1,
    origin: 'manual',
    isEnabled: true,
  }
}

// Mirrors StudioOptions.appendToken and JNLCore.ExportFilenameTemplate for the
// immediate example in the export sheet. The queue owns the final destination.
export function appendToken(template: string | undefined, key: string) {
  const prefix = template ?? ''
  return prefix + (!prefix || /[-_]$/.test(prefix) ? '' : '-') + '{' + key + '}'
}
// Swift's String.prefix counts extended grapheme clusters, not UTF-16 units.
export function prefix(text: string, limit: number) {
  if (text.length <= limit) return text
  let count = 0
  for (const { index } of new Intl.Segmenter().segment(text)) {
    if (count++ === limit) return text.slice(0, index)
  }
  return text
}
export function component(text: string) {
  const safe = text
    .replace(/[\\/:*?"<>|\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, ' ')
    .replace(/ +/g, ' ')
    .replace(/^[. ]+|[. ]+$/g, '')
  const name = prefix(safe, 120).replace(/[. ]+$/g, '')
  return /^(con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[1-9¹²³]) *(?:\.|$)/i.test(name) ? '_' + name : name
}
/** Where a photo sits on its roll. Its versions share the number. */
export function frameNumber(a: FilmAsset, r: FilmRoll) {
  const families = new Set(r.assets.filter((x) => !x.trashedAt).map((x) => x.copyOf ?? x.id))
  return [...families].indexOf(a.copyOf ?? a.id) + 1
}
/** "+1.7": a file name cannot hold a fraction. */
function push(value?: string) {
  const thirds = value ? pushes.indexOf(value) - pushes.indexOf('0') : 0
  return thirds ? (thirds < 0 ? '-' : '+') + Math.round((Math.abs(thirds) * 10) / 3) / 10 : ''
}
export const canExportMaster = (a?: FilmAsset) => !!a?.isConverted && !a.isSlide && !a.retouchedFrom

export const negativeMaster = (recipe: StudioState['exportRecipe']) => !!recipe.linearDNG || recipe.picture === 'flatMaster'
export function includesDNG(recipe: StudioState['exportRecipe'], { plans, selected }: StudioState['exportPlans']) {
  return !!recipe.linearDNG || plans.some((p) => selected.includes(p.id) && p.recipe.linearDNG)
}

/** The sheet keeps the finished settings while showing the fixed master encoding. */
export function outputRecipe(draft: StudioState['exportRecipe']): StudioState['exportRecipe'] {
  if (!negativeMaster(draft)) return draft
  const encoding = draft.linearDNG ? { ...dngEncoding, picture: undefined } : flatEncoding
  return { ...draft, ...encoding, grayscale: undefined, sharpening: undefined, frame: undefined }
}
export function filename(
  a: FilmAsset,
  r: FilmRoll,
  seq: number,
  recipe: StudioState['exportRecipe'],
  date = new Date(),
) {
  const fields: Record<string, string> = {
    name: a.filename.replace(/\.[^.]+$/, ''),
    roll: r.name,
    stock: r.filmStock,
    camera: r.filmCamera ?? '',
    iso: r.ratedISO == null ? '' : 'ISO' + r.ratedISO,
    frame: a.record?.number ?? String(frameNumber(a, r)),
    shot: a.record?.exposedAt?.slice(0, 10).replaceAll('-', '') ?? '',
    sleeve: r.processing?.sleeve ?? '',
    developer: r.processing?.developer ?? '',
    push: push(r.processing?.push),
    seq: String(seq).padStart(3, '0'),
    rating: String(a.rating),
    date:
      date.getFullYear() +
      String(date.getMonth() + 1).padStart(2, '0') +
      String(date.getDate()).padStart(2, '0'),
  }
  const suffix = recipe.filenameSuffix
    .trim()
    .replace(/[^\p{L}\p{N}\p{M}_ -]/gu, '')
    .slice(0, 48)
  const template = recipe.filenameTemplate?.trim().slice(0, 160) || '{name}'
  const stem = component(
    template.replace(/\{([^}]*)\}/g, (token, k) => (Object.hasOwn(fields, k) ? component(fields[k]) : token)),
  )
  return (stem || component(fields.name) || 'JNL') + suffix + '.' + (recipe.linearDNG ? 'dng' : recipe.format === 'jpeg' ? 'jpg' : recipe.format === 'avif' ? 'avif' : 'tif')
}
/** Size of the largest upright picture of the same shape within one that was
 * turned, as `StraightenGeometry.cropScale` has it. */
export function cropScale(aspect: number, degrees: number) {
  const angle = (degrees * Math.PI) / 180,
    cos = Math.abs(Math.cos(angle)),
    sin = Math.abs(Math.sin(angle))
  return Math.min(1, 1 / (cos + sin / aspect), 1 / (aspect * sin + cos))
}
/** A turn as it is read out. */
export const degrees = (value: number) => {
  const tenths = Math.round(Math.abs(value) * 10)
  return (tenths ? (value < 0 ? '−' : '+') : '') + (tenths / 10).toFixed(1) + '°'
}
