import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

test('a batch names what it could not do, selects it and tries again', async ({ page }) => {
  await load(page, 'lang=en&broken', 'paused')
  await page.locator('nav button').nth(5).click()
  await feature(page, 'edit.batch').click()
  await expect(feature(page, 'batch.progress')).toBeVisible()
  await page.clock.runFor(4 * 300)
  await expect(page.getByRole('status').filter({ hasText: 'Batch finished with 2 failures' })).toBeVisible({ timeout: 15000 })
  await feature(page, 'failures.open').click()
  const list = page.getByRole('dialog', { name: 'Not finished: 2' })
  await expect(list).toBeVisible()
  await expect(list.locator('[data-feature="failures.photo"]')).toHaveCount(2)
  await expect(list).toContainText('KAM_005.tif')
  await expect(list).toContainText('Could not read image “KAM_005.tif”')
  await page.keyboard.press('Escape')
  await expect(list).toHaveCount(0)
  // Both stay selected and as they were.
  await expect(page.locator('[data-feature="contact.negative"]')).toHaveCount(2)
  await expect(page.getByText('2 selected')).toBeVisible()
  await page.locator('nav button').nth(5).click()
  await feature(page, 'edit.batch').click()
  await page.clock.runFor(2 * 300)
  await feature(page, 'failures.open').click()
  await feature(list, 'failures.retry').click()
  await expect(list).toHaveCount(0)
  await expect(feature(page, 'batch.progress')).toBeVisible()
  await page.clock.resume()
  await expect(feature(page, 'failures.open')).toBeVisible()
})

test('a cancelled batch still says what failed before', async ({ page }) => {
  await load(page, 'lang=en&broken', 'paused')
  await page.locator('nav button').nth(5).click()
  await feature(page, 'edit.batch').click()
  await page.clock.runFor(300) // One frame failed, the next one is still running.
  await expect(feature(page, 'batch.failed')).toContainText('1')
  await feature(page, 'edit.cancel').click()
  await page.clock.resume()
  await expect(page.getByRole('status').filter({ hasText: 'Cancelled after processing' })).toContainText('1 failed')
  await expect(feature(page, 'failures.open')).toBeVisible()
})
