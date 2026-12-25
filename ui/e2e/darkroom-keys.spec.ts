import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, submenu, tab } from './helpers'

// Developing with the keyboard, frame after frame.
const status = (page: Page) => feature(page, 'preview.status')
const value = (page: Page, id: string) => feature(page, 'inspector.develop.' + id).locator('input[type=number]')
async function set(page: Page, id: string, to: string) {
  await value(page, id).fill(to)
  await value(page, id).press('Enter')
  await value(page, id).blur()
}

test('V uses the last adjustments on the photo in front, however many were looked at', async ({ page }) => {
  await load(page)
  const first = (await status(page).textContent())!.split('· ')[1]
  const start = await value(page, 'exposure').inputValue()
  await page.keyboard.press('v')
  await expect(value(page, 'exposure')).toHaveValue(start)
  await set(page, 'exposure', '0.75')
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowRight')
  await expect(status(page)).not.toContainText(first)
  await expect(value(page, 'exposure')).not.toHaveValue(/0\.75/)
  await page.locator('nav button').nth(1).click()
  await expect(feature(page, 'edit.reuse')).toContainText(first)
  await page.keyboard.press('Escape')
  await page.keyboard.press('v')
  await expect(value(page, 'exposure')).toHaveValue(/0\.75/)
  await expect(page.getByRole('status').filter({ hasText: '已沿用' })).toContainText(first)
  await page.keyboard.press('Control+z')
  await expect(value(page, 'exposure')).not.toHaveValue(/0\.75/)
  // The chord does the same.
  await page.keyboard.press('Control+Alt+v')
  await expect(value(page, 'exposure')).toHaveValue(/0\.75/)
})

test('K turns the letters into the keys of a lab printer', async ({ page }) => {
  await load(page)
  const read = async (id: string) => +(await value(page, id).inputValue())
  const legend = page.locator('section', { has: feature(page, 'edit.printer-keys') })
  const start = await read('exposure'), contrast = await read('contrast')
  await page.keyboard.press('k')
  await expect(legend).toBeVisible()
  await page.keyboard.press('q')
  await expect.poll(() => read('exposure')).toBeCloseTo(start + 0.15, 2)
  await expect(legend.locator('output[data-changed]')).toHaveAttribute('aria-label', '曝光')
  await page.keyboard.press('Shift+A')
  await expect.poll(() => read('exposure')).toBeCloseTo(start + 0.1, 2)
  await page.keyboard.press('w')
  await expect.poll(() => read('contrast')).toBeCloseTo(contrast + 0.06, 2)
  // A click on a key is the same step.
  await legend.locator('[data-key="fineTune.contrast.down"]').click()
  await expect.poll(() => read('contrast')).toBeCloseTo(contrast, 2)
  await page.keyboard.press('Control+z')
  await expect.poll(() => read('contrast')).toBeCloseTo(contrast + 0.06, 2)
  // The next photo keeps the mode.
  const name = await status(page).textContent()
  await page.keyboard.press('ArrowRight')
  await expect(status(page)).not.toHaveText(name!)
  await expect(legend).toBeVisible()
  await expect(legend.locator('output[data-changed]')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(legend).toHaveCount(0)
  const before = await read('exposure')
  // The letter is the dust brush again.
  await page.keyboard.press('q')
  await expect(feature(page, 'heal.contrast')).toBeVisible()
  await page.keyboard.press('Escape')
  await tab(page, 'develop')
  expect(await read('exposure')).toBe(before)
})

test('a held printer key is one undo step and says when it reached the end', async ({ page }) => {
  await load(page)
  const start = await value(page, 'exposure').inputValue()
  await page.keyboard.press('k')
  await page.keyboard.down('q')
  await expect(async () => {
    await page.keyboard.down('q')
    await expect(page.locator('output[data-limit]')).toBeVisible({ timeout: 60 })
  }).toPass({ timeout: 20000, intervals: [40] })
  await page.keyboard.up('q')
  await expect(value(page, 'exposure')).toHaveValue(/^2(\.0+)?$/)
  await page.keyboard.press('Control+z')
  await expect(value(page, 'exposure')).toHaveValue(start)
})

test('printer keys stay out of text, sheets and the tools', async ({ page }) => {
  await load(page)
  await page.keyboard.press('k')
  const start = await value(page, 'exposure').inputValue()
  await feature(page, 'workspace.search').click()
  await page.keyboard.type('qa')
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Delete')
  await page.keyboard.press('Escape')
  await page.locator('nav').first().click({ position: { x: 2, y: 2 } })
  await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur())
  await expect(value(page, 'exposure')).toHaveValue(start)
  await page.keyboard.press('Control+,')
  await expect(page.locator('dialog[open]')).toBeVisible()
  await page.keyboard.press('q')
  await page.keyboard.press('Escape')
  await expect(page.locator('dialog[open]')).toHaveCount(0)
  await expect(value(page, 'exposure')).toHaveValue(start)
  // While cropping the letters belong to the crop.
  await click(page, 'inspector.frame.crop')
  await expect(feature(page, 'edit.printer-keys')).toHaveCount(0)
})

test('the fine tuning menu takes the same steps', async ({ page }) => {
  await load(page)
  const start = +(await value(page, 'temperature').inputValue())
  await page.locator('nav button').nth(5).click()
  await submenu(page, 'fineTune').click()
  await click(page, 'fineTune.temperature.up')
  await expect.poll(async () => +(await value(page, 'temperature').inputValue())).toBe(start + 150)
  await expect(page.getByRole('status').filter({ hasText: '色温' })).toBeVisible()
})
