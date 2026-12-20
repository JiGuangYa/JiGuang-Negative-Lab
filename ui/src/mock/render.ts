import type { FilmAsset, PixelRequest } from '../bridge/generated/studio'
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
function drain() {
  const jobs = [...pending.values()]
  const job = jobs.find((j) => !j.request.purpose.startsWith('thumb')) ?? jobs[0]
  if (!job) {
    running = false
    return
  }
  pending.delete(job.key)
  try {
    const { width, height, data } = render(job)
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
function landscape(c: Context, index: number) {
  let seed = 1287 + index * 911
  function rand() {
    seed = (1664525 * seed + 1013904223) >>> 0
    return seed / 4294967296
  }
  const palette = [
    ['#0c3744', '#4ca299', '#ffdb81', '#22575c', '#062931'],
    ['#164767', '#fa8470', '#ffce89', '#934955', '#132f3b'],
    ['#00577f', '#73b4c1', '#feefd0', '#3f798b', '#113746'],
    ['#241d51', '#c6698b', '#ed9680', '#743b67', '#20223b'],
    ['#7b9391', '#d8c8a1', '#ffefc8', '#8a755d', '#3a3831'],
  ][index % 5]
  const [top, mid, glow, hill, dark] = palette
  const sky = c.createLinearGradient(0, 0, 0, 880)
  for (const [i, color] of [top, mid, glow, mid, dark].entries())
    sky.addColorStop([0, 0.34, 0.57, 0.73, 1][i], color)
  c.fillStyle = sky
  c.fillRect(0, 0, 1500, 900)
  if (index === 8) return
  const sunX = 310 + ((index * 727) % 930),
    sunY = 310 + rand() * 130
  const light = c.createRadialGradient(sunX, sunY, 10, sunX, sunY, 460)
  light.addColorStop(0, '#fffaaf')
  light.addColorStop(0.25, glow + '99')
  light.addColorStop(1, glow + '00')
  c.fillStyle = light
  c.fillRect(0, 0, 1500, 900)
  c.fillStyle = '#fff6cd'
  c.beginPath()
  c.arc(sunX, sunY, 52, 0, 7)
  c.fill()
  function path(points: number[][], color: string) {
    c.fillStyle = color
    c.beginPath()
    for (const [x, y] of points) c.lineTo(x, y)
    c.closePath()
    c.fill()
  }
  function line(x: number, y: number, x2: number, y2: number, color: string, w = 1) {
    c.beginPath()
    c.moveTo(x, y)
    c.lineTo(x2, y2)
    c.strokeStyle = color
    c.lineWidth = w
    c.stroke()
  }
  for (let j = 0; j < 30; j++) {
    const x = rand() * 1700 - 100,
      y = rand() * 380 + 12
    for (let i = 0; i < 25; i++) {
      c.fillStyle = rand() > 0.5 ? '#ffe6ba18' : '#ffe6ba0c'
      c.beginPath()
      c.ellipse(x + rand() * 240 - 120, y + rand() * 10, rand() * 170, rand() * 5, 0, 0, 7)
      c.fill()
    }
  }
  function ridge(base: number, depth: number, color: string, peak = false) {
    const center = 300 + ((index * 181) % 900),
      profile = []
    let noise = 0
    for (let x = 0; x <= 1500; x++) {
      noise = noise * 0.986 + rand() * 3.4 - 1.7
      const y =
        base -
        depth *
          (peak
            ? Math.exp(-Math.pow(Math.abs(x - center) / 275, 1.36))
            : 0.5 + 0.29 * Math.sin(x * 0.01 + base) + 0.16 * Math.sin(x * 0.027)) +
        noise
      profile.push([x, y])
    }
    path([[0, base + 100], ...profile, [1500, base + 100]], color)
    if (peak) {
      for (const [x, y] of profile) {
        const dx = x - center,
          len = rand() * Math.max(0, 135 - Math.abs(dx) * 0.53)
        line(x, y + 1, x + dx * 0.48 + len * 0.15, y + len, dx < 0 ? '#ffddba94' : '#ffcbac44', 1.3)
        if (rand() < 0.1) line(x, y, x + dx * 0.6, y + 120, '#222b461c', rand() * 9)
      }
    }
  }
  ridge(515, 240, hill + 'ba', index % 3 !== 0)
  ridge(540, 85, hill)
  ridge(553, 48, dark)
  c.fillStyle = sky
  c.fillRect(0, 547, 1500, 353)
  for (let i = 0; i < 11000; i++) {
    const y = rand() * 356,
      x = rand() * 1500
    c.fillStyle =
      Math.abs(x - sunX) < rand() * (130 + y * 0.2) ? '#fff1b178' : rand() > 0.45 ? dark + '22' : '#ffdca825'
    c.fillRect(x, 547 + y, rand() * (10 + y * 0.16), rand() * 3)
  }
  function pine(x: number, y: number, h: number, color: string) {
    line(x, y, x, y - h, color, h * 0.014)
    for (let i = 0; i < 75; i++) {
      const p = rand() * 0.8
      const w = (rand() - 0.5) * h * p * 0.58
      path(
        [
          [x, y - h + p * h],
          [x + w, y - h + p * h + Math.abs(w * 0.64)],
          [x, y - h + p * h + h * 0.077],
        ],
        color,
      )
    }
  }
  if (index % 2) {
    path(
      [
        [0, 470],
        [200, 565],
        [520, 604],
        [800, 645],
        [0, 702],
      ],
      dark,
    )
    for (let i = 0; i < 160; i++) {
      const x = rand() * 640
      pine(x, 565 + x * 0.14, (1 - x / 640) * rand() * 255, dark)
    }
  } else {
    for (let i = 0; i < 90; i++) {
      const x = rand() * 1500,
        y = 580 + rand() * 80
      c.fillStyle = dark
      c.fillRect(x, y - 80, 48, 180)
      for (let j = 0; j < 15; j++) {
        c.fillStyle = rand() > 0.7 ? glow : hill
        c.fillRect(x + rand() * 38, y - 70 + rand() * 90, 7, 4)
      }
    }
  }
  const boat = 780 + ((index * 93) % 420)
  path(
    [
      [boat, 627],
      [boat + 94, 627],
      [boat + 76, 638],
      [boat + 13, 638],
    ],
    dark,
  )
  line(boat + 42, 628, boat + 42, 490, dark, 3)
  path(
    [
      [boat + 46, 497],
      [boat + 46, 618],
      [boat + 97, 618],
    ],
    '#fff2c3',
  )
  path(
    [
      [boat + 38, 529],
      [boat + 38, 618],
      [boat - 2, 618],
    ],
    glow,
  )
  for (let i = 0; i < 24; i++) {
    const x = rand() * 1400,
      y = rand() * 260 + 90,
      z = rand() * 12 + 4
    line(x - z, y - 3, x, y, dark, 1.6)
    line(x, y, x + z, y - 5, dark, 1.5)
  }
  c.fillStyle = dark
  c.fillRect(0, 822, 1500, 78)
  if (index % 3 === 1) {
    // A commuter train, silhouetted against the inland sea.
    for (let i = 0; i < 4; i++) {
      const x = i * 542 - 245
      c.fillStyle = '#382b37'
      c.fillRect(x, 695, 538, 123)
      c.fillStyle = '#b95039'
      c.fillRect(x + 2, 709, 532, 83)
      c.fillStyle = '#ffd295'
      c.fillRect(x, 767, 538, 6)
      for (let j = 0; j < 11; j++) {
        c.fillStyle = rand() > 0.3 ? '#ffde92' : '#522e32'
        c.fillRect(x + 9 + j * 48, 722, 36, 35)
        c.fillStyle = '#382b37'
        c.beginPath()
        c.arc(x + 22 + j * 48, 756, rand() * 10, 0, 7)
        c.fill()
      }
      c.fillStyle = dark
      c.fillRect(x + 110, 682, 250, 13)
      c.fillRect(x + 80, 807, 357, 25)
    }
    for (let i = 0; i < 3; i++) {
      const x = 165 + i * 835
      c.fillStyle = dark
      c.fillRect(x, 316, 14, 540)
      c.fillRect(x - 44, 348, 106, 7)
      for (const y of [351, 365, 665]) {
        c.beginPath()
        c.moveTo(x - 835, y)
        c.quadraticCurveTo(x - 436, y + 125, x, y)
        c.strokeStyle = dark
        c.lineWidth = 2.5
        c.stroke()
      }
    }
  }
  for (let i = 0; i < 2400; i++) {
    const x = rand() * 1500,
      y = 820 - rand() ** 3 * (40 + 90 * (x / 1500) ** 5)
    line(x, 885, x + rand() * 54, y, dark, rand() * 4)
  }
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
  c.fillStyle = '#28100d'
  c.fillRect(0, 0, width, height)
  const n = wide ? 6 : 1
  for (let i = 0; i < n; i++) {
    c.save()
    c.translate((i * width) / n, 0)
    c.scale(width / n / 1600, height / 1150)
    c.fillStyle = '#fff7dd'
    for (let x = 35; x < 1590; x += 99)
      for (const y of [23, 1037]) {
        c.beginPath()
        c.roundRect(x, y, 61, 90, 11)
        c.fill()
      }
    c.translate(56, 132)
    c.scale(0.992, 0.984)
    c.beginPath()
    c.rect(0, 0, 1500, 900)
    c.clip()
    if (job.index === 9 || job.index === 8) {
      c.fillStyle = '#fff7e7'
      c.fillRect(0, 0, 1500, 900)
    } else landscape(c, wide ? i + 1 : job.index)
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
  return request.purpose.startsWith('thumb') ? thumbnail(out, a, ap) : out
}

// Grid cells expect a finished thumbnail. The editable preview instead keeps
// the full surface so handles and the detail layer can share source coordinates.
function thumbnail(image: ImageData, asset: FilmAsset, ap: typeof frame) {
  const d = asset.adjustments,
    turn = d.rotationQuarterTurns ?? 0,
    flip = d.isHorizontallyFlipped
  const crop = d.crop?.rect,
    trim = asset.isConverted && !d.preserveSprockets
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
