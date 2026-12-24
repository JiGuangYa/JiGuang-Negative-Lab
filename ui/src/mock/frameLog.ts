import { recordFields } from '../bridge/generated/spec'
import type { FilmRoll, FrameLogRow, FrameRecord, FrameRecordField } from '../bridge/generated/studio'

/** The usual ways to write a note. Studio understands many more. */
export function parse(field: FrameRecordField, text: string): Partial<FrameRecord> | undefined {
  const value = text.trim()
  switch (field) {
    case 'number':
      return value && !/^\d+[a-z]?$/i.test(value) ? undefined : { number: value.toUpperCase() || undefined }
    case 'date':
      return value && !/^\d{4}-\d\d-\d\d( \d\d:\d\d)?$/.test(value) ? undefined : { exposedAt: value || undefined }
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
    : (field === 'date' ? record?.exposedAt : record?.[field]) ?? ''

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
