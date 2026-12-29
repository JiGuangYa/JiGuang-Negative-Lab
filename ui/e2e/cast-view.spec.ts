import AxeBuilder from '@axe-core/playwright'
import { expect, test, type Page } from '@playwright/test'
import { auditWithClock, click, feature, load, runWithFrames, tab } from './helpers'

const badge = (page: Page) => feature(page, 'preview.cast-reading')
const layer = (page: Page) => page.locator('[data-feature="preview.clipping"][data-cast] canvas')
/** The widest gap between two channels anywhere in the middle row. */
const spread = (page: Page, magnified: boolean) =>
  page.evaluate((magnified) => {
    const layer = document.querySelector('[data-feature="preview.clipping"]')!,
      canvas = (magnified ? layer.querySelector('canvas') : layer.previousElementSibling) as HTMLCanvasElement,
      { data } = canvas.getContext('2d')!.getImageData(0, canvas.height >> 1, canvas.width, 1)
    let sum = 0
    for (let i = 0; i < data.length; i += 4) sum += Math.max(data[i], data[i + 1], data[i + 2]) - Math.min(data[i], data[i + 1], data[i + 2])
    return sum
  }, magnified)

test('G keeps the magnified cast on, a held G only shows it', async ({ page }) => {
  await load(page, '', 'paused')
  const plain = await spread(page, false)
  await page.keyboard.press('g')
  await expect(badge(page)).toContainText('偏色 ×4')
  await expect(badge(page)).toContainText(/暗 .* · 中 .* · 亮|没有足够的灰色/)
  await expect(layer(page)).toBeVisible()
  expect(await spread(page, true)).not.toBe(plain)
  expect(await spread(page, false)).toBe(plain)
  const { violations } = await auditWithClock(page, new AxeBuilder({ page }))
  expect(violations.map((v) => [v.id, v.nodes.map((n) => n.target)])).toEqual([])
  await page.keyboard.press('g')
  await expect(badge(page)).toHaveCount(0)
  await page.keyboard.down('g')
  await expect(badge(page)).toBeVisible()
  await page.clock.runFor(420)
  await page.keyboard.up('g')
  await expect(badge(page)).toHaveCount(0)
  // The key goes up in another window.
  await page.keyboard.down('g')
  await expect(badge(page)).toBeVisible()
  await page.evaluate(() => window.dispatchEvent(new Event('blur')))
  await expect(badge(page)).toHaveCount(0)
  await page.keyboard.up('g')
})

test('the magnified cast follows the sliders and the test strip, and ends with a comparison', async ({ page }) => {
  await load(page, '', 'paused')
  await click(page, 'preview.cast')
  await expect(feature(page, 'preview.cast')).toHaveAttribute('aria-pressed', 'true')
  const before = await badge(page).textContent()
  const tint = feature(page, 'inspector.develop.tint').locator('input[type=number]')
  await tint.fill('40')
  await tint.press('Enter')
  const changed = expect.poll(() => badge(page).textContent()).not.toBe(before)
  await runWithFrames(page, changed)
  await page.keyboard.press('t')
  await expect(badge(page)).toBeVisible()
  await expect(page.locator('button[tabindex] canvas[data-cast]').first()).toBeVisible()
  await page.keyboard.press('Escape')
  await page.keyboard.press('y')
  await expect(feature(page, 'compare.stage')).toBeVisible()
  await expect(badge(page)).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(feature(page, 'compare.stage')).toHaveCount(0)
  await expect(badge(page)).toHaveCount(0)
  await page.keyboard.press('g')
  await page.clock.resume() // The preview behind the comparison can finish drawing.
  await badge(page).getByRole('button').click()
  await expect(badge(page)).toHaveCount(0)
})

test('black and white has no cast to magnify', async ({ page }) => {
  await load(page, '', 'paused')
  await tab(page, 'color')
  await click(page, 'inspector.color.mono')
  await tab(page, 'develop')
  await expect(feature(page, 'preview.cast')).toBeDisabled()
  await page.keyboard.press('g')
  await expect(badge(page)).toHaveCount(0)
})
