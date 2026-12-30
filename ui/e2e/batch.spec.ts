import { expect, test, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

const cell = (page: Page, index: number) => page.locator('[data-feature="contact.negative"]').nth(index)
const status = (page: Page, text: string) => page.getByRole('status').filter({ hasText: text })
const developMenu = (page: Page) => page.locator('nav button').nth(5).click()

test('one command develops all selected photos and says how many', async ({ page }) => {
  await load(page, 'lang=en', 'paused')
  const convert = feature(page, 'edit.convert')
  await expect(convert).toHaveText('Convert')
  // Whatever is selected, the button names the photos that change.
  await cell(page, 0).click()
  await page.keyboard.press('Control+a')
  await expect(convert).toHaveText(/^Convert \d+$/)
  const count = Number((await convert.textContent())!.match(/\d+/)![0])
  expect(count).toBeGreaterThan(1)
  await expect(page.getByText('18 selected')).toBeVisible()
  expect(count).toBeLessThan(18)
  await developMenu(page)
  await expect(feature(page, 'edit.batch')).toContainText('Develop whole roll (')
  await page.keyboard.press('Escape')
  await convert.click()
  await expect(feature(page, 'batch.progress')).toBeVisible()
  await page.clock.resume()
  await expect(status(page, 'as they were')).toBeVisible({ timeout: 20000 })
  await expect(convert).toHaveText('Convert')
  // Nothing is left: only measuring again, and only on request.
  await convert.click()
  await expect(feature(page, 'batch.progress')).toHaveCount(0)
  await expect(status(page, 'already converted')).toBeVisible()
  await click(page, 'export.notice')
  await expect(status(page, 'already converted')).toHaveCount(0)
  await developMenu(page)
  await expect(feature(page, 'edit.batch')).toBeDisabled()
})

test('two selected photos leave the rest of the roll alone', async ({ page }) => {
  await load(page, 'lang=en')
  const negatives = page.locator('[data-feature="contact.negative"]')
  const total = await negatives.count()
  let first = -1
  for (let i = 0; i < total && first < 0; i++) {
    await cell(page, i).click()
    const alone = i + 1 < total
    if (!alone) break
    await cell(page, i + 1).click({ modifiers: ['Control'] })
    if ((await feature(page, 'edit.convert').textContent()) === 'Convert 2') first = i
  }
  expect(first).toBeGreaterThanOrEqual(0)
  await click(page, 'edit.convert')
  await expect(status(page, 'Converted 2')).toBeVisible({ timeout: 15000 })
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'edit.convert')).toHaveText('Convert 2')
})

test('a photo that is done can be edited while the batch goes on', async ({ page }) => {
  // The photo in view comes first, the others take a while.
  await load(page, 'lang=en&batch=1500', 'paused')
  const exposure = feature(page, 'inspector.develop.exposure').locator('input[type=range]')
  await page.keyboard.press('Control+Shift+n')
  await expect(feature(page, 'batch.progress')).toBeVisible()
  await expect(exposure).toBeEnabled()
  const before = await exposure.inputValue()
  await exposure.fill('1')
  await expect(feature(page, 'edit.undo')).toBeEnabled()
  await page.clock.runFor(2 * 1500)
  // Undo takes back the slider, and the batch does not notice.
  await expect(feature(page, 'batch.progress')).toContainText('2 / 4', { timeout: 8000 })
  await page.keyboard.press('Control+z')
  await expect(exposure).toHaveValue(before)
  await expect(feature(page, 'batch.progress')).toBeVisible()
  await expect(feature(page, 'edit.convert')).toHaveText('Convert')
  // One that waits says so and cannot be changed.
  await cell(page, 0).scrollIntoViewIfNeeded()
  const last = page.locator('[data-feature="contact.negative"]').last()
  await last.click()
  await expect(feature(page, 'inspector.waiting')).toBeVisible()
  await expect(exposure).toBeDisabled()
  await page.clock.resume()
  await expect(feature(page, 'inspector.waiting')).toHaveCount(0, { timeout: 8000 })
  await expect(exposure).toBeEnabled()
  const other = await exposure.inputValue()
  await exposure.fill('-1')
  await expect(status(page, 'Converted 4')).toBeVisible({ timeout: 12000 })
  await expect(exposure).toHaveValue('-1')
  await page.keyboard.press('Control+z')
  await expect(exposure).toHaveValue(other)
  await developMenu(page)
  await expect(feature(page, 'edit.batch')).toBeDisabled()
})

test('undoing the batch while it runs ends it', async ({ page }) => {
  await load(page, 'lang=en&batch=1200', 'paused')
  await page.keyboard.press('Control+Shift+n')
  await page.clock.runFor(1200)
  await expect(feature(page, 'batch.progress')).toContainText('1 / 4', { timeout: 6000 })
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'batch.progress')).toHaveCount(0)
  await developMenu(page)
  await expect(feature(page, 'edit.batch')).toHaveAttribute('aria-label', 'Develop whole roll (4)')
})
