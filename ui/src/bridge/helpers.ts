import type { FilmStripFrame, NormalizedPoint, HealSpot, FilmAsset, FilmRoll, StudioState } from './generated/studio'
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
function component(text: string) {
  return text
    .replace(/[\\/:*?"<>|\p{Cc}\p{Zl}\p{Zp}]/gu, ' ')
    .replace(/ +/g, ' ')
    .replace(/^[. ]+|[. ]+$/g, '')
    .slice(0, 120)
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
  return (stem || component(fields.name) || 'JNL') + suffix + '.' + (recipe.format === 'jpeg' ? 'jpg' : 'tif')
}
