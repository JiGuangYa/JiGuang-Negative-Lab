import { castView } from './bridge/generated/spec'
import { clippingOf } from './Clipping'
// JNLCore.CastView: faint casts at four times their strength, from the encoded
// bytes on screen, and what the nearly grey parts lean to.
const { fade, tones, shares } = castView,
  gain = castView.gain[0],
  grayLimit = castView.grayLimit[0]
export type CastHue = 'red' | 'yellow' | 'green' | 'cyan' | 'blue' | 'magenta'
export interface ColorCast {
  hue?: CastHue
  amount: number
}
/** Shadows, midtones and highlights. */
export type CastReading = (ColorCast | undefined)[]

export function castOf(red: number, green: number, blue: number): ColorCast {
  const linear = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
  const f = (v: number) => (v > 216 / 24389 ? Math.cbrt(v) : ((v * 24389) / 27 + 16) / 116)
  const [r, g, b] = [red, green, blue].map(linear)
  const x = f(0.43394 * r + 0.3762 * g + 0.18986 * b),
    y = f(0.2126 * r + 0.7152 * g + 0.0722 * b),
    z = f(0.01775 * r + 0.10945 * g + 0.8728 * b)
  const a = 500 * (x - y),
    yellow = 200 * (y - z),
    amount = Math.round(Math.hypot(a, yellow))
  if (!amount) return { amount }
  const degrees = ((Math.atan2(yellow, a) * 180) / Math.PI + 360) % 360
  const hue: CastHue =
    degrees < 65 || degrees >= 352 ? 'red'
      : degrees < 127 ? 'yellow'
        : degrees < 171 ? 'green'
          : degrees < 245 ? 'cyan'
            : degrees < 308 ? 'blue' : 'magenta'
  return { hue, amount }
}

export function boostCast(pixels: Uint8ClampedArray, output: Uint8ClampedArray): CastReading {
  const sums = Array<number>(9).fill(0),
    counts = [0, 0, 0]
  let total = 0
  for (let i = 0; i < pixels.length; i += 4) {
    if (pixels[i + 3] !== 255) continue
    const r = pixels[i],
      g = pixels[i + 1],
      b = pixels[i + 2],
      y = 0.2126 * r + 0.7152 * g + 0.0722 * b,
      high = Math.max(r, g, b),
      low = Math.min(r, g, b),
      spread = high - low
    let k = gain * Math.min(1, Math.max(0, (fade[1] - spread / 255) / (fade[1] - fade[0])))
    if (high > y) k = Math.min(k, (255 - y) / (high - y))
    if (low < y) k = Math.min(k, y / (y - low))
    output[i] = Math.round(y + k * (r - y))
    output[i + 1] = Math.round(y + k * (g - y))
    output[i + 2] = Math.round(y + k * (b - y))
    output[i + 3] = 255
    total++
    const luma = y / 255
    if (spread > grayLimit * 255 || luma < tones[0] || luma >= tones[3]) continue
    const band = luma < tones[1] ? 0 : luma < tones[2] ? 1 : 2
    counts[band]++
    sums[band * 3] += r
    sums[band * 3 + 1] += g
    sums[band * 3 + 2] += b
  }
  const enough = counts[0] + counts[1] + counts[2] >= shares[0] * Math.max(1, total)
  return counts.map((count, band) => {
    if (!enough || !count || count < shares[1] * total) return undefined
    const n = count * 255
    return castOf(sums[band * 3] / n, sums[band * 3 + 1] / n, sums[band * 3 + 2] / n)
  })
}

/** Paints over the picture, with the clipping warning on top if it is on. */
export function paintCast(source: HTMLCanvasElement, target: HTMLCanvasElement, clipping = false): CastReading {
  const { width, height } = source
  if (!width || !height) return []
  target.width = width
  target.height = height
  const input = source.getContext('2d')!,
    output = target.getContext('2d')!,
    colorSpace = input.getContextAttributes?.().colorSpace,
    pixels = input.getImageData(0, 0, width, height, { colorSpace }).data,
    image = output.createImageData(width, height, { colorSpace }),
    reading = boostCast(pixels, image.data)
  if (clipping) {
    const layer = new Uint8ClampedArray(pixels.length)
    clippingOf(pixels, layer)
    for (let i = 0; i < layer.length; i += 4) {
      const alpha = layer[i + 3] / 255
      if (alpha) for (let c = 0; c < 3; c++) image.data[i + c] += (layer[i + c] - image.data[i + c]) * alpha
    }
  }
  output.putImageData(image, 0, 0)
  return reading
}
