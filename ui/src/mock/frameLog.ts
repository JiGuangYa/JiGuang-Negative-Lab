import { recordFields } from '../bridge/generated/spec'
import type { FilmRoll, FrameImportPreview, FrameLogCommand, FrameLogRow, FrameRecord, FrameRecordField } from '../bridge/generated/studio'

/** The usual ways to write a note. Studio understands many more. */
export function parse(field: FrameRecordField, text: string): Partial<FrameRecord> | undefined {
  const value = text.trim()
  switch (field) {
    case 'number':
      return value && !/^\d+[a-z]?$/i.test(value) ? undefined : { number: value.toUpperCase() || undefined }
    case 'date':
      return value && !/^\d{4}-\d\d-\d\d( \d\d:\d\d)?$/.test(value) ? undefined : { exposedAt: value || undefined }
    case 'place':
      return { place: value || undefined, trackPlace: undefined }
    case 'aperture': {
      const stop = Number(value.replace(/^f\/?/i, ''))
      return value && !(stop > 0) ? undefined : { aperture: value ? stop : undefined }
    }
    case 'shutter': {
      const [, dial, seconds] = /^(?:1\/)?(\d+)$|^(\d+(?:\.\d+)?)\s?["s]$/.exec(value) ?? []
      return value && !dial && !seconds ? undefined : { shutter: dial ? '1/' + dial : seconds ? seconds + ' s' : undefined }
    }
    default:
      return { [field]: value || undefined }
  }
}

export const text = (record: FrameRecord | undefined, field: FrameRecordField) =>
  field === 'aperture'
    ? record?.aperture ? 'f/' + record.aperture : ''
    : (field === 'date' ? record?.exposedAt : field === 'place' ? record?.place ?? record?.trackPlace : record?.[field]) ?? ''

export function recordState(record: FrameRecord | undefined, iso?: number) {
  const seconds = record?.shutter?.startsWith('1/') ? 1 / +record.shutter.slice(2) : parseFloat(record?.shutter ?? '')
  const value = iso && record?.aperture && seconds
    ? Math.log2(record.aperture ** 2 / seconds) - Math.log2(iso / 100)
    : undefined
  return {
    values: recordFields.map((field) => text(record, field)),
    exposureValue: value === undefined ? undefined : 'EV ' + Math.round(value * 10) / 10,
  }
}

export const exposures = (roll: FilmRoll) => {
  const seen = new Set<string>()
  return roll.assets.filter((a) => {
    const family = a.copyOf ?? a.id
    return !a.trashedAt && !seen.has(family) && seen.add(family)
  })
}

export const rows = (roll: FilmRoll): FrameLogRow[] =>
  exposures(roll).map((a, index) => ({
    id: a.id,
    position: index + 1,
    filename: a.filename,
    values: recordFields.map((field) => text(a.record, field)),
  }))

export const order = (number: string) =>
  number === '00' ? -1 : parseInt(number) + (number.replace(/\d+/, '') ? 0.5 : 0)

/** As with the mock CSV picker, never open a user's file. Simulate three
 * observations in a synthetic local track, one without a place name. */
const track = [
  ['2096-03-01T01:00:03Z', 'Test・試験, %1$@ & <北>'],
  ['2096-03-01T01:01:20Z', '0.001, -0.002'],
  ['2096-03-01T01:02:00Z', 'Test “C”'],
]

export class MockTrack {
  private offset = 0
  private overwrite = false
  private leftOut = new Set<string>()
  private signature: string

  constructor(roll: FilmRoll, selection: Set<string>) {
    this.signature = this.key(roll, selection)
  }

  private key(roll: FilmRoll, selection: Set<string>) {
    return JSON.stringify([rows(roll), roll.assets.map((a) => a.isLocked), [...selection]])
  }

  current(roll: FilmRoll, selection: Set<string>) {
    return this.signature === this.key(roll, selection)
  }

  review(roll: FilmRoll, selection: Set<string>, c: FrameLogCommand): FrameImportPreview {
    if (c.offset !== undefined && Number.isInteger(c.offset) && Math.abs(c.offset) <= 840) {
      this.offset = c.offset
      this.overwrite = false
    }
    if (c.overwrite !== undefined) this.overwrite = c.overwrite
    if (c.id && !this.leftOut.delete(c.id)) this.leftOut.add(c.id)
    const p: FrameImportPreview = {
      id: crypto.randomUUID(), filename: 'Test-track.gpx', offset: this.offset, offsetLimit: 840, overwrite: this.overwrite,
      matches: [], changed: 0, filled: 0, replaced: 0, invalid: 0, missing: 0, ambiguous: 0,
      unmatched: 0, locked: 0, excluded: 0, unchanged: 0,
    }
    const list = exposures(roll)
    const times = new Map<string, number>()
    const locked = new Set(roll.assets.filter((a) => !a.trashedAt && a.isLocked).map((a) => a.copyOf ?? a.id))
    const chosen = new Set(roll.assets.filter((a) => selection.has(a.id)).map((a) => a.copyOf ?? a.id))
    for (const { record } of list) {
      const time = record?.exposedAt
      if (time) times.set(time, (times.get(time) ?? 0) + 1)
    }
    for (const [index, a] of list.entries()) {
      if (selection.size > 1 && !chosen.has(a.copyOf ?? a.id)) { p.excluded++; continue }
      if (locked.has(a.copyOf ?? a.id)) { p.locked++; continue }
      const time = a.record?.exposedAt
      if (time?.length !== 16) { p.missing++; continue }
      if (times.get(time) !== 1) { p.ambiguous++; continue }
      const point = track.find(([iso]) =>
        new Date(Date.parse(iso) + this.offset * 60000).toISOString().slice(0, 16).replace('T', ' ') === time)
      if (!point) { p.unmatched++; continue }
      const before = text(a.record, 'place'), [sourceTime, after] = point
      if (before === after) { p.unchanged++; continue }
      const enabled = !before || p.overwrite, selected = enabled && !this.leftOut.has(a.id)
      if (this.leftOut.has(a.id)) p.excluded++
      if (selected) {
        p.changed++
        if (before) p.replaced++
        else p.filled++
      }
      p.matches.push({
        id: a.id, number: a.record?.number ?? String(index + 1), filename: a.filename, wallTime: time,
        sourceTime, changes: [{ field: 'place', before, after }], selected, enabled,
      })
    }
    return p
  }
}
