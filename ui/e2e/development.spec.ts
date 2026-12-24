import { expect, test } from '@playwright/test'
import { load, tab } from './helpers'

test('section switches are reversible and independent', async ({ page }) => {
  await load(page)
  for (const [panel, keys] of Object.entries({
    develop: ['tone', 'whiteBalance', 'curve'], color: ['grading', 'lut', 'monochrome'], local: ['local', 'dust'],
  })) {
    await tab(page, panel)
    for (const key of keys) {
      const eye = page.locator(`[data-feature="inspector.pause"][data-section="${key}"]`)
      await eye.click()
      await expect(eye).toHaveAttribute('aria-pressed', 'true')
      await page.keyboard.press('Control+z')
      await expect(eye).toHaveAttribute('aria-pressed', 'false')
    }
  }
})
