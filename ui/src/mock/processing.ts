import { colourProcesses, processingFields } from '../bridge/generated/spec'
import { pushes } from '../bridge/helpers'
import type { FilmRoll, ProcessingField, ProcessingRecord } from '../bridge/generated/studio'

/** The usual ways to write an entry. Studio understands many more. */
export function read(field: ProcessingField, text: string): string | undefined {
  const value = text.trim()
  if (!value || field === 'sleeve' || field === 'developer' || field === 'lab') return value
  if (field === 'process') {
    const bare = (text: string) => text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, '').replace('ii', '2')
    return colourProcesses.find((p) => bare(p) === bare(value)) ?? value
  }
  if (field === 'date') return /^\d{4}-\d\d-\d\d$/.test(value) ? value : undefined
  if (field === 'time') {
    const [, minutes, rest] = /^(\d+):([0-5]\d)$/.exec(value) ?? []
    const seconds = minutes ? +minutes * 60 + +rest : Math.round(+value * 60)
    return seconds > 0 ? Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0') : undefined
  }
  if (field === 'temperature') {
    const [, number, unit] = /^(\d+(?:\.\d+)?)\s*°?\s*([cf]?)$/i.exec(value) ?? []
    if (!number) return
    const celsius = unit.toLowerCase() === 'f' || (!unit && +number > 60) ? (+number - 32) / 1.8 : +number
    return celsius >= 1 && celsius <= 60 ? Math.round(celsius * 10) / 10 + ' °C' : undefined
  }
  const push = value.replace('−', '-')
  return pushes.find((p) => p === push || p === '+' + push)
}

export function set(record: ProcessingRecord | undefined, field: ProcessingField, value: string) {
  const next = { ...record, [field]: value || undefined }
  return processingFields.some((f) => next[f]) ? next : undefined
}

export const filled = (record: ProcessingRecord | undefined, other: ProcessingRecord) =>
  processingFields.reduce((r, f) => (f === 'sleeve' || r?.[f] || !other[f] ? r : set(r, f, other[f]!)), record)

export function source(rolls: FilmRoll[], id?: string) {
  const index = rolls.findIndex((r) => r.id === id)
  const known = rolls.slice(0, Math.max(0, index)).findLast((r) => !r.removedAt && r.processing && filled(undefined, r.processing))
  return known && filled(rolls[index].processing, known.processing!) !== rolls[index].processing ? known : undefined
}
