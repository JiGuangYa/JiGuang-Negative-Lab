import { expect, test, type Page } from '@playwright/test'
import { load, tab } from './helpers'

/** Texts that are cut or leave their control, and controls that lie on each
    other. Names of files, rolls and films may be shortened. */
const misfits = (page: Page) => page.evaluate(() => {
  const found = new Set<string>(), root = [...document.querySelectorAll('dialog[open]')].at(-1) ?? document.body
  const visible = (x: Element) => x.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && !x.closest('[aria-hidden="true"], svg')
  const name = (x: Element) => (x.closest('[data-feature]')?.getAttribute('data-feature') ?? '') + ' “' + (x.textContent || x.getAttribute('aria-label') || '').trim().slice(0, 40) + '”'
  const range = document.createRange()
  for (const x of root.querySelectorAll<HTMLElement>('*')) {
    const text = [...x.childNodes].filter((n) => n.nodeType === 3 && n.textContent!.trim())
    if (!text.length || !visible(x)) continue
    const style = getComputedStyle(x)
    // In the smallest window the narrow sidebar shortens its rows as well.
    const shortened = x.closest('[data-feature="library.roll"]') || (innerWidth < 1000 && x.closest('[data-feature^="library."]'))
    if (style.overflowX !== 'visible' && x.scrollWidth > x.clientWidth + 1 && !shortened) found.add('cut: ' + name(x))
    const control = x.closest<HTMLElement>('button, [role="tab"], label')
    if (!control || style.overflowX !== 'visible') continue
    const box = control.getBoundingClientRect()
    for (const node of text) {
      range.selectNodeContents(node)
      const r = range.getBoundingClientRect()
      if (r.right > box.right + 1.5 || r.left < box.left - 1.5) found.add('outside: ' + name(x))
    }
  }
  // A control wider than the panel it stands in.
  for (const x of root.querySelectorAll<HTMLElement>('button, input, select, small, label')) {
    const panel = x.closest('dialog, aside, section')
    if (panel && visible(x) && x.getBoundingClientRect().right > panel.getBoundingClientRect().right + 1.5) found.add('leaves the panel: ' + name(x))
  }
  // Neighbours only: menus and tools float over the rest on purpose.
  const controls = [...root.querySelectorAll<HTMLElement>('button, input, select, small, label')].filter(visible)
  for (const a of controls) for (const b of controls) {
    if (a === b || a.contains(b) || b.contains(a) || !(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING)) continue
    if (a.parentElement !== b.parentElement && a.parentElement !== b.parentElement?.parentElement && a.parentElement?.parentElement !== b.parentElement) continue
    const p = a.getBoundingClientRect(), q = b.getBoundingClientRect()
    if (Math.min(p.right, q.right) - Math.max(p.left, q.left) > 2 && Math.min(p.bottom, q.bottom) - Math.max(p.top, q.top) > 2)
      found.add(`overlap: ${name(a)} and ${name(b)}`)
  }
  return [...found]
})

for (const lang of ['zh-Hans', 'en', 'zh-Hant', 'ja'])
  test(`texts fit in ${lang}`, async ({ page }) => {
    const all: Record<string, string[]> = {}
    for (const [width, height, query] of [[980, 680, ''], [1440, 900, ''], [1440, 900, '&text=larger']] as const) {
      const known = new Set<string>()
      const look = async (place: string) => {
        const list = (await misfits(page)).filter((x) => !known.has(x))
        list.forEach((x) => known.add(x))
        if (list.length) all[`${width}${query} ${place}`] = list
      }
      await page.setViewportSize({ width, height })
      await load(page, 'lang=' + lang + query)
      for (const name of ['develop', 'color', 'local', 'frame', 'info']) { await tab(page, name); await look(name) }
      const menus = page.locator('nav button')
      await menus.first().click()
      for (let i = 0; i < 7; i++) { await menus.nth(i).hover(); await look('menu ' + i) }
      await page.keyboard.press('Escape')
      for (const sheet of ['settings', 'export', 'queue']) {
        await load(page, `lang=${lang}&${sheet}${query}`)
        await look(sheet)
        if (sheet === 'settings') for (const i of [1, 2]) { await page.locator('dialog [role="tab"]').nth(i).click(); await look('settings ' + i) }
      }
    }
    expect(all).toEqual({})
  })
