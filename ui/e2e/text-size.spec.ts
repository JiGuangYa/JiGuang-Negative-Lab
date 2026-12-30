import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, tab } from './helpers'

const shots = process.env.JNL_SHOTS
const picture = async (page: Page, name: string) => {
  if (shots) await page.screenshot({ path: shots + '/' + name + '.png', animations: 'disabled' })
}
type Size = 'standard' | 'large' | 'larger'
async function choose(page: Page, size: Size) {
  await click(page, 'shell.settings')
  await feature(page, 'settings.text-size').selectOption(size)
  await page.getByRole('dialog').locator('footer button').last().click()
  await expect(page.getByRole('dialog')).toHaveCount(0)
}
/** Text that a box around it cuts off, or that leaves its button. A list that
 * scrolls is no such box, and neither is one that ends in "…" on purpose. */
const cut = (page: Page, root = 'body') =>
  page.evaluate((root) => {
    const found = new Set<string>()
    const walker = document.createTreeWalker(document.querySelector(root)!, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const el = node.parentElement!, text = node.textContent!.trim()
      if (!text || el.closest('select, option, svg, title, style, [inert], .sr') || !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue
      const range = document.createRange()
      range.selectNodeContents(node)
      const box = range.getBoundingClientRect()
      if (box.width < 2 || box.height < 2) continue
      for (let at: Element | null = el; at && at !== document.body; at = at.parentElement) {
        const style = getComputedStyle(at), outer = at.getBoundingClientRect()
        if (outer.width < 2 || outer.height < 2 || style.textOverflow === 'ellipsis' || style.position === 'fixed') break
        const scrolls = /auto|scroll/, clips = /hidden|clip/
        if (scrolls.test(style.overflowY + style.overflowX)) break
        const wide = box.right > outer.right + 1 || box.left < outer.left - 1,
          high = box.bottom > outer.bottom + 2 || box.top < outer.top - 2,
          button = at.matches('button, label, dd, dt, td, th')
        if ((wide && (button || clips.test(style.overflowX))) || (high && (at.matches('button') || clips.test(style.overflowY)))) {
          found.add(text.slice(0, 40) + ' in ' + (at.closest('[data-feature]')?.getAttribute('data-feature') ?? at.className))
          break
        }
      }
    }
    return [...found].sort()
  }, root)

for (const lang of ['zh', 'en', 'zh-Hant', 'ja'])
  test('every label of the inspector and the lists fits at 1280 x 800, ' + lang, async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 })
    await load(page, lang === 'zh' ? '' : 'lang=' + lang)
    const tabs = ['develop', 'color', 'local', 'frame', 'info']
    const before = new Map<string, string[]>()
    for (const name of tabs) {
      await tab(page, name)
      before.set(name, await cut(page))
    }
    for (const size of ['large', 'larger'] as const) {
      await choose(page, size)
      for (const name of tabs) {
        await tab(page, name)
        await picture(page, `text-${size}-${name}-${lang}`)
        const known = before.get(name)!
        expect.soft((await cut(page)).filter((x) => !known.includes(x)), size + ' ' + name).toEqual([])
      }
      // The photo keeps a place of its own.
      expect((await page.locator('main').boundingBox())!.width).toBeGreaterThan(280)
      expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(1280)
    }
  })

test('the setting is kept, and Windows may ask for more', async ({ page }) => {
  await load(page)
  const height = () => page.locator('h1').first().evaluate((el) => parseFloat(getComputedStyle(el).fontSize))
  const standard = await height()
  await click(page, 'shell.settings')
  const size = feature(page, 'settings.text-size')
  await expect(size).toHaveValue('standard')
  await size.selectOption('larger')
  await expect.poll(height).toBeCloseTo(standard * 1.3, 1)
  await picture(page, 'text-settings')
  await size.selectOption('standard')
  await expect.poll(height).toBeCloseTo(standard, 1)
  const system = (systemText: number) =>
    page.evaluate(async ([path, systemText]) => (await import(path as string)).ui({ systemText }), ['/src/store.ts', systemText] as const)
  await system(1.2)
  await expect.poll(height).toBeCloseTo(standard * 1.2, 1)
  await expect(page.getByText(/Windows 的文字大小更大|Windows is set to a larger/)).toBeVisible()
  // As far as the panels can show it.
  await system(2.25)
  await expect.poll(height).toBeCloseTo(standard * 1.3, 1)
  await size.selectOption('large')
  await system(1)
  await expect.poll(height).toBeCloseTo(standard * 1.15, 1)
  await expect(page.getByText(/Windows 的文字大小更大|Windows is set to a larger/)).toHaveCount(0)
})

test('the edge of a panel follows the pointer at every text size', async ({ page }) => {
  await load(page)
  await choose(page, 'larger')
  const handle = page.locator('aside:has([data-feature="shell.settings"]) [data-feature="workspace.resize"]')
  const start = (await handle.boundingBox())!
  await page.mouse.move(start.x + 3, 400)
  await page.mouse.down()
  await page.mouse.move(start.x + 43, 400, { steps: 8 })
  await page.mouse.up()
  expect(Math.abs((await handle.boundingBox())!.x - start.x - 40)).toBeLessThan(2)
})
