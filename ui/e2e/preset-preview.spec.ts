import AxeBuilder from '@axe-core/playwright'
import { expect, test, type Page } from '@playwright/test'
import { auditWithClock, click, feature, load, runWithFrames } from './helpers'

const row = (page: Page, index: number) => page.locator('[data-preset]').nth(index)
const overlay = (page: Page) => page.locator('canvas[data-preset-shown]')
const exposure = (page: Page) => feature(page, 'inspector.develop.exposure').locator('input[type=number]').inputValue()
const canUndo = (page: Page) => feature(page, 'edit.undo').isEnabled()
async function shows(page: Page, index: number) {
  const id = (await row(page, index).getAttribute('data-preset'))!
  await expect(page.locator(`canvas[data-preset-shown="${id}"]`)).toBeVisible()
}

test('pointing at a preset shows it and changes nothing', async ({ page }) => {
  await load(page, '', 'paused')
  const start = await exposure(page), undo = await canUndo(page)
  await click(page, 'preset.choose')
  await expect(page.locator('[data-preset] canvas[data-ready]')).toHaveCount(5)
  await expect(overlay(page)).toHaveCount(0)
  // A menu floats above the landmarks of the page.
  const { violations } = await auditWithClock(page, new AxeBuilder({ page }).disableRules('region'))
  expect(violations.map((v) => [v.id, v.nodes.map((n) => n.target)])).toEqual([])
  await row(page, 2).hover()
  await runWithFrames(page, shows(page, 2))
  await expect(page.locator('main [data-feature="preset.preview"]')).toContainText('预设预览')
  // Passing quickly over several shows only the last.
  await row(page, 1).hover()
  await row(page, 3).hover()
  await runWithFrames(page, shows(page, 3))
  expect(await exposure(page)).toBe(start)
  expect(await canUndo(page)).toBe(undo)
  await page.mouse.move(300, 300)
  await expect(overlay(page)).toHaveCount(0)
  await row(page, 1).hover()
  await runWithFrames(page, shows(page, 1))
  await page.clock.resume()
  await page.keyboard.press('Escape')
  await expect(row(page, 0)).toHaveCount(0)
  await expect(overlay(page)).toHaveCount(0)
  expect(await exposure(page)).toBe(start)
  await expect(feature(page, 'preset.choose')).toBeFocused()
})

test('the arrow keys look and Enter applies in one step', async ({ page }) => {
  await load(page)
  const start = await exposure(page)
  await feature(page, 'preset.choose').focus()
  await page.keyboard.press('Enter')
  await expect(row(page, 0)).toBeVisible()
  await page.keyboard.press('Home')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  await expect(row(page, 2)).toBeFocused()
  await shows(page, 2)
  await page.keyboard.press('Enter')
  await expect(row(page, 0)).toHaveCount(0)
  await expect.poll(() => exposure(page)).not.toBe(start)
  await expect(overlay(page)).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await expect.poll(() => exposure(page)).toBe(start)
})

test('the setting turns it off and the list still applies', async ({ page }) => {
  await load(page, '', 'paused')
  await page.keyboard.press('Control+,')
  const setting = page.getByRole('dialog').locator('[data-feature="settings.preset-preview"]')
  const input = setting.locator('input').or(setting.and(page.locator('input')))
  await expect(input).toBeChecked()
  await input.click()
  await expect(input).not.toBeChecked()
  await page.keyboard.press('Escape')
  await click(page, 'preset.choose')
  await expect(page.locator('[data-preset] canvas[data-ready]')).toHaveCount(5)
  await row(page, 2).hover()
  await expect(row(page, 2)).toBeFocused()
  await page.clock.runFor(400)
  // An empty canvas alone could mean the worker hasn't replied yet.
  expect(await page.evaluate(async (path) => (await import(path)).get().presetPreview, '/src/store.ts')).toBeUndefined()
  await expect(overlay(page)).toHaveCount(0)
  await page.clock.resume()
  await row(page, 2).click()
  await expect(feature(page, 'inspector.preset-amount')).toBeVisible()
})
