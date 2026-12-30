import { expect, it } from 'vitest'
import { studioText, toolSummary, translate } from '../src/i18n'

for (const [language, expected] of [
  ['en', 'Restored from the greys'],
  ['zh-Hans', '已按画面里的灰色还原'],
  ['zh-Hant', '已依畫面裡的灰色還原'],
  ['ja', '画面のグレーをもとに復元しました'],
] as const) {
  it('uses the ' + language + ' tool text including dye and cast names', () => {
    const summary = 'native fallback'
    const faded = toolSummary({ summary, summaryParts: [
      { key: 'fade.ready', arguments: [] },
      { key: 'studio.literal', arguments: [' · '] },
      { key: 'fade.lost', arguments: [''], argumentKeys: { 0: 'fade.cyan' } },
    ] }, language)
    expect(faded).toBe(expected + ' · ' + translate(language, 'fade.lost', translate(language, 'fade.cyan')))
    const pair = toolSummary({ summary, summaryParts: [
      { key: 'grey.dark', arguments: ['', '15', '0'], argumentKeys: { 0: 'grey.cast.red' } },
      { key: 'grey.comma', arguments: [] },
      { key: 'grey.light.neutral', arguments: [] },
    ] }, language)
    expect(pair).toBe(translate(language, 'grey.dark', translate(language, 'grey.cast.red'), 15, 0) +
      translate(language, 'grey.comma') + translate(language, 'grey.light.neutral'))
    expect(toolSummary({ summary, summaryParts: [{ key: 'fixedDust.looking', arguments: ['1', '4'] }] }, language))
      .toBe(translate(language, 'fixedDust.looking', 1, 4))
    expect(toolSummary({ summary, summaryParts: [{ key: 'whiteSource.empty', arguments: [] }] }, language))
      .toBe(translate(language, 'whiteSource.empty'))
    expect(toolSummary({ summary }, language)).toBe(summary)
  })
}

for (const [language, same, exposure] of [
  ['en', 'No change needed', 'Exposure'],
  ['zh-Hans', '不用调整', '曝光'],
  ['zh-Hant', '不用調整', '曝光'],
  ['ja', '調整不要', '露出'],
] as const) {
  it('localizes the Match captions and retains the measured values in ' + language, () => {
    expect(studioText([{ key: 'match.status.same', arguments: [] }], language)).toBe(same)
    expect(studioText([
      { key: 'inspector.exposure', arguments: [] },
      { key: 'studio.literal', arguments: [' +0.50 EV'] },
    ], language)).toBe(exposure + ' +0.50 EV')
    expect(toolSummary({ summary: 'native', summaryParts: [
      { key: 'match.failed', arguments: ['2'] },
      { key: 'studio.literal', arguments: [' · '] },
      { key: 'match.leftOut', arguments: ['3'] },
    ] }, language)).toBe(translate(language, 'match.failed', 2) + ' · ' + translate(language, 'match.leftOut', 3))
  })
}
