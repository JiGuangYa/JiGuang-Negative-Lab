import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

test('roll folders contain the selected plan and appear in the queue', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+Shift+e')
  await feature(page, 'export.plan.select').locator('input').check()
  await click(page, 'export.roll-folders')
  await expect(page.getByRole('dialog')).toContainText('\\TIFF 16-bit\\')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(page.getByRole('dialog')).toContainText(/JNL Exports\\[^\\]+\\TIFF 16-bit\\/)
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+Shift+e')
  await expect(feature(page, 'export.roll-folders').locator('input')).toBeChecked()
})
