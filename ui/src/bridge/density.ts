import { densitometer } from './generated/spec'
import type { DensityReading } from './generated/studio'
export const { zones, limits, spots: spotLimit } = densitometer

/** Mirrors `DensityReading.label(density:)`: no minus sign in front of a zero. */
export const densityLabel = (v: number) => {
  const rounded = Math.round(v * 100) / 100
  return (rounded === 0 ? 0 : rounded).toFixed(2)
}
export const meanDensity = ({ density: d }: DensityReading) => d && (d.red + d.green + d.blue) / 3

const linear = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
const weights = [0.2126, 0.7152, 0.0722]
export const luminance = (rgb: number[]) => rgb.reduce((sum, v, i) => sum + linear(v / 255) * weights[i], 0)
export const lightness = (y: number) => (y > 216 / 24389 ? 116 * Math.cbrt(y) - 16 : (y * 24389) / 27)
export const zoneOf = (y: number) => {
  const zone = limits.findIndex((limit) => y < limit)
  return zone < 0 ? limits.length : zone
}
/** The grey a zone stands for, as an 8-bit value. */
export const zoneGray = (zone: number) => {
  const l = zone * 10,
    y = l > 8 ? ((l + 16) / 116) ** 3 : (l * 27) / 24389
  return Math.round(255 * (y <= 0.0031308 ? y * 12.92 : 1.055 * y ** (1 / 2.4) - 0.055))
}
let tables: Float32Array[] | undefined
/** Tints the pixels of one zone. The boundaries are the ones Studio uses. */
export function tintZone(pixels: Uint8ClampedArray, zone: number, layer: Uint8ClampedArray) {
  tables ??= weights.map((weight) => Float32Array.from({ length: 256 }, (_, v) => linear(v / 255) * weight))
  const [red, green, blue] = tables,
    from = zone ? limits[zone - 1] : -1,
    to = limits[zone] ?? Infinity
  for (let i = 0; i < pixels.length; i += 4) {
    const y = red[pixels[i]] + green[pixels[i + 1]] + blue[pixels[i + 2]]
    if (y < from || y >= to || !pixels[i + 3]) continue
    layer.set(densitometer.tint, i)
    layer[i + 3] = densitometer.opacity
  }
}
export function paintZone(source: HTMLCanvasElement, target: HTMLCanvasElement, zone: number) {
  const { width, height } = source
  if (!width || !height) return
  target.width = width
  target.height = height
  const pixels = source.getContext('2d')!.getImageData(0, 0, width, height, { colorSpace: 'srgb' }).data
  const output = target.getContext('2d')!,
    image = output.createImageData(width, height)
  tintZone(pixels, zone, image.data)
  output.putImageData(image, 0, 0)
}
