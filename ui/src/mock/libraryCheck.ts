import type { FilmRoll, LibraryCheckItem, LibraryCheckReport, StudioCommand, StudioState } from '../bridge/generated/studio'
import { id } from './library'

/** Isolated browser demonstration. No picker, file access or persistent writes. */
export function mockCheck(query: URLSearchParams, state: () => StudioState, patch: (update: Partial<StudioState>) => void) {
  let snapshot: FilmRoll[] | undefined
  let hold = query.get('checkup') === 'hold'
  const targets = new Map<string, { change: string; value: string }>()
  const blocked = () => !!(state().protection || state().interruptedImport || state().batch || state().archive.pending)
  return (command: Extract<StudioCommand, { type: 'libraryCheck' }>): Partial<StudioState> | void => {
    const s = state(), prior = s.libraryCheck
    if (command.action === 'start') {
      const report: LibraryCheckReport = {
        id: id(), phase: 'checking', completed: 0, total: 0, items: [], blocked: blocked(),
      }
      snapshot = s.rolls
      targets.clear()
      patch({ libraryCheck: report })
      if (hold) { hold = false; return }
      requestAnimationFrame(() => {
        const current = state().libraryCheck
        if (current?.id !== report.id || current.phase !== 'checking') return
        const items: LibraryCheckItem[] = []
        for (const r of s.rolls.filter((r) => !r.removedAt)) {
          for (const asset of r.assets.filter((a) => !a.trashedAt)) {
            const item = { path: asset.url, roll: r.name }
            const full = command.checksums && !asset.isLocked
            const offer = (row: LibraryCheckItem) => {
              if (row.change && row.value) targets.set(asset.id, { change: row.change, value: row.value })
              items.push(row)
            }
            if (asset.originalFileInfo?.modifiedAt === 810000000) {
              offer({ ...item, kind: 'metadata', change: full ? 'refresh' : undefined,
                value: full ? '2026-09-02 → 2026-09-03' : undefined })
            }
            if (s.missingOriginals.includes(asset.id)) items.push({ ...item, kind: 'missing' })
            else if (!asset.filename) {
              offer({ ...item, kind: 'blank', change: full ? 'filename' : undefined, value: asset.url.split('/').pop() })
            } else if (asset.sourceSHA256 && command.checksums) {
              items.push({ ...item, kind: 'verified', value: asset.sourceSHA256 })
            } else {
              offer({ ...item, kind: 'unknown', change: full ? 'baseline' : undefined,
                value: full ? asset.id.replaceAll('-', '').repeat(2) : undefined })
            }
          }
          if (r.id === command.rollID) items.push({ kind: 'candidate', path: (r.sourceFolder ?? '') + 'Extra.tif', roll: r.name })
        }
        patch({ libraryCheck: { ...report, phase: 'ready', items, completed: items.length, total: items.length } })
      })
      return
    }
    if (!prior || prior.id !== command.id) return
    if (command.action === 'close') return patch({ libraryCheck: undefined })
    if (command.action === 'cancel') return patch({ libraryCheck: { ...prior, phase: 'cancelled', items: [] } })
    if (prior.phase !== 'ready' || prior.blocked || !command.change) return
    if (blocked() || snapshot !== s.rolls) return patch({ libraryCheck: { ...prior, phase: 'stale', items: [] } })
    if (query.get('checkup') === 'fail') return patch({ libraryCheck: { ...prior, phase: 'failed', items: [] } })
    if (!prior.items.some((row) => row.change === command.change)) return
    return {
      libraryCheck: { ...prior, phase: 'saved', items: [], backup: 'D:\\Library\\Backups\\Before-check-' + prior.id },
      rolls: s.rolls.map((r) => r.removedAt ? r : {
        ...r, assets: r.assets.map((a) => {
          const target = targets.get(a.id)
          if (!target || target.change !== command.change || a.trashedAt || a.isLocked) return a
          if (command.change === 'refresh') return { ...a, originalFileInfo: { ...a.originalFileInfo!, modifiedAt: 810086400 } }
          return command.change === 'filename' ? { ...a, filename: target.value } : { ...a, sourceSHA256: target.value }
        }),
      }),
    }
  }
}
