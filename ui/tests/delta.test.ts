import { expect, it } from 'vitest'
import { applyDelta } from '../src/bridge/delta'
import type { FilmAsset, StateDelta, StudioState } from '../src/bridge/generated/studio'
import { fail, get, receive, ui } from '../src/store'
import { defaults } from '../src/bridge/generated/spec'

it('applies indexed changes immutably, keeps preview dependencies, and rejects a gap', () => {
  const assets = ['first', 'second'].map((id) => ({
    id,
    adjustments: { ...defaults },
  }))
  const previous = {
    revision: 20,
    renderRevisions: { first: 4, second: 5 },
    rolls: [{ id: 'r', assets }],
    filteredAssets: ['first', 'second'],
    missingOriginals: ['first'],
    preferences: {},
    enabledCommands: [],
    metadata: {},
    selectedAssetID: 'first',
    updateFailure: 'old',
    exportJobs: [],
  } as unknown as StudioState
  receive(previous)
  const delta: StateDelta = {
    baseRevision: 20,
    reuseFilter: true,
    reuseMissing: false,
    state: {
      ...previous,
      updateFailure: undefined,
      exportJobs: [
        { failureMessage: 'source.tooLarge|🎞.tif' },
        { failureMessage: 'source.decode|bad.CR3|data error' },
      ] as StudioState['exportJobs'],
      revision: 21,
      renderRevisions: { first: 6 },
      rolls: [],
      filteredAssets: [],
      missingOriginals: [],
    },
    replacements: [
      {
        roll: 0,
        index: 1,
        asset: {
          ...previous.rolls[0].assets[1],
          rating: 4,
          adjustments: { ...defaults },
        },
      },
    ],
  }
  expect(applyDelta(previous, { ...delta, baseRevision: 19 })).toBeUndefined()
  expect(
    applyDelta(previous, {
      ...delta,
      replacements: [{ ...delta.replacements[0], index: 0 }],
    }),
  ).toBeUndefined()
  const next = applyDelta(previous, delta)!
  receive(next, delta)
  expect(next.renderRevisions).toEqual({ first: 6, second: 5 })
  expect(get().assets.get('first')).toBe(assets[0])
  expect(get().assets.get('second')?.rating).toBe(4)
  expect(get().assets.get('second')?.adjustments).toBe(assets[1].adjustments)
  expect(get().rollFor.get('first')?.assets[1].rating).toBe(4)
  expect(previous.rolls[0].assets[1].rating).toBeUndefined()
  expect(next.filteredAssets).toBe(previous.filteredAssets)
  expect(next.missingOriginals).toEqual([])
  expect(next.updateFailure).toBeUndefined()
  expect(next.exportJobs[0].failureMessage).toMatch(/🎞.tif.*(内存上限|memory limit)/)
  expect(next.exportJobs[1].failureMessage).toMatch(/(无法读取|Cannot read).*bad.CR3.*data error/)
})

it('keeps a dismissed source alert closed when its pixel RPC finishes late', () => {
  const error = new Error('source.decode|bad.tif|data error')
  fail(error)
  expect(get().error).toContain('bad.tif')
  ui({ error: undefined })
  fail(Object.assign(error, { code: 'preview_reported' }))
  expect(get().error).toBeUndefined()
})

it('updates only rolls touched by an asset delta', () => {
  const a = (id: string) => ({ id, url: id + '.tif', filename: id + '.tif', importedAt: 0, isFavorite: false, rating: 0, colorLabel: 0, isEdited: false, isConverted: false, adjustments: { ...defaults } } as unknown as FilmAsset)
  const first = a('first'), second = a('second'), third = a('third')
  const previous = {
    revision: 1000,
    renderRevisions: {},
    rolls: [
      { id: 'r1', assets: [first, second] },
      { id: 'r2', assets: [third] },
    ],
    filteredAssets: ['first', 'second', 'third'],
    missingOriginals: [],
    preferences: {},
    enabledCommands: [],
    metadata: {},
    selectedAssetID: 'first',
    exportJobs: [],
  } as unknown as StudioState
  receive(previous)
  const priorAssets = get().assets
  const priorRollFor = get().rollFor
  const priorUntouchedRoll = get().rollFor.get('third')
  const delta: StateDelta = {
    baseRevision: 1000,
    reuseFilter: true,
    reuseMissing: true,
    state: { ...previous, revision: 1001, rolls: [], filteredAssets: [], missingOriginals: [] },
    replacements: [{ roll: 0, index: 1, asset: { ...second, rating: 3 } as FilmAsset }],
  }
  const next = applyDelta(previous, delta)!
  receive(next, delta)
  expect(get().assets).toBe(priorAssets)
  expect(get().rollFor).toBe(priorRollFor)
  expect(get().assets.get('first')).toBe(first)
  expect(get().assets.get('second')?.rating).toBe(3)
  expect(get().rollFor.get('first')).toBe(get().rollFor.get('second'))
  expect(get().rollFor.get('third')).toBe(priorUntouchedRoll)
})
