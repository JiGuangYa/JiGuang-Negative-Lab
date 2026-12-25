import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

test('a full disk pauses the queue and moving the batch keeps plan folders', async ({ page }) => {
  await load(page, 'lang=en&fullDisk&failures=2')
  await page.keyboard.press('Control+Shift+e')
  await feature(page, 'export.plan.select').locator('input').check()
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(feature(page, 'queue.paused')).toContainText('Disk full. Files remaining: 2')
  await click(page, 'queue.move-waiting')
  const queue = page.locator('dialog[data-feature="queue.show"]')
  await expect(queue).toContainText('D:\\Exports\\TIFF 16-bit\\')
  await expect(feature(page, 'queue.retry-failed')).toHaveText('Retry all (2)')
  await click(page, 'queue.retry-failed')
  await expect(queue.locator('[data-feature="queue.reveal"]')).toHaveCount(2)
})
