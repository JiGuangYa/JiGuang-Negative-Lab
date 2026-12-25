import { expect, test } from 'vitest'
import { rank } from '../src/palette'

// The same table stands in PaletteSearchTests.swift.
test.each<[string, string, number | undefined]>([
  ['export', 'Export current photo', 0], ['contact', 'Export contact sheet', 1], ['port', 'Export current photo', 2],
  ['ecs', 'Export contact sheet', 4], ['xcs', 'Export contact sheet', undefined], ['sheet export', 'Export contact sheet', 3],
  ['去色罩', '去色罩', 0], ['色罩', '批量去色罩', 2], ['批罩', '批量去色罩', 4], ['罩批', '批量去色罩', undefined],
  ['胶片', 'Gold 胶片', 1], ['CAFE', 'Café', 0], ['ＫＯＤＡＫ', 'Kodak Gold', 0], ['', 'Anything', 0], ['e', 'Reset', 2],
])('%s in %s', (text, name, value) => expect(rank(text, name)).toBe(value))

test('details come after the name', () => {
  const details = ['Kodak Portra 400', '2024-04-02']
  expect(rank('portra 2024', 'Kyoto', details)).toBe(3)
  expect(rank('portra 2023', 'Kyoto', details)).toBeUndefined()
})
