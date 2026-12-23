import { clipping } from './bridge/generated/spec'
import type { ClippingSummary } from './bridge/generated/studio'
// The encoded bytes on screen, with the thresholds JNLCore uses for the
// native preview and the histogram totals.
const { highlightThreshold: high, shadowThreshold: low, channelOpacity, fullOpacity } = clipping
export function clippingOf(pixels: Uint8ClampedArray, overlay?: Uint8ClampedArray): ClippingSummary {
  let total = 0,
    highlights = 0,
    blownHighlights = 0,
    shadows = 0,
    blockedShadows = 0
  for (let i = 0; i < pixels.length; i += 4) {
    if (pixels[i + 3] !== 255) continue
    total++
    const max = Math.max(pixels[i], pixels[i + 1], pixels[i + 2]),
      min = Math.min(pixels[i], pixels[i + 1], pixels[i + 2])
    const bright = max >= high,
      dark = !bright && min <= low
    if (!bright && !dark) continue
    const full = bright ? min >= high : max <= low
    if (bright) highlights++
    else shadows++
    if (full && bright) blownHighlights++
    if (full && dark) blockedShadows++
    if (overlay) {
      overlay.set(bright ? clipping.highlightColor : clipping.shadowColor, i)
      overlay[i + 3] = full ? fullOpacity : channelOpacity
    }
  }
  const share = (n: number) => (total ? n / total : 0)
  return {
    highlights: share(highlights),
    blownHighlights: share(blownHighlights),
    shadows: share(shadows),
    blockedShadows: share(blockedShadows),
  }
}
export function paintClipping(source: HTMLCanvasElement, target: HTMLCanvasElement) {
  const { width, height } = source
  if (!width || !height) return
  target.width = width
  target.height = height
  const input = source.getContext('2d')!,
    output = target.getContext('2d')!
  const colorSpace = input.getContextAttributes?.().colorSpace
  const pixels = input.getImageData(0, 0, width, height, { colorSpace }).data
  const image = output.createImageData(width, height)
  clippingOf(pixels, image.data)
  output.putImageData(image, 0, 0)
}
// Mirrors ClippingSummary.percentage.
export function percentage(fraction: number) {
  const percent = fraction * 100
  if (percent <= 0) return '0%'
  return percent < 0.1 ? '<0.1%' : percent.toFixed(percent < 10 ? 1 : 0) + '%'
}
