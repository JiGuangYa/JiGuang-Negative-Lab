import { test, expect } from '@playwright/test'
import { load, feature, click } from './helpers'

const copied = /已拷贝 1 张 · 2048 px|Copied 1 photo/
test('the finished photo is copied by key, on the photo and from its thumbnail', async ({ page }) => {
  await load(page)
  const toast = page.locator('main [role=status].acrylic')
  await page.keyboard.press('Control+Alt+c')
  await expect(toast).toContainText(copied)
  await expect(feature(page, 'share.progress')).toHaveCount(0)

  await feature(page, 'preview.pan').click({ button: 'right' })
  const menu = feature(page, 'preview.menu')
  await expect(menu.locator('button')).toHaveCount(5)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0)
  await feature(page, 'preview.pan').click({ button: 'right' })
  await click(menu, 'edit.copy-photos')
  await expect(menu).toHaveCount(0)
  await expect(toast).toContainText(copied)

  const cells = page.locator('[data-feature="contact.select"]')
  await cells.nth(0).click()
  await cells.nth(1).click({ modifiers: ['Shift'] })
  await cells.nth(1).click({ button: 'right' })
  await click(page, 'edit.copy-photos')
  await expect(toast).toContainText(/已拷贝 [12] 张|Copied [12] photos?/)
})

test('a text field keeps its own copy and Ctrl+Shift+C still copies adjustments', async ({ page }) => {
  await load(page)
  const search = feature(page, 'workspace.search')
  await search.click()
  await page.keyboard.type('Leica')
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Control+c')
  await expect(page.locator('main [role=status].acrylic')).toHaveCount(0)
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Backspace')
  await page.keyboard.press('Escape')
  await page.locator('[data-feature="contact.select"]').first().click()
  await page.keyboard.press('Control+Shift+c')
  await expect(page.locator('main [role=status].acrylic')).toHaveCount(0)
  // Paste is there now, so the adjustments are what was copied.
  await feature(page, 'preview.pan').click({ button: 'right' })
  await expect(feature(feature(page, 'preview.menu'), 'edit.paste')).toBeEnabled()
})

test('slow photos show their progress and can be cancelled', async ({ page }) => {
  await load(page, 'sharing=700', 'paused')
  await page.keyboard.press('Control+Alt+c')
  const progress = feature(page, 'share.progress')
  await expect(progress).toBeVisible()
  await click(page, 'share.cancel')
  await expect(progress).toHaveCount(0)
  await expect(page.locator('main [role=status].acrylic')).toContainText(/已取消准备|Cancelled/)
  await page.clock.runFor(900)
  await expect(page.locator('main [role=status].acrylic')).not.toContainText(copied)
})
