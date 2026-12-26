// The browser workspace reads and writes real recipe links, so a copied one
// can be pasted back. Swift owns the format and its limits.
import type { CurvePoint, FilmAdjustments, RecipeValue, StudioPhrase } from '../bridge/generated/studio'
import { curveChannels, defaults, mixerHues, paperGrades } from '../bridge/generated/spec'
import { isLine, line } from '../bridge/curve'
import { shownValue } from '../film'

export interface Recipe {
  name: string
  note: string
  filmStock: string
  look: string
  adjustments: FilmAdjustments
}
const sliders = {
  e: 'exposure',
  c: 'contrast',
  hr: 'highlightRollOff',
  sr: 'shadowRollOff',
  hi: 'highlights',
  sh: 'shadows',
  w: 'whites',
  b: 'blacks',
  t: 'temperature',
  ti: 'tint',
  sa: 'saturation',
  g: 'gamma',
} as const
const ranges = ['shadows', 'midtones', 'highlights'] as const
const pairs = (values: number[]): CurvePoint[] =>
  Array.from({ length: values.length / 2 }, (_, i) => ({ x: values[2 * i] / 1000, y: values[2 * i + 1] / 1000 }))
const neutral = (key: string) => (key === 'gamma' ? 1 : 0)

export function link(r: Recipe) {
  const a = r.adjustments,
    wire: Record<string, unknown> = { n: r.name, d: r.note, s: r.filmStock, l: r.look }
  for (const [short, key] of Object.entries(sliders)) if (a[key] !== neutral(key)) wire[short] = a[key]
  if (a.colorMixer?.length) wire.mx = a.colorMixer.flatMap((band) => [band.hue, band.saturation, band.luminance])
  if (a.colorGrading && ranges.some((k) => a.colorGrading![k].amount))
    wire.cg = ranges.flatMap((k) => [a.colorGrading![k].hueDegrees, a.colorGrading![k].amount])
  if (a.monochrome?.isEnabled) {
    const { filter, filterStrength, toning, toningStrength, paperWarmth, paperGrade, highlightGrade } = a.monochrome
    wire.m = { f: filter, fs: filterStrength, t: toning, ts: toningStrength, p: paperWarmth, g: paperGrade, gh: highlightGrade }
  }
  if (a.toneCurve)
    wire.tc = curveChannels.map((k) =>
      isLine(a.toneCurve![k]) ? [] : a.toneCurve![k].flatMap((p) => [Math.round(p.x * 1000), Math.round(p.y * 1000)]),
    )
  const bytes = new TextEncoder().encode(JSON.stringify(wire, (_, v) => v === '' ? undefined : v))
  return 'jnl-recipe:v1:' + btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=/g, '')
}

/** The recipe in a message, or the key of the reason why there is none. */
export function read(text: string): Recipe | string {
  const [, version, code] = /jnl-recipe:v(\d+):([\w-]*)/.exec(text) ?? []
  if (!version) return text.includes('jnl-recipe:') ? 'studio.recipeDamaged' : 'studio.recipeNotFound'
  if (version !== '1') return 'studio.recipeNewer'
  try {
    const bytes = Uint8Array.from(atob(code.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0)),
      wire = JSON.parse(new TextDecoder().decode(bytes))
    const values = Object.fromEntries(Object.entries(sliders).map(([short, key]) => [key, wire[short] ?? neutral(key)]))
    const { m, cg, tc, mx } = wire
    return {
      name: wire.n ?? '',
      note: wire.d ?? '',
      filmStock: wire.s ?? '',
      look: wire.l ?? '',
      adjustments: {
        ...defaults,
        ...values,
        colorMixer: mx?.length === 24 ? mixerHues.map((_, i) => ({
          hue: mx[i * 3], saturation: mx[i * 3 + 1], luminance: mx[i * 3 + 2],
        })) : undefined,
        colorGrading: cg && Object.fromEntries(ranges.map((k, i) => [k, { hueDegrees: cg[2 * i], amount: cg[2 * i + 1] }])),
        toneCurve: tc && Object.fromEntries(curveChannels.map((k, i) => [k, tc[i].length ? pairs(tc[i]) : line])),
        monochrome: m && {
          isEnabled: true,
          filter: m.f ?? 'none',
          filterStrength: m.fs ?? 1,
          toning: m.t ?? 'none',
          toningStrength: m.ts ?? 0.5,
          paperWarmth: m.p ?? 0,
          paperGrade: m.g,
          highlightGrade: m.gh,
        },
      },
    }
  } catch {
    return 'studio.recipeDamaged'
  }
}

const paperLabel = (grade = 2) => paperGrades.find((g) => g.grade === grade)!.label
export function values(r: Recipe): RecipeValue[] {
  const a = r.adjustments,
    result: RecipeValue[] = [],
    text = (value: string): StudioPhrase => ({ key: 'studio.literal', arguments: [value] }),
    phrase = (key: string): StudioPhrase => ({ key, arguments: [] }),
    add = (key: string, ...value: StudioPhrase[]) => result.push({ title: [phrase(key)], value }),
    signed = (value: number, digits = 0) => (value > 0 ? '+' : value < 0 ? '-' : '') + Math.abs(value).toFixed(digits)
  for (const key of Object.values(sliders)) {
    const value = a[key]
    if (!value || key === 'gamma') continue
    add(
      key === 'saturation' ? 'inspector.localSaturation' : 'inspector.' + key,
      text(key === 'exposure' ? signed(value, 2) : signed(key === 'temperature' || key === 'tint' ? shownValue(key, value) : value * 100)),
    )
  }
  for (const key of ranges) {
    const wheel = a.colorGrading?.[key]
    if (wheel?.amount) add('recipe.grade.' + key, text(`${wheel.hueDegrees.toFixed()}° · ${(wheel.amount * 100).toFixed()}`))
  }
  const mono = a.monochrome,
    bent = a.toneCurve ? curveChannels.filter((k) => !isLine(a.toneCurve![k]) && (k === 'master' || !mono?.isEnabled)) : []
  if (bent.length)
    add('inspector.toneCurve', ...bent.flatMap((k, i) => [...(i ? [text(' · ')] : []), phrase('curve.' + k)]))
  if (mono?.isEnabled) {
    const strength = (value: number) => text(' · ' + (value * 100).toFixed())
    add('inspector.monochrome', phrase('mono.filter.' + mono.filter), ...(mono.filter === 'none' ? [] : [strength(mono.filterStrength)]))
    if (mono.highlightGrade !== undefined) add('inspector.highlightGrade', text(paperLabel(mono.highlightGrade)))
    if (mono.highlightGrade !== undefined || mono.paperGrade !== undefined)
      add(mono.highlightGrade !== undefined ? 'inspector.shadowGrade' : 'inspector.paperGrade', text(paperLabel(mono.paperGrade)))
    if (mono.toning !== 'none') add('inspector.toning', phrase('mono.toning.' + mono.toning), strength(mono.toningStrength))
    if (mono.paperWarmth) add('inspector.paperWarmth', text(signed(mono.paperWarmth * 100)))
  }
  if (r.look) add('inspector.lut', text(r.look))
  return result
}
