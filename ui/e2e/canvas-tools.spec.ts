import { test, expect } from '@playwright/test'
import { feature, click, load, preview, drag } from './helpers'

test('navigator follows the viewport without moving the floating controls', async ({ page }) => {
  await load(page)
  const nav = feature(page, 'preview.navigator')
  await expect(nav).toHaveCount(0)
  await page.keyboard.press('z')
  const box = (await nav.boundingBox())!
  const top = (await feature(page, 'preview.status').boundingBox())!
  expect(box.y).toBeGreaterThan(top.y + top.height)
  const before = (await preview(page).boundingBox())!
  await nav.locator('canvas').click({ position: { x: 2, y: 2 } })
  await expect.poll(async () => (await preview(page).boundingBox())!.x).toBeGreaterThan(before.x)
  await drag(page, nav.locator('canvas'), 100, 80)
  await expect.poll(async () => (await preview(page).boundingBox())!.x).toBeLessThan(before.x)
  await click(page, 'preview.zoom')
  await expect(nav).toHaveCount(0)
})
