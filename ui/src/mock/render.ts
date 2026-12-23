import type { ExportFrame, FilmAsset, MonochromeSettings, PixelRequest } from '../bridge/generated/studio'
import { frame } from '../bridge/generated/spec'
type Work = {
  request: PixelRequest
  key: string
  index: number
  asset: FilmAsset
  mono: boolean
  flat: boolean
  look: number
  revision?: string
  caption?: (string | false | undefined)[]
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
    await prepare(job.index)
    const picture = render(job)
    const { width, height, data } = job.request.frame ? framed(picture, job.request.frame, job.caption!) : picture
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
  const key = job.index + '/' + width
  const prior = cache.get(key)
  if (prior) return prior
  const canvas = new OffscreenCanvas(width, height),
    c = canvas.getContext('2d', { willReadFrequently: true })!
  c.fillStyle = '#1e1210'
  c.fillRect(0, 0, width, height)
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
function render(job: Work) {
  const { asset: a, request, mono, flat, look } = job,
    d = a.adjustments,
    img = source(job),
    p = img.data
  const clip = a.sourceCrop ?? { x: 0, y: 0, width: 1, height: 1 }
  const region = request.region ?? { x: 0, y: 0, width: 1, height: 1 }
  const width = Math.max(1, Math.round(img.width * clip.width * region.width)),
    height = Math.max(1, Math.round(img.height * clip.height * region.height))
  const out = new ImageData(width, height),
    dst = out.data
  const ap = a.filmAnalysis?.manualAperture ?? a.filmAnalysis?.aperture ?? frame
  const legacy = d.negativeConversionMethod === 'adaptiveLegacy'
  const revision = job.revision
  const wb = d.neutralWhiteBalance?.sourceFlatFieldRevision === revision ? d.neutralWhiteBalance : undefined,
    cal = d.densityCalibration
  const base = cal?.filmBase?.sourceFlatFieldRevision === revision ? cal?.filmBase : undefined
  const maximum = cal?.maximumDensity?.sourceFlatFieldRevision === revision ? cal?.maximumDensity : undefined
  const ev = Math.pow(2, d.exposure * 0.55) * (legacy ? 0.91 : 1)
  const grade = d.colorGrading
  const tones = [grade?.shadows, grade?.midtones, grade?.highlights].map((g) =>
    [0, 120, 240].map((h) => (g ? Math.cos(((g.hueDegrees - h) * Math.PI) / 180) * g.amount * 80 : 0)),
  )
  const masks = (d.localAdjustments ?? []).filter((m) => m.isEnabled)
  const negative = request.original || !a.isConverted
  const print = darkroomPrint(d.monochrome)
  for (let j = 0, k = 0; j < height; j++)
    for (let i = 0; i < width; i++, k += 4) {
      const x = region.x + (i / width) * region.width,
        y = region.y + (1 - j / height) * region.height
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
      if (
        !a.sourceCrop &&
        job.index !== 7 &&
        (x < ap.x || x > ap.x + ap.width || y < ap.y || y > ap.y + ap.height)
      ) {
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
      let temp = d.temperature * 0.019,
        tint = d.tint * 0.34,
        sat = d.saturation,
        contrast = d.contrast,
        gain = ev
      if (flat) gain *= 1 + ((x - 0.5) ** 2 + (y - 0.5) ** 2) * 0.55
      for (const { mask: m, tone: v } of masks) {
        const dist = Math.hypot((x - m.center.x) / m.radiusX, (y - m.center.y) / m.radiusY)
        const f = Math.min(1, Math.max(0, (1 - dist) / Math.max(0.001, m.feather)))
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
      if (wb) {
        r *= 1 + (wb.gains.red - 1) * wb.strength
        b *= 1 + (wb.gains.blue - 1) * wb.strength
      }
      if (mono || sat <= -1) r = g = b = 0.26 * r + 0.62 * g + 0.12 * b
      if (print) {
        const y = print.weights[0] * r + print.weights[1] * g + print.weights[2] * b,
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
  if (!negative)
    for (const h of d.healSpots ?? []) {
      if (!h.isEnabled || h.isPendingReview) continue
      const dx = Math.round(((h.source.x - h.points[0].x) * width) / region.width),
        dy = Math.round(((h.points[0].y - h.source.y) * height) / region.height),
        rad = (h.radius * height) / region.height
      for (const pt of h.points) {
        const cx = ((pt.x - region.x) * width) / region.width,
          cy = (1 - (pt.y - region.y) / region.height) * height
        for (let y = Math.max(0, Math.floor(cy - rad)); y < Math.min(height, cy + rad); y++)
          for (let x = Math.max(0, Math.floor(cx - rad)); x < Math.min(width, cx + rad); x++) {
            if (x + dx < 0 || x + dx >= width || y + dy < 0 || y + dy >= height) continue
            const amount =
              h.opacity *
              Math.min(1, Math.max(0, (1 - Math.hypot(x - cx, y - cy) / rad) / Math.max(0.001, h.feather))) *
              (h.mode === 'clone' ? 1 : 0.85)
            const pos = (x + y * width) * 4
            for (let k = 0; k < 3; k++)
              dst[pos + k] += (dst[pos + (dy * width + dx) * 4 + k] - dst[pos + k]) * amount
          }
      }
    }
  return request.purpose.startsWith('thumb') || request.reference || request.frame ? thumbnail(out, a, ap, !!request.reference) : out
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

// Grid cells expect a finished thumbnail. The editable preview instead keeps
// the full surface so handles and the detail layer can share source coordinates.
function thumbnail(image: ImageData, asset: FilmAsset, ap: typeof frame, trimmed = false) {
  const d = asset.adjustments,
    turn = d.rotationQuarterTurns ?? 0,
    flip = d.isHorizontallyFlipped
  const crop = d.crop?.rect,
    trim = (asset.isConverted || trimmed) && !d.preserveSprockets
  const angle = ((d.straightenDegrees ?? 0) * Math.PI) / 180
  const tiltX = ((d.keystoneHorizontal ?? 0) * 24 * Math.PI) / 180
  const tiltY = (-(d.keystoneVertical ?? 0) * 24 * Math.PI) / 180
  if (!turn && !flip && !trim && !crop && !angle && !tiltX && !tiltY) return image
  const source = new OffscreenCanvas(image.width, image.height),
    ctx = source.getContext('2d')!
  ctx.putImageData(image, 0, 0)
  const x = image.width * ap.x,
    y = image.height * (1 - ap.y - ap.height)
  const w = image.width * ap.width,
    h = image.height * ap.height
  const left = x + (crop?.x ?? 0) * w,
    top = y + (crop ? 1 - crop.y - crop.height : 0) * h
  const width = w * (crop?.width ?? 1),
    height = h * (crop?.height ?? 1)
  if (crop && !trim && asset.isConverted) {
    ctx.beginPath()
    ctx.rect(x, y, w, h)
    ctx.rect(left, top, width, height)
    ctx.clip('evenodd')
    if (d.borderTone === 'transparent') ctx.clearRect(x, y, w, h)
    else {
      ctx.fillStyle = d.borderTone === 'warmWhite' ? '#fff4df' : '#19191b'
      ctx.fillRect(x, y, w, h)
    }
  }
  const tw = trim ? Math.max(1, Math.round(width)) : image.width,
    th = trim ? Math.max(1, Math.round(height)) : image.height
  const output = new OffscreenCanvas(turn % 2 ? th : tw, turn % 2 ? tw : th),
    c = output.getContext('2d')!
  c.translate(output.width / 2, output.height / 2)
  c.scale(flip ? -1 : 1, 1)
  c.rotate((turn * Math.PI) / 2)
  // Orthographic approximation of the perspective layer at thumbnail scale.
  c.transform(Math.cos(tiltX), Math.sin(tiltX) * Math.sin(tiltY), 0, Math.cos(tiltY), 0, 0)
  c.rotate(angle)
  if (trim) c.drawImage(source, left, top, width, height, -tw / 2, -th / 2, tw, th)
  else c.drawImage(source, -tw / 2, -th / 2)
  return c.getImageData(0, 0, output.width, output.height)
}
