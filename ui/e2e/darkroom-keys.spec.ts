import { expect, test, type Page } from '@playwright/test'
import { feature, load } from './helpers'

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
