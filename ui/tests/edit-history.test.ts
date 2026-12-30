import { expect, it, vi } from 'vitest'
import { Client } from '../src/bridge/client'
import { editTitles } from '../src/bridge/generated/spec'
import { studioText, translate } from '../src/i18n'
import { mock } from '../src/mock/studio'

for (const [lang, fade, exposure, album] of [
  ['en', 'Restore faded colour', 'Exposure', 'Album'],
  ['zh-Hans', '还原褪色', '曝光', '相簿'],
  ['zh-Hant', '還原褪色', '曝光', '相簿'],
  ['ja', '退色を復元', '露出', 'アルバム'],
] as const) {
  it('uses the shared catalog for edit titles, arguments and album suggestions in ' + lang, () => {
    const text = (key: string, ...values: string[]) => studioText([{ key, arguments: values }], lang)
    for (const key of Object.values(editTitles)) {
      const label = text(key, '3')
      expect(label.length).toBeGreaterThan(0)
      expect(label).not.toMatch(/%@|undefined|source\./)
      if (lang === 'en') expect(label).not.toMatch(/\p{Script=Han}/u)
    }
    expect(text('command.restoreFade')).toBe(fade)
    expect(text('inspector.exposure')).toBe(exposure)
    expect(text(editTitles.rate, '4')).toContain('4')
    const green = { key: editTitles.colorLabel, arguments: [''], argumentKeys: { 0: 'green' } }
    expect(studioText([green], lang)).toContain(translate(lang, 'green'))
    expect(studioText([{ key: 'studio.photoAlbumName', arguments: [] }, { key: 'studio.literal', arguments: [' 2'] }], lang))
      .toBe(album + ' 2')
    for (const name of ['studio.photoAlbumName', '还原褪色', 'source.曝光', '「%@」 %1$@ $&']) {
      const step = [{ key: 'history.newSmartAlbum', arguments: [] }, { key: 'studio.literal', arguments: [' · ' + name] }]
      const title = studioText(step, lang)
      expect(title).toBe(translate(lang, 'history.newSmartAlbum') + ' · ' + name)
      expect(translate(lang, 'history.undo', title)).toContain(name)
      expect(studioText([{ key: 'studio.redone', arguments: [] }, ...step], lang)).toContain(title)
    }
  })
}

it('names gestures and marks and keeps the current action across the 200-step boundary', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  const read = () => client.invoke('studio.state', {})
  const id = (await read()).selectedAssetID!
  for (const exposure of [0.25, 0.5]) {
    await client.invoke('studio.command', { type: 'adjust', id, values: { exposure }, group: 'one' })
  }
  const state = await read()
  expect(state.editHistory).toHaveLength(1)
  expect(studioText(state.undoTarget!, 'en')).toBe('Exposure')
  await client.invoke('studio.command', { type: 'mark', value: { colorLabel: 4 } })
  expect(studioText((await read()).undoTarget!, 'en')).toContain('Green')
  for (let i = 0; i < 201; i++) {
    await client.invoke('studio.command', { type: 'mark', value: { rating: (i % 5) + 1 } })
  }
  const steps = (await read()).editHistory!
  expect(steps).toHaveLength(200)
  await client.invoke('studio.command', { type: 'jumpToStep', id: steps[0].id })
  expect((await read()).redoTarget).toEqual(steps[1].nameParts)
  await client.invoke('studio.command', { type: 'mark', value: { isFavorite: true } })
  const branch = await read()
  expect(branch.editHistory).toHaveLength(2)
  expect(branch.canRedo).toBe(false)
  expect(branch.redoTarget).toBeUndefined()
})
