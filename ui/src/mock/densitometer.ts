import { lightness, luminance, meanDensity, spotLimit, zoneOf } from '../bridge/density'
import type { DensitometerCommand, DensitometerState, DensityReading, StudioState } from '../bridge/generated/studio'

/** A made-up scene: bright at the top, dense where it is bright. */
export function reading(x: number, y: number, s: StudioState): DensityReading | undefined {
  const a = s.rolls.flatMap((r) => r.assets).find((v) => v.id === s.selectedAssetID)
  if (!a || x < 0 || x > 1 || y < 0 || y > 1) return
  const value = Math.min(1, Math.max(0, 0.95 - y * 0.85 + (a.adjustments.exposure ?? 0) * 0.12))
  const [red, green, blue] = [value, value * 0.94, value * 0.88].map((v) => Math.round(v * 255))
  const light = luminance([red, green, blue]),
    density = 1.35 - y * 1.2 + x * 0.1
  return {
    red,
    green,
    blue,
    lightness: lightness(light),
    zone: zoneOf(light),
    density: a.isConverted ? { red: density, green: density * 1.04, blue: density * 1.1 } : undefined,
  }
}
export function densitometer(s: StudioState, c?: DensitometerCommand): DensitometerState | undefined {
  const now = s.densitometer
  if (c?.action === 'toggle' && now) return
  let spots = now?.spots ?? [],
    zone = now?.zone
  if (c?.action === 'add' && spots.length < spotLimit) spots = [...spots, { id: crypto.randomUUID(), x: c.x!, y: c.y! }]
  if (c?.action === 'move') spots = spots.map((p) => (p.id === c.id ? { ...p, x: c.x!, y: c.y! } : p))
  if (c?.action === 'remove') spots = spots.filter((p) => p.id !== c.id)
  if (c?.action === 'clear') spots = []
  if (c?.action === 'zone') zone = c.zone === zone ? undefined : c.zone
  spots = spots.map((p) => ({ ...p, reading: reading(p.x, p.y, s) }))
  const readings = spots.flatMap((p) => p.reading ?? []),
    span = (values: number[]) => Math.max(...values) - Math.min(...values)
  return {
    isReady: true,
    zones: [0.02, 0.05, 0.09, 0.13, 0.16, 0.18, 0.14, 0.1, 0.07, 0.04, 0.02],
    zone,
    spots,
    range:
      readings.length > 1
        ? { zones: span(readings.map((r) => r.zone)), density: span(readings.map((r) => meanDensity(r) ?? 0)) }
        : undefined,
    base: reading(0, 0, s)?.density && 'filmBorder',
  }
}
