import type { FilmAdjustments, TestStripAction, TestStripCell, TestStripPage, TestStripState, TestStripStep, TestStripValues } from '../bridge/generated/studio'
import { shownValue } from '../film'

// The simulated counterpart of TestStrip.swift.
const steps: Record<TestStripStep, TestStripValues> = {
  small: { exposure: 0.1, contrast: 0.04, temperature: 100, tint: 4 },
  medium: { exposure: 0.25, contrast: 0.08, temperature: 250, tint: 8 },
  large: { exposure: 0.5, contrast: 0.16, temperature: 500, tint: 16 },
}
const limits: TestStripValues = { exposure: 2, contrast: 0.5, temperature: 2000, tint: 100 }
const axes = { color: ['temperature', 'tint'], tone: ['exposure', 'contrast'] } as const
let last: { page: TestStripPage; step: TestStripStep } = { page: 'color', step: 'medium' }

export const valuesOf = (d: FilmAdjustments): TestStripValues => ({
  exposure: d.exposure, contrast: d.contrast, temperature: d.temperature, tint: d.tint,
})
const same = (a: TestStripValues, b: TestStripValues) => JSON.stringify(a) === JSON.stringify(b)

function cells(from: TestStripValues, page: TestStripPage, step: TestStripStep): TestStripCell[] {
  const seen = [from],
    result: TestStripCell[] = Array.from({ length: 9 }, () => ({ values: from, isAvailable: true }))
  // Those next to the middle come first.
  for (const index of [1, 3, 5, 7, 0, 2, 6, 8]) {
    const values = { ...from }
    axes[page].forEach((id, axis) => {
      const by = axis ? Math.floor(index / 3) - 1 : (index % 3) - 1
      if (by) values[id] = Math.min(limits[id], Math.max(-limits[id], +(values[id] + shownValue(id, by * steps[step][id])).toFixed(6)))
    })
    result[index] = { values, isAvailable: !seen.some((v) => same(v, values)) }
    seen.push(values)
  }
  return result
}
export function stripPages(d: FilmAdjustments): TestStripPage[] {
  const paused = d.pausedSections ?? []
  return (['color', 'tone'] as const).filter((page) =>
    page === 'tone' ? !paused.includes('tone') : !d.monochrome?.isEnabled && !paused.includes('whiteBalance'))
}
export function openStrip(assetID: string, d: FilmAdjustments): TestStripState | undefined {
  const pages = stripPages(d),
    page = pages.includes(last.page) ? last.page : pages[0],
    values = valuesOf(d)
  return page && { assetID, page, pages, step: last.step, values, focus: 4, isChanged: false, cells: cells(values, page, last.step) }
}
export function changeStrip(
  s: TestStripState,
  d: FilmAdjustments,
  c: { action: TestStripAction; index?: number; dx?: number; dy?: number; page?: TestStripPage; step?: TestStripStep },
): TestStripState {
  const clamp = (v: number) => Math.min(2, Math.max(0, v))
  if (c.action === 'focus') return { ...s, focus: c.index ?? 4 }
  if (c.action === 'move')
    return { ...s, focus: clamp(Math.floor(s.focus / 3) + (c.dy ?? 0)) * 3 + clamp((s.focus % 3) + (c.dx ?? 0)) }
  if (c.action === 'take') {
    const cell = s.cells[c.index ?? s.focus]
    if (!cell.isAvailable) return s
    return { ...s, focus: 4, values: cell.values, isChanged: !same(cell.values, valuesOf(d)), cells: cells(cell.values, s.page, s.step) }
  }
  const page = c.page && s.pages.includes(c.page) ? c.page : s.page,
    step = c.step ?? s.step
  last = { page, step }
  return { ...s, page, step, focus: 4, cells: cells(s.values, page, step) }
}
