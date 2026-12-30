import { sequenceLayout } from './frameSequence'
import { sequenceBounds, sequencePapers } from '../bridge/generated/spec'
import type {
  FrameSequenceSettings, ExportProofCrop, ExportRecipe, RadialLocalAdjustment, ContactSheetAnnotation, ContactSheetRecipe, ExportFrame, FilmAsset, HealSpot, MonochromeSettings, NormalizedPoint, NormalizedRect, PhotoPrintSettings, PixelRequest,
} from '../bridge/generated/studio'
import { curveValues } from '../bridge/curve'
import { around, flipY } from '../bridge/picture'
import { pictureOf } from './geometry'
import { developed, shownValue } from '../film'
import { contactGrid, contactPage, frame, full, paperGrades } from '../bridge/generated/spec'
import { printMap, type MapPage } from './printMap'
type Work = {
  request: PixelRequest
  proof?: { recipe: ExportRecipe; crop: ExportProofCrop }
  key: string
  index: number
  asset: FilmAsset
  mono: boolean
  flat: boolean
  look: number
  tilt: number
  revision?: string
  softProof?: { enabled: boolean; intent: 0 | 1 | 2 | 3; gamutWarning: boolean; available: boolean }
  caption?: (string | false | undefined)[]
  card?: { name: string; film: string; note: string; hint: string; link: string; rows: [string, string][] }
  map?: MapPage
  sequence?: { settings: FrameSequenceSettings; cells: Omit<Work, 'request' | 'key'>[] }
  contact?: {
    recipe: ContactSheetRecipe
    cells: (Omit<Work, 'request' | 'key'> & { texts: Record<ContactSheetAnnotation, string>; missing: boolean })[]
    title: string
    details: string
    page: string
  }
}
const pending = new Map<string, Work>()
let running = false
// Yield between frames so cancellation and selection changes can overtake thumbnails.
self.onmessage = ({ data }) => {
  if (data.cancel) pending.delete(data.cancel)
  else pending.set(data.key, data)
  if (!running) {
    running = true
    setTimeout(drain, 0)
  }
}
async function drain() {
  const jobs = [...pending.values()]
  const job = jobs.find((j) => !j.request.purpose.startsWith('thumb')) ?? jobs[0]
  if (!job) {
    running = false
    return
  }
  pending.delete(job.key)
  try {
    if (job.sequence) await Promise.all(job.sequence.cells.map((cell) => prepare(cell.index)))
    else if (job.contact) await Promise.all(job.contact.cells.map((cell) => prepare(cell.index)))
    else await prepare(job.index)
    const { width, height, data } = job.proof
      ? await demoJPEG(job, job.proof)
      : job.sequence
      ? combined(job, job.sequence)
      : job.contact
      ? contactSheet(job, job.contact)
      : job.request.frame
        ? framed(render(job), job.request.frame, job.caption!)
        : job.request.photoPrint
          ? printed(render(job), job.request.photoPrint, job.request.maxDimension)
        : job.map
          ? mapPage(job, job.map)
        : job.card
          ? recipeCard(render({ ...job, request: { ...job.request, purpose: 'thumb' } }), job.card)
          : render(job)
    const { purpose, revision } = job.request
    const header = {
      v: 1,
      kind: 'pixels',
      width,
      height,
      rowBytes: width * 4,
      bufferId: job.key,
      format: 'rgba8',
      colorSpace: 'srgb',
      purpose,
      revision,
    }
    self.postMessage({ header, buffer: data.buffer }, { transfer: [data.buffer] })
  } catch (error) {
    self.postMessage({ id: job.key, error: String(error) })
  } finally {
    setTimeout(drain, 0)
  }
}
// Browser demo only. Compress a small mock fixture and reopen it at 1:1.
async function demoJPEG(job: Work, { recipe, crop }: NonNullable<Work['proof']>) {
  const { fullWidth, fullHeight, left, top, width, height } = crop
  const source = render({ ...job, request: { ...job.request, maxDimension: fullWidth } })
  const canvas = new OffscreenCanvas(fullWidth, fullHeight), c = canvas.getContext('2d')!
  const fixture = await createImageBitmap(source)
  c.drawImage(fixture, 0, 0, fullWidth, fullHeight)
  fixture.close()
  if (recipe.sharpening) {
    const detail = c.getImageData(0, 0, fullWidth, fullHeight)
    const pixels = detail.data, original = pixels.slice()
    const strength = { low: 0.3, standard: 0.6, high: 1 }[recipe.sharpening.strength]
    for (let i = 4; i < pixels.length - 4; i++) {
      pixels[i] += strength * (original[i] - (original[i - 4] + original[i + 4]) / 2)
    }
    c.putImageData(detail, 0, 0)
  }
  const jpeg = await canvas.convertToBlob({ type: 'image/jpeg', quality: recipe.jpegQuality })
  const decoded = await createImageBitmap(jpeg)
  c.drawImage(decoded, 0, 0)
  decoded.close()
  return c.getImageData(left, top, width, height)
}

type Context = OffscreenCanvasRenderingContext2D
// Resolve against the page's virtual host even in the hashed worker bundle.
// Decode once per scene, off the UI thread. Keep the transparent failures in
// the normal preview error path so missing packaged assets are diagnosable.
const exposures = new Map<number, ImageBitmap>()
async function prepare(index: number) {
  if (index === 8 || index === 9 || exposures.has(index)) return
  if (index === 7) {
    await Promise.all([1, 2, 3, 4, 5, 12].map(prepare))
    return
  }
  const response = await fetch('/scans/' + index + '.webp')
  if (!response.ok) throw Error(response.url + ' (' + response.status + ')')
  exposures.set(index, await createImageBitmap(await response.blob()))
}
function landscape(c: Context, index: number, strip: boolean) {
  const bitmap = exposures.get(index)!
  // The mock aperture dimensions differ from the raw file aspect. Cover
  // the mask without stretching mountains, wheels or faces.
  const aspect = ((strip ? 1.2 : 1.5) * frame.width) / frame.height
  const w = Math.min(bitmap.width, bitmap.height * aspect)
  const h = w / aspect
  c.drawImage(bitmap, (bitmap.width - w) / 2, (bitmap.height - h) / 2, w, h, 0, 0, 1500, 900)
  if (index === 6) {
    const colors =
      '754f44 c79580 6380a0 586d42 8b81ae 66bba9 d77d2c 5059a4 c25562 603c6c 9eb547 e7a538 303c91 479449 b22c39 f1d127 b05291 0086a9 f3f3f2 c8c8c8 a0a0a0 797979 555555 343434'.split(
        ' ',
      )
    c.fillStyle = '#171717'
    c.fillRect(196, 69, 1108, 762)
    colors.forEach((color, i) => {
      c.fillStyle = '#' + color
      c.fillRect(235 + (i % 6) * 174, 112 + Math.floor(i / 6) * 172, 156, 156)
    })
  }
}
const cache = new Map<string, ImageData>()
function source(job: Work) {
  const wide = job.index === 7,
    ratio = wide ? 7.2 : 1.5,
    width = Math.min(job.request.maxDimension, job.request.region ? 5400 : 3600),
    height = Math.round(width / ratio)
  const key = job.index + '/' + width + '/' + job.tilt
  const prior = cache.get(key)
  if (prior) return prior
  const canvas = new OffscreenCanvas(width, height),
    c = canvas.getContext('2d', { willReadFrequently: true })!
  c.fillStyle = '#1e1210'
  c.fillRect(0, 0, width, height)
  // Film that lies askew on the light table.
  c.translate(width / 2, height / 2)
  c.rotate((job.tilt * Math.PI) / 180)
  c.translate(-width / 2, -height / 2)
  const n = wide ? 6 : 1
  for (let i = 0; i < n; i++) {
    c.save()
    c.translate((i * width) / n, 0)
    c.scale(width / n / 1600, height / 1150)
    c.fillStyle = '#e7decf'
    for (let x = 70; x < 1550; x += 180)
      for (const y of [28, 1048]) {
        c.beginPath()
        c.roundRect(x, y, 66, 74, 10)
        c.fill()
      }
    c.fillStyle = '#dc9b52'
    c.font = 'bold 22px monospace'
    c.fillText('J N L    3 5', 325, 124)
    c.fillText(String(i + job.index).padStart(2, '0') + ' ▸', 1160, 1041)
    c.translate(56, 132)
    c.scale(0.992, 0.984)
    c.beginPath()
    c.rect(0, 0, 1500, 900)
    c.clip()
    if (job.index === 9 || job.index === 8) {
      c.fillStyle = '#fff7e7'
      c.fillRect(0, 0, 1500, 900)
    } else landscape(c, wide ? (i === 5 ? 12 : i + 1) : job.index, wide)
    c.restore()
  }
  const image = c.getImageData(0, 0, width, height)
  // Store simulated orange negatives, including quantized film grain.
  let seed = 37
  for (let i = 0; i < image.data.length; i += 4) {
    seed = (Math.imul(16807, seed) + 11) >>> 0
    const grain = (seed / 4294967296 - 0.5) * 13
    for (let k = 0; k < 3; k++)
      image.data[i + k] = [249, 180, 123][k] - (image.data[i + k] + grain) * [0.85, 0.62, 0.42][k]
  }
  if (cache.size >= 24 || width > 512)
    for (const [k, v] of cache) if (v.width > 512 || cache.size >= 24) cache.delete(k)
  cache.set(key, image)
  return image
}
// The mock sees a synthetic positive, in the coordinates of its scan.
function maskWeight(entry: RadialLocalAdjustment, x: number, y: number, aspect: number, r: number, g: number, b: number) {
  const smooth = (n: number) => {
    const t = Math.min(1, Math.max(0, n))
    return t * t * (3 - 2 * t)
  }
  const radial = (m: RadialLocalAdjustment['mask']) =>
    smooth((1 - Math.hypot((x - m.center.x) / m.radiusX, (y - m.center.y) / m.radiusY)) / Math.max(1e-6, m.feather))
  let result = entry.components?.length ? 0 : radial(entry.mask)
  for (const { kind, shape, end, subtract, sample, tolerance } of entry.components ?? []) {
    const a = shape.center
    let value: number
    if (kind === 'linear') {
      const dx = (end.x - a.x) * aspect, dy = end.y - a.y
      value = Math.max(0, Math.min(1, 1 - ((x - a.x) * aspect * dx + (y - a.y) * dy) / Math.max(1e-10, dx * dx + dy * dy)))
    } else if (kind === 'radial') value = radial(shape)
    else {
      const dr = r / 255 - sample.red, dg = g / 255 - sample.green, db = b / 255 - sample.blue
      const distance = kind === 'color' ? Math.hypot(dr, dg, db) / Math.sqrt(3) : Math.abs(0.2126 * dr + 0.7152 * dg + 0.0722 * db)
      value = smooth(1 - distance / tolerance)
    }
    result = subtract ? result * (1 - value) : Math.max(result, value)
  }
  return (entry.inverted ? 1 - result : result) * (entry.amount ?? 1)
}
function mapPage(job: Work, page: MapPage) {
  const a = { ...job.asset, adjustments: { ...job.asset.adjustments, preserveSprockets: false } },
    image = render({ ...job, asset: a, request: { ...job.request, purpose: 'thumb', maxDimension: 1200 } }),
    img = source(job),
    clip = a.sourceCrop ?? full,
    scan = { width: img.width * clip.width, height: img.height * clip.height },
    to = pictureOf(a, scan, 'finished', true).inverse
  return printMap(image, page, (m) => (u, v) => {
    const w = to[6] * u + to[7] * v + to[8]
    return maskWeight({ ...m, amount: 1 }, (to[0] * u + to[1] * v + to[2]) / w, (to[3] * u + to[4] * v + to[5]) / w, scan.width / scan.height, 0, 0, 0)
  })
}
function render(job: Work) {
  const { asset: a, request, mono, flat } = job,
    d = { ...a.adjustments },
    look = d.pausedSections?.includes('lut') ? -1 : job.look
  for (const group of d.pausedSections ?? []) {
    if (group === 'tone') Object.assign(d, { highlightRollOff: 0, shadowRollOff: 0, exposure: 0, contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0, gamma: 1, saturation: 0 })
    if (group === 'whiteBalance') Object.assign(d, { temperature: 0, tint: 0, neutralWhiteBalance: undefined })
    if (group === 'curve') d.toneCurve = undefined
    if (group === 'mixer') d.colorMixer = undefined
    if (group === 'grading') d.colorGrading = undefined
    if (group === 'monochrome') d.monochrome = undefined
    if (group === 'local') d.localAdjustments = undefined
    if (group === 'dust') d.healSpots = undefined
  }
  const img = source(job),
    clip = a.sourceCrop ?? full,
    scan = { width: img.width * clip.width, height: img.height * clip.height },
    region = flipY(request.region ?? full),
    whole = request.editing === 'aperture' || (request.original && !!request.editing),
    plain = request.original && !request.editing
  // As StudioBridge.pixels: the scan as it is, or what the tool in hand shows.
  const shown = plain
    ? { ...scan, inverse: [1, 0, 0, 0, -1, 1, 0, 0, 1], frame: [] }
    : pictureOf(a, scan, whole ? 'whole' : request.editing === 'crop' ? 'crop' : 'finished', a.isConverted || !!request.reference)
  const width = Math.max(1, Math.round(shown.width * region.width)),
    height = Math.max(1, Math.round(shown.height * region.height)),
    out = new ImageData(width, height),
    dst = out.data,
    to = shown.inverse
  const edge = plain ? full : around(shown.frame),
    kept = d.preserveSprockets && request.editing !== 'crop' && d.crop?.rect
  const cut = kept && {
    left: edge.x + kept.x * edge.width, right: edge.x + (kept.x + kept.width) * edge.width,
    top: edge.y + kept.y * edge.height, bottom: edge.y + (kept.y + kept.height) * edge.height,
  }
  const legacy = d.negativeConversionMethod === 'adaptiveLegacy'
  const revision = job.revision
  const wb = d.neutralWhiteBalance?.sourceFlatFieldRevision === revision ? d.neutralWhiteBalance : undefined,
    cal = d.densityCalibration
  const base = cal?.filmBase?.sourceFlatFieldRevision === revision ? cal?.filmBase : undefined
  const maximum = cal?.maximumDensity?.sourceFlatFieldRevision === revision ? cal?.maximumDensity : undefined
  const ev = Math.pow(2, d.exposure * 0.55) * (legacy ? 0.91 : 1) / Math.sqrt(cal?.channelSlope ? 1 : (cal?.whiteHeadroom ?? 1))
  const grade = d.colorGrading
  const tones = [grade?.shadows, grade?.midtones, grade?.highlights].map((g) =>
    [0, 120, 240].map((h) => (g ? Math.cos(((g.hueDegrees - h) * Math.PI) / 180) * g.amount * 80 : 0)),
  )
  const all = d.localAdjustments ?? []
  const selected = all.find((m) => m.id === request.maskID)
  const masks = (selected ? all.slice(0, all.indexOf(selected)) : all).filter((m) => m.isEnabled)
  const negative = !a.isSlide && (request.original || !a.isConverted)
  const p = negative ? img.data : healed(img, d.healSpots ?? [], clip)
  const print = darkroomPrint(d.monochrome)
  const inputs = Array.from({ length: 256 }, (_, i) => i / 255),
    curve = d.toneCurve
  const graded = print ? paperCurve(d.monochrome!, inputs) : inputs
  const curves = curve || graded !== inputs
    ? (['red', 'green', 'blue'] as const).map((k) =>
        Float64Array.from(curve ? curveValues(curve.master, print ? graded : curveValues(curve[k], inputs)) : graded, (v) => v * 255),
      )
    : undefined
  const bend = (table: Float64Array, v: number) => table[Math.round(Math.min(255, Math.max(0, v)))]
  for (let j = 0, k = 0; j < height; j++)
    for (let i = 0; i < width; i++, k += 4) {
      const u = region.x + ((i + 0.5) / width) * region.width,
        v = region.y + ((j + 0.5) / height) * region.height,
        w = to[6] * u + to[7] * v + to[8],
        x = (to[0] * u + to[1] * v + to[2]) / w,
        y = (to[3] * u + to[4] * v + to[5]) / w
      // Beside the scan.
      if (x < 0 || x > 1 || y < 0 || y > 1) continue
      const offset =
        (Math.min(img.height - 1, Math.floor((1 - clip.y - y * clip.height) * img.height)) * img.width +
          Math.min(img.width - 1, Math.floor((clip.x + x * clip.width) * img.width))) *
        4
      dst[k + 3] = 255
      if (negative) {
        if (mono) dst[k] = dst[k + 1] = dst[k + 2] = p[offset]
        else {
          dst[k] = p[offset]
          dst[k + 1] = p[offset + 1]
          dst[k + 2] = p[offset + 2]
        }
        continue
      }
      let r = (249 - p[offset]) / 0.85,
        g = (180 - p[offset + 1]) / 0.62,
        b = (123 - p[offset + 2]) / 0.42
      if (a.isSlide && request.original) {
        dst[k] = r
        dst[k + 1] = g
        dst[k + 2] = b
        continue
      }
      const outside = u < edge.x || u > edge.x + edge.width || v < edge.y || v > edge.y + edge.height
      if (selected && request.purpose === 'maskCoverage') {
        dst[k] = dst[k + 1] = dst[k + 2] = outside ? 0 : 255 * maskWeight(selected, x, y, scan.width / scan.height, r, g, b)
        continue
      }
      if (cut && !whole && !outside && (u < cut.left || u > cut.right || v < cut.top || v > cut.bottom)) {
        const tone = { warmWhite: [255, 244, 223, 255], charcoal: [25, 25, 27, 255], transparent: [0, 0, 0, 0] }[d.borderTone]
        for (let n = 0; n < 4; n++) dst[k + n] = tone[n]
        continue
      }
      if (!whole && !a.sourceCrop && job.index !== 7 && outside) {
        if (r > 215 && g > 214 && d.borderTone !== 'warmWhite') {
          r = g = b = 32
          if (d.borderTone === 'transparent') dst[k + 3] = 0
        }
        dst[k] = r
        dst[k + 1] = g
        dst[k + 2] = b
        continue
      }
      const l = (r * 0.25 + g * 0.6 + b * 0.15) / 255
      let temp = shownValue('temperature', d.temperature) * 0.019,
        tint = shownValue('tint', d.tint) * 0.34,
        sat = d.saturation,
        contrast = d.contrast,
        gain = ev
      if (flat) gain *= 1 + ((x - 0.5) ** 2 + (y - 0.5) ** 2) * 0.55
      for (const item of masks) {
        const v = item.tone
        const f = maskWeight(item, x, y, scan.width / scan.height, r, g, b)
        gain *= 2 ** (v.exposure * f * 0.55)
        contrast += v.contrast * f
        sat += v.saturation * f
        temp += v.temperature * 50 * f
        tint += v.tint * 40 * f
      }
      const level =
        (contrast * (l - 0.5) +
          d.highlights * l * l * 0.34 +
          d.shadows * (1 - l) ** 2 * 0.31 +
          d.blacks * (1 - l) * 0.55 +
          d.whites * l * 0.55) *
        255
      const tone = tones[l < 0.34 ? 0 : l < 0.65 ? 1 : 2],
        protect = 1 - (r > g && g > b ? (d.skinProtection ?? 0) : 0)
      const lut = look < 0 ? 0 : ((look % 3) - 1) * 23 + 7
      const bias = base ? (base.linearRGB.red - 0.5) * 55 : 0
      gain *= 1 + (maximum?.linearRGB.red ?? 0) * 5
      sat += (cal?.crosstalkStrength ?? 0) * 0.22
      r = (r + (r - l * 255) * sat) * gain + level + temp + bias + protect * (tone[0] + lut)
      g = (g + (g - l * 255) * sat) * gain + level - tint + protect * tone[1]
      b = (b + (b - l * 255) * sat) * gain + level - temp + protect * (tone[2] - lut)
      if (d.shadowRollOff || d.highlightRollOff) {
        const toe = (d.shadowRollOff ?? 0) * 102, shoulder = (d.highlightRollOff ?? 0) * 102
        const roll = (x: number) => toe && x < toe ? toe / (2 - x / toe)
          : shoulder && x > 255 - shoulder ? 255 - shoulder / (2 - (255 - x) / shoulder) : x
        r = roll(r)
        g = roll(g)
        b = roll(b)
      }
      if (wb) {
        r *= 1 + (wb.gains.red - 1) * wb.strength
        b *= 1 + (wb.gains.blue - 1) * wb.strength
      }
      if (d.colorMixer?.length) {
        const h = (Math.atan2(1.732 * (g - b), 2 * r - g - b) * 180 / Math.PI + 360) % 360
        const band = d.colorMixer[[15, 45, 85, 150, 205, 255, 305, 340, 361].findIndex((end) => h < end) % 8]
        if (band) {
          const light = (r + g + b) / 3, lift = Math.min(1, (Math.max(r, g, b) - Math.min(r, g, b)) / 32) * band.luminance * 48
          const mix = (v: number, x: number, y: number) => v + (v - light) * band.saturation + (x - y) * band.hue * 0.3 + lift
          ;[r, g, b] = [mix(r, b, g), mix(g, r, b), mix(b, g, r)]
        }
      }
      if (mono || sat <= -1) r = g = b = 0.26 * r + 0.62 * g + 0.12 * b
      if (print) r = g = b = print.weights[0] * r + print.weights[1] * g + print.weights[2] * b
      if (curves) {
        r = bend(curves[0], r)
        g = bend(curves[1], g)
        b = bend(curves[2], b)
      }
      if (print) {
        const y = r,
          v = Math.min(1, Math.max(0, y / 255)),
          tone = v * (1 - v) * 4 * print.strength * 255
        r = (y + tone * print.tint[0]) * print.paper[0]
        g = (y + tone * print.tint[1]) * print.paper[1]
        b = (y + tone * print.tint[2]) * print.paper[2]
      }
      dst[k] = r
      dst[k + 1] = g
      dst[k + 2] = b
    }
  if ((d.chromaNoiseReduction ?? 0) > 0) {
    const source = dst.slice(), amount = Math.min(1, Math.max(0, d.chromaNoiseReduction ?? 0)) * 0.72
    const luma = (offset: number) => 0.2126 * source[offset] + 0.7152 * source[offset + 1] + 0.0722 * source[offset + 2]
    for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
      const at = (Math.max(0, Math.min(width - 1, x)) + Math.max(0, Math.min(height - 1, y)) * width) * 4
      const centerLuma = luma(at)
      const centerChroma = [source[at] - centerLuma, source[at + 1] - centerLuma, source[at + 2] - centerLuma]
      const weighted = [[x - 1, y], [x + 1, y], [x, y - 1], [x, y + 1]].map(([nx, ny]) => {
        const i = (Math.max(0, Math.min(width - 1, nx)) + Math.max(0, Math.min(height - 1, ny)) * width) * 4
        const value = luma(i), chroma = [source[i] - value, source[i + 1] - value, source[i + 2] - value]
        const edge = Math.max(Math.abs(value - centerLuma), ...chroma.map((v, j) => Math.abs(v - centerChroma[j])))
        return { chroma, weight: Math.max(0, 1 - edge / 0.12) }
      })
      const weightSum = weighted.reduce((sum, value) => sum + value.weight, 0)
      const average = weightSum > 0
        ? weighted.reduce((sum, value) => sum.map((v, i) => v + value.chroma[i] * value.weight), [0, 0, 0]).map((v) => v / weightSum)
        : centerChroma
      dst[at] = centerLuma + centerChroma[0] * (1 - amount) + average[0] * amount
      dst[at + 1] = centerLuma + centerChroma[1] * (1 - amount) + average[1] * amount
      dst[at + 2] = centerLuma + centerChroma[2] * (1 - amount) + average[2] * amount
    }
  }
  // Mock adapter for the preview-only proof. A real host uses ColorSync or
  // Little CMS. Keep this after development and restrict it to the canvas so
  // thumbnails, exports and print payloads remain byte-for-byte unchanged.
  if (request.purpose === 'preview' && job.softProof?.enabled && job.softProof.available && !request.original) {
    const factor = [0.92, 0.88, 0.95, 0.9][job.softProof.intent]
    for (let i = 0; i < dst.length; i += 4) {
      const red = dst[i], green = dst[i + 1], blue = dst[i + 2]
      const outOfGamut = red > 244 || green > 244 || blue > 244 || red < 10 || green < 10 || blue < 10
      dst[i] = Math.min(255, red * factor)
      dst[i + 1] = Math.min(255, green * factor)
      dst[i + 2] = Math.min(255, blue * factor)
      if (job.softProof.gamutWarning && outOfGamut) {
        dst[i] = 255; dst[i + 1] = Math.min(dst[i + 1], 64); dst[i + 2] = Math.min(dst[i + 2], 64)
      }
    }
  }
  return out
}
/** The negative without its dust. */
function healed(img: ImageData, spots: HealSpot[], clip: NormalizedRect) {
  const data = spots.length ? img.data.slice() : img.data,
    { width, height } = img
  const at = (q: NormalizedPoint) => ({ x: (clip.x + q.x * clip.width) * width, y: (1 - clip.y - q.y * clip.height) * height })
  for (const h of spots) {
    if (!h.isEnabled || h.isPendingReview) continue
    const from = at(h.source), first = at(h.points[0]),
      dx = Math.round(from.x - first.x), dy = Math.round(from.y - first.y),
      rad = h.radius * Math.min(width * clip.width, height * clip.height)
    for (const pt of h.points) {
      const c = at(pt)
      for (let y = Math.max(0, Math.floor(c.y - rad)); y < Math.min(height, c.y + rad); y++)
        for (let x = Math.max(0, Math.floor(c.x - rad)); x < Math.min(width, c.x + rad); x++) {
          if (x + dx < 0 || x + dx >= width || y + dy < 0 || y + dy >= height) continue
          const amount =
            h.opacity *
            Math.min(1, Math.max(0, (1 - Math.hypot(x - c.x, y - c.y) / rad) / Math.max(0.001, h.feather))) *
            (h.mode === 'clone' ? 1 : 0.85)
          const pos = (x + y * width) * 4
          for (let k = 0; k < 3; k++) data[pos + k] += (img.data[pos + (dy * width + dx) * 4 + k] - data[pos + k]) * amount
        }
    }
  }
  return data
}

// Close enough to judge the interface. The real look comes from the renderers.
const filterWeights: Record<MonochromeSettings['filter'], number[]> = {
  none: [0.21, 0.72, 0.07],
  yellow: [0.42, 0.58, 0],
  orange: [0.66, 0.36, -0.02],
  red: [1.02, 0.04, -0.06],
  green: [0.08, 0.87, 0.05],
}
const toningTints: Record<MonochromeSettings['toning'], number[]> = {
  none: [0, 0, 0],
  selenium: [0.055, -0.021, 0.05],
  sepia: [0.13, -0.022, -0.17],
  cold: [-0.055, 0.006, 0.1],
}
/** Black, white and middle grey stay, as in JNLCore's PaperGrade. */
function paperCurve(m: MonochromeSettings, inputs: number[]) {
  const slope = (grade = 2) => paperGrades.find((g) => g.grade === grade)!.slope,
    dark = slope(m.paperGrade), light = slope(m.highlightGrade ?? m.paperGrade)
  if (dark === 1 && light === 1) return inputs
  return inputs.map((x) => {
    const t = Math.min(1, Math.max(0, 2 * x - 0.5)), s = dark + (light - dark) * t * t * (3 - 2 * t)
    return x ** s / (x ** s + (1 - x) ** s)
  })
}
function darkroomPrint(m?: MonochromeSettings) {
  if (!m?.isEnabled) return
  const warm = m.paperWarmth >= 0 ? [0, 0.045, 0.15] : [0.1, 0.045, 0]
  return {
    weights: filterWeights[m.filter].map((w, i) => filterWeights.none[i] + (w - filterWeights.none[i]) * m.filterStrength),
    tint: toningTints[m.toning],
    strength: m.toningStrength,
    paper: warm.map((v) => 1 - v * Math.abs(m.paperWarmth)),
  }
}

// The proportions of the shared sheet layout, without its exact rounding.
function framed(image: ImageData, frame: ExportFrame, caption: (string | false | undefined)[]) {
  const { width: w, height: h } = image,
    short = Math.min(w, h),
    margin = short * frame.margin,
    size = short * 0.028,
    lines = caption.flatMap((text, i) => (text ? [{ text, title: !i }] : [])),
    block = lines.length ? size * (0.7 + (lines.length - 1) * 1.62) : 0,
    text = block && block + size * 3.4,
    ratio = { square: 1, portrait: 0.8, border: 0, instant: 0 }[frame.shape]
  const width = ratio ? Math.max(w + 2 * margin, (h + 2 * Math.max(margin, text)) * ratio) : w + 2 * margin
  const height = ratio
    ? width / ratio
    : h + margin + Math.max(margin + (frame.shape === 'instant' ? short * 0.2 : 0), text)
  const x = (width - w) / 2,
    y = ratio ? (height - h) / 2 : margin,
    space = height - y - h
  const canvas = new OffscreenCanvas(Math.round(width), Math.round(height)),
    ctx = canvas.getContext('2d')!,
    dark = frame.matte === 'charcoal'
  ctx.fillStyle = { white: '#fff', warmWhite: '#f7f2e9', charcoal: '#1c1c1e' }[frame.matte]
  ctx.fillRect(0, 0, width, height)
  ctx.putImageData(image, Math.round(x), Math.round(y))
  ctx.textAlign = 'center'
  const center = frame.shape === 'instant' ? space * 0.46 : Math.min(space / 2, 2.6 * size + block / 2)
  lines.forEach((line, i) => {
    ctx.font = `${line.title ? 600 : 400} ${size}px 'Segoe UI Variable', 'Segoe UI', system-ui, sans-serif`
    ctx.fillStyle = dark ? (line.title ? '#e4e4e4' : '#929293') : line.title ? '#1e1e1e' : '#7a7a7a'
    ctx.fillText(line.text, width / 2, y + h + center - block / 2 + size * (0.7 + i * 1.62), width - 4 * size)
  })
  return ctx.getImageData(0, 0, canvas.width, canvas.height)
}

// The layout of JNLCore's RecipeCard. The code only looks like one: the
// browser workspace never saves a card.
function recipeCard(image: ImageData, { name, film, note, hint, link, rows }: NonNullable<Work['card']>) {
  const fit = Math.min(1296 / image.width, 1296 / image.height),
    [w, h] = [image.width * fit, image.height * fit],
    top = 72 + h + 56,
    lines = [[name, 58, 80], [film, 32, 52], [note, 30, 52]].filter(([v]) => v) as [string, number, number][],
    titles = lines.reduce((sum, [, , advance]) => sum + advance, 0),
    height = top + Math.max(464, titles + (rows.length ? 28 + Math.ceil(rows.length / 2) * 46 : 0)) + 72,
    scale = Math.min(1, 1600 / Math.max(1440, height))
  const canvas = new OffscreenCanvas(Math.round(1440 * scale), Math.round(height * scale)),
    ctx = canvas.getContext('2d')!,
    source = new OffscreenCanvas(image.width, image.height)
  source.getContext('2d')!.putImageData(image, 0, 0)
  ctx.scale(scale, scale)
  ctx.fillStyle = '#fff'
  ctx.fillRect(0, 0, 1440, height)
  ctx.imageSmoothingQuality = 'high'
  ctx.drawImage(source, (1440 - w) / 2, 72, w, h)
  const text = (value: string, x: number, y: number, size: number, color: string, bold = false, align: CanvasTextAlign = 'left', width = 820) => {
    ctx.font = `${bold ? 600 : 400} ${size}px 'Segoe UI Variable', 'Segoe UI', system-ui, sans-serif`
    ctx.textAlign = align
    ctx.fillStyle = color
    ctx.fillText(value, x, y, width)
  }
  let y = top
  for (const [value, size, advance] of lines) {
    text(value, 72, y + size * 0.92, size, value === film ? '#737370' : '#1a1a1a', value === name)
    y += advance
  }
  if (rows.length) {
    ctx.fillStyle = '#dbdbd9'
    ctx.fillRect(72, y + 8, 820, 2)
    rows.forEach(([title, value], i) => {
      const x = 72 + (i % 2) * 434,
        line = y + 28 + Math.floor(i / 2) * 46 + 33
      text(title, x, line, 26, '#737370', false, 'left', 200)
      text(value, x + 386, line, 26, '#1a1a1a', true, 'right', 230)
    })
  }
  const size = Math.max(21, 17 + 4 * Math.ceil(Math.sqrt(link.length / 1.7))),
    step = Math.floor(420 / (size + 8)),
    left = 1368 - step * size
  let seed = 7
  ctx.fillStyle = '#0a0a0a'
  for (let row = 0; row < size; row++)
    for (let column = 0; column < size; column++) {
      seed = (seed * 48271 + link.charCodeAt((row * size + column) % link.length)) % 2147483647
      const corner = [[3, 3], [size - 4, 3], [3, size - 4]].map(([cx, cy]) => Math.max(Math.abs(column - cx), Math.abs(row - cy))),
        near = Math.min(...corner)
      if (near <= 4 ? near !== 2 && near !== 4 : seed % 2) ctx.fillRect(left + column * step, top + row * step, step, step)
    }
  text(hint, left + (size * step) / 2, top + size * step + 40, 22, '#737370', false, 'center', 420)
  return ctx.getImageData(0, 0, canvas.width, canvas.height)
}

// JNLCore's PrintPlacement on an A4 printer that cannot reach the outer 4.2 mm.
function combined(job: Work, { settings, cells }: NonNullable<Work['sequence']>) {
  const layout = sequenceLayout(cells.map((x) => x.asset), settings, Math.min(job.request.maxDimension, sequenceBounds.preview))
  const paper = new OffscreenCanvas(layout.width, layout.height).getContext('2d')!
  paper.fillStyle = 'rgb(' + sequencePapers[settings.background].join(',') + ')'
  paper.fillRect(0, 0, layout.width, layout.height)
  for (const [i, cell] of cells.entries()) {
    const [x, y, width, height] = layout.cells[i]
    const image = render({ ...job, ...cell, request: { ...job.request, maxDimension: Math.max(128, width, height) } })
    const photo = new OffscreenCanvas(image.width, image.height)
    photo.getContext('2d')!.putImageData(image, 0, 0)
    paper.drawImage(photo, x, y, width, height)
  }
  return paper.getImageData(0, 0, layout.width, layout.height)
}

function printed(photo: ImageData, { fit, margin }: PhotoPrintSettings, edge: number) {
  const unit = edge / 297,
    canvas = new OffscreenCanvas(Math.round(210 * unit), edge),
    c = canvas.getContext('2d')!,
    source = new OffscreenCanvas(photo.width, photo.height),
    inset = Math.max(4.2, margin) * unit,
    w = canvas.width - 2 * inset,
    h = canvas.height - 2 * inset
  source.getContext('2d')!.putImageData(photo, 0, 0)
  c.fillStyle = '#fff'
  c.fillRect(0, 0, canvas.width, canvas.height)
  const turned = photo.width > photo.height,
    [pw, ph] = turned ? [photo.height, photo.width] : [photo.width, photo.height],
    scale = (fit === 'fill' ? Math.max : Math.min)(w / pw, h / ph)
  c.beginPath()
  c.rect(inset, inset, w, h)
  c.clip()
  c.translate(canvas.width / 2, canvas.height / 2)
  if (turned) c.rotate(Math.PI / 2)
  c.drawImage(source, (-photo.width * scale) / 2, (-photo.height * scale) / 2, photo.width * scale, photo.height * scale)
  return c.getImageData(0, 0, canvas.width, canvas.height)
}
// The film and the page of JNLCore's ContactSheetGeometry, in millimetres.
function contactSheet(job: Work, { recipe, cells, title, details, page }: NonNullable<Work['contact']>) {
  const [w, h] = contactPage[recipe.size],
    unit = job.request.maxDimension / h,
    [columns, rows] = contactGrid[recipe.layout],
    medium = recipe.layout === 'medium',
    pitch = medium ? 60 : 38,
    [fw, fh] = medium ? [56, 56] : [36, 24],
    film = recipe.showsFilm,
    has = (keys: ContactSheetAnnotation[]) => keys.some((k) => recipe.annotations.includes(k)),
    caption = film ? 0 : (+has(['number', 'filename']) + +has(['stock', 'date'])) * 3.2 + 1,
    strip = film ? (medium ? 61.5 : 35) : fh,
    gap = film ? 1.5 : 1,
    height = h - 35
  const scale = Math.min(1, (w - 20) / (columns * pitch), (height - rows * caption - (rows - 1) * gap) / (rows * strip)),
    rowHeight = strip * scale + caption,
    rowGap = Math.min(8, (height - rows * rowHeight) / (rows - 1)),
    left = 10 + (w - 20 - columns * pitch * scale) / 2
  const canvas = new OffscreenCanvas(Math.round(w * unit), Math.round(h * unit)),
    ctx = canvas.getContext('2d')!,
    dark = recipe.paper === 'black',
    paper = dark ? '#0f0f10' : '#fff',
    ink = dark ? '#ededed' : '#1c1c1c',
    soft = dark ? '#9e9e9e' : '#6b6b6b'
  ctx.scale(unit, unit)
  ctx.fillStyle = paper
  ctx.fillRect(0, 0, w, h)
  const text = (value: string, x: number, y: number, size: number, color: string, bold = false, right = false) => {
    ctx.font = `${bold ? 600 : 400} ${size}px 'Segoe UI Variable', 'Segoe UI', system-ui, sans-serif`
    ctx.textAlign = right ? 'right' : 'left'
    ctx.fillStyle = color
    ctx.fillText(value, x, y, pitch * columns * scale)
  }
  text(title, left, 13.6, 5, ink, true)
  text(details, left, 18.8, 2.9, soft)
  text(page, left + columns * pitch * scale, 13.6, 2.9, soft, false, true)
  cells.forEach((cell, i) => {
    const x = left + (i % columns) * pitch * scale,
      y = 25 + Math.floor(i / columns) * (rowHeight + rowGap)
    if (film) {
      ctx.fillStyle = '#262320'
      ctx.fillRect(x - 0.05, y, pitch * scale + 0.1, rowHeight)
      ctx.fillStyle = paper
      if (!medium && developed(cell.asset))
        for (let k = 0; k < 8; k++)
          for (const top of [2.01, 30.2]) {
            ctx.beginPath()
            ctx.roundRect(x + ((k + 0.5) * pitch * scale) / 8 - 0.99 * scale, y + top * scale, 1.98 * scale, 2.79 * scale, 0.5 * scale)
            ctx.fill()
          }
    }
    const edge = (medium ? 2.75 : 2.01) * scale,
      whole = film && !developed(cell.asset),
      bw = (whole ? pitch : fw) * scale,
      bh = whole ? rowHeight - 2 * edge : fh * scale,
      bx = x + (pitch * scale - bw) / 2,
      by = film ? y + (rowHeight - bh) / 2 : y
    if (cell.missing) {
      ctx.fillStyle = dark || film ? '#ffffff17' : '#00000017'
      ctx.fillRect(bx, by, bw, bh)
    } else {
      const image = render({ ...cell, key: job.key, request: { ...job.request, purpose: 'thumb', maxDimension: 240 } }),
        source = new OffscreenCanvas(image.width, image.height),
        fit = Math.min(bw / image.width, bh / image.height)
      source.getContext('2d')!.putImageData(image, 0, 0)
      ctx.imageSmoothingQuality = 'high'
      ctx.drawImage(source, bx + (bw - image.width * fit) / 2, by + (bh - image.height * fit) / 2, image.width * fit, image.height * fit)
    }
    const l = x + ((pitch - fw) / 2) * scale,
      r = l + fw * scale,
      line = (a: ContactSheetAnnotation, b: ContactSheetAnnotation, at: number, size: number, bold: boolean, colors: string[]) => {
        const show = (k: ContactSheetAnnotation) => (recipe.annotations.includes(k) ? cell.texts[k] : '')
        text(film && a === 'stock' ? show(a).toUpperCase() : show(a), l, at, size, colors[0], bold)
        text(show(b), r, at, size, colors[1], false, true)
      }
    if (film) {
      const amber = ['#eeb868', '#eeb868'],
        rise = edge * 0.19
      line('stock', 'date', y + edge - rise, edge * 0.88, true, amber)
      line('number', 'filename', y + rowHeight - rise, edge * 0.88, true, amber)
    } else {
      const first = has(['number', 'filename']) ? 3.2 : 0
      if (first) line('number', 'filename', by + bh + 2.9, 2.4, true, [ink, soft])
      line('stock', 'date', by + bh + 2.9 + first, 2.2, false, [soft, soft])
    }
  })
  return ctx.getImageData(0, 0, canvas.width, canvas.height)
}
