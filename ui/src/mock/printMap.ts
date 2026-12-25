import type { FilmAsset, FilmRoll, PrintMapLineState, RadialLocalAdjustment } from '../bridge/generated/studio'
import { studioText, t } from '../i18n'

// JNLCore's PrintMap for the browser: the same page, drawn on a canvas.
type Row = { mask?: RadialLocalAdjustment; sixths: number; label: string; cells: string[]; isByHand: boolean }
export interface MapPage {
  title: string
  details: string[]
  heading: string
  base: string
  columns: string[]
  rows: Row[]
}

const phrase = (key: string, ...values: string[]) => [{ key: 'printmap.' + key, arguments: values }]
const stops = (sixths: number) => {
  const n = Math.abs(sixths), whole = Math.floor(n / 6), part = ['', '⅙', '⅓', '½', '⅔', '⅚'][n % 6]
  return (sixths > 0 ? '+' : '−') + [whole || '', part].filter(Boolean).join(' ')
}
const areas = (a: FilmAsset) =>
  (a.adjustments.localAdjustments ?? []).flatMap((mask) => {
    const amount = mask.amount ?? 1,
      sixths = Math.round(-mask.tone.exposure * amount * 6) || 0,
      contrast = mask.tone.contrast * amount
    return mask.isEnabled && (sixths || Math.abs(contrast) >= 0.005)
      ? [{ mask, sixths, contrast, isByHand: !mask.components?.some((c) => c.kind === 'luminance' || c.kind === 'color') }]
      : []
  })
export function mapLines(a: FilmAsset, base: number): PrintMapLineState[] {
  return areas(a).map(({ sixths, isByHand }) => {
    const many = Math.abs(sixths) > 6 ? 's' : '',
      seconds = Math.abs(base * (2 ** (sixths / 6) - 1)).toFixed(1)
    return {
      action: sixths > 0 ? phrase('burn' + many, stops(sixths)) : sixths < 0 ? phrase('dodge' + many, stops(sixths)) : phrase('unchanged'),
      time: !isByHand ? phrase('impossible') : sixths ? phrase(sixths > 0 ? 'longer' : 'shorter', seconds) : [{ key: 'studio.literal', arguments: ['—'] }],
    }
  })
}
export function mapText(a: FilmAsset, r: FilmRoll, base: number): MapPage {
  const lines = mapLines(a, base), join = (values: (string | undefined)[]) => values.filter(Boolean).join('   ·   ')
  return {
    title: a.filename.replace(/\.[^.]+$/, ''),
    details: [join([r.filmStock, r.name]), join([r.processing?.developer, r.processing?.time, r.processing?.temperature])].filter(Boolean),
    heading: t('printmap.start'),
    base: t('printmap.base', base),
    columns: ['area', 'change', 'time', 'softness', 'contrast'].map((k) => t('printmap.' + k)),
    rows: areas(a).map(({ mask, sixths, contrast, isByHand }, i) => {
      const action = studioText(lines[i].action), percent = (contrast > 0 ? '+' : '') + Math.round(contrast * 100),
        first = mask.components?.[0]
      return {
        mask: isByHand ? mask : undefined, sixths, isByHand, label: sixths ? action : percent,
        cells: [mask.name, action, sixths || !isByHand ? studioText(lines[i].time) : '—',
          first?.kind === 'linear' ? t('printmap.gradient') : Math.round((first?.shape ?? mask.mask).feather * 100) + '%',
          contrast ? percent : '—'],
      }
    }),
  }
}
/** As LibraryStore.burnEdges, for a photo that is not turned. */
export function edges(a: FilmAsset, id: string): RadialLocalAdjustment {
  const f = a.filmAnalysis?.aperture ?? { x: 0, y: 0, width: 1, height: 1 },
    c = a.adjustments.crop?.rect ?? { x: 0, y: 0, width: 1, height: 1 },
    width = f.width * c.width, height = f.height * c.height
  return {
    id, name: t('command.burnEdges'), isEnabled: true, inverted: true,
    mask: {
      center: { x: f.x + (c.x + c.width / 2) * f.width, y: f.y + (1 - c.y - c.height / 2) * f.height },
      radiusX: Math.min(1, width * Math.SQRT1_2), radiusY: Math.min(1, height * Math.SQRT1_2), feather: 0.7,
    },
    tone: { exposure: -0.3, contrast: 0, saturation: 0, temperature: 0, tint: 0, exposureModel: 'linearV1' },
  }
}

type Weight = (u: number, v: number) => number
export function printMap(image: ImageData, page: MapPage, weightOf: (m: RadialLocalAdjustment) => Weight) {
  const unit = 5, canvas = new OffscreenCanvas(210 * unit, 297 * unit), ctx = canvas.getContext('2d')!
  ctx.scale(unit, unit)
  ctx.fillStyle = '#fff'
  ctx.fillRect(0, 0, 210, 297)
  const text = (value: string, x: number, y: number, size: number, color: string, bold = false, width = 186, align: CanvasTextAlign = 'left') => {
    ctx.font = `${bold ? 600 : 400} ${size}px 'Segoe UI Variable', 'Segoe UI', system-ui, sans-serif`
    ctx.textAlign = align
    ctx.fillStyle = color
    ctx.fillText(value, x, y, width)
  }
  const badge = (n: number, x: number, y: number) => {
    ctx.fillStyle = '#1a1a1a'
    ctx.beginPath()
    ctx.arc(x, y, 2.5, 0, 7)
    ctx.fill()
    text(String(n), x, y + 1.2, 3.4, '#fff', true, 5, 'center')
  }
  let y = 17
  text(page.title, 12, y, 6, '#1a1a1a', true)
  y += 2
  for (const line of page.details) text(line, 12, (y += 5), 3.3, '#6b6b6b')
  y += 5
  const fit = Math.min(186 / image.width, 150 / image.height), w = image.width * fit, h = image.height * fit, left = 105 - w / 2
  const pale = new ImageData(image.width, image.height)
  for (let i = 0; i < image.data.length; i += 4) {
    const l = 148 + 0.4 * (0.2126 * image.data[i] + 0.7152 * image.data[i + 1] + 0.0722 * image.data[i + 2])
    pale.data.set([l, l, l, 255], i)
  }
  const photo = new OffscreenCanvas(image.width, image.height)
  photo.getContext('2d')!.putImageData(pale, 0, 0)
  ctx.drawImage(photo, left, y, w, h)
  const taken: [number, number][] = []
  page.rows.forEach(({ mask, sixths }, index) => {
    if (!mask) return
    const weight = weightOf(mask), columns = Math.round(w * unit), rows = Math.round(h * unit),
      layer = new ImageData(columns, rows),
      inside = (i: number, j: number) => weight((i + 0.5) / columns, (j + 0.5) / rows) >= 0.5,
      lean = index % 2 ? -1 : 1
    for (let j = 0; j < rows; j++)
      for (let i = 0; i < columns; i++) {
        const here = inside(i, j), place = (((i + lean * j) / Math.SQRT2 / unit / 2.6) % 1 + 1) % 1
        const line = [1, 2].some((d) => inside(i + d, j) !== here || inside(i, j + d) !== here),
          hatch = here && sixths > 0 && place < 0.11
        if (line || hatch) layer.data.set(line ? [26, 26, 26, 255] : [107, 107, 107, 255], (j * columns + i) * 4)
      }
    const sheet = new OffscreenCanvas(columns, rows)
    sheet.getContext('2d')!.putImageData(layer, 0, 0)
    ctx.drawImage(sheet, left, y, w, h)
  })
  page.rows.forEach(({ mask, label }, index) => {
    if (!mask) return
    const weight = weightOf(mask)
    let best: [number, number, number] | undefined
    for (let j = 1; j < 24; j++)
      for (let i = 1; i < 36; i++) {
        const u = i / 36, v = j / 24
        let depth = 0
        while (depth < 6 && [0, 1, 2, 3, 4, 5, 6, 7].every((k) => {
          const a = u + (Math.cos((k * Math.PI) / 4) * depth) / 36, b = v + (Math.sin((k * Math.PI) / 4) * depth) / 24
          return a >= 0 && a <= 1 && b >= 0 && b <= 1 && weight(a, b) >= 0.5
        })) depth++
        const score = depth - (taken.some(([a, b]) => Math.abs(a - u) < 0.2 && Math.abs(b - v) < 0.1) ? 20 : 0)
        if (depth && (!best || score > best[0])) best = [score, u, v]
      }
    if (!best) return
    taken.push([best[1], best[2]])
    ctx.font = "600 3.6px 'Segoe UI Variable', 'Segoe UI', system-ui, sans-serif"
    const width = 8.6 + ctx.measureText(label).width,
      x = left + Math.min(Math.max(0.5, best[1] * w - width / 2), w - width - 0.5),
      at = y + Math.min(Math.max(3.5, best[2] * h), h - 3.5)
    ctx.fillStyle = '#fff'
    ctx.strokeStyle = '#1a1a1a'
    ctx.lineWidth = 0.25
    ctx.beginPath()
    ctx.roundRect(x, at - 3, width, 6, 3)
    ctx.fill()
    ctx.stroke()
    badge(index + 1, x + 3, at)
    text(label, x + 6, at + 1.25, 3.6, '#1a1a1a', true)
  })
  y += h + 9
  text(page.heading, 12, y, 4.2, '#1a1a1a', true, 110)
  text(page.base, 198, y, 3.6, '#1a1a1a', false, 70, 'right')
  const places = [21, 70, 110, 144, 172], widths = [47, 38, 32, 26, 26]
  y += 7
  page.columns.forEach((v, i) => text(v, places[i], y, 3, '#6b6b6b', false, widths[i]))
  page.rows.forEach(({ cells, isByHand }, index) => {
    ctx.fillStyle = '#ccc'
    ctx.fillRect(12, y + 2.4, 186, 0.2)
    y += 7.6
    badge(index + 1, 14.6, y - 1.2)
    cells.slice(0, isByHand ? 5 : 3).forEach((v, i) => text(v, places[i], y, 3.5, '#1a1a1a', i === 1, isByHand ? widths[i] : i === 2 ? 88 : widths[i]))
  })
  return ctx.getImageData(0, 0, canvas.width, canvas.height)
}
