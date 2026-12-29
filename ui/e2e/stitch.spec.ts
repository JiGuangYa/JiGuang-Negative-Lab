import { expect, test } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

const cells = '[data-feature="contact.select"]'
const toast = 'main [role=status].acrylic'
const shots = process.env.JNL_STITCH_SHOTS

test('selected shots become one new photo in one step', async ({ page }) => {
  await load(page, 'sharing=60', 'paused')
  const cell = page.locator(cells)
  await cell.first().click()
  // One shot is not enough, so the row is not there.
  await cell.first().click({ button: 'right' })
  await expect(feature(page, 'version.create')).toBeVisible()
  await expect(feature(page, 'photo.stitch')).toHaveCount(0)
  await page.keyboard.press('Escape')

  await cell.nth(2).click({ modifiers: ['Shift'] })
  await cell.nth(1).click({ button: 'right' })
  const row = feature(page, 'photo.stitch')
  await expect(row).toHaveText(/拼接翻拍|Stitch Shots/)
  if (shots) await page.screenshot({ path: shots + '/menu.png' })
  await row.click()
  await expect(feature(page, 'stitch.progress')).toHaveText(/正在拼接 3 张|Stitching 3 shots/)
  await expect(feature(page, 'share.progress')).toContainText('%')
  await page.clock.resume()
  if (shots) await page.screenshot({ path: shots + '/progress.png' })
  await expect(page.locator(toast)).toContainText(/已把 3 张拼成|Stitched 3 shots into/)

  const whole = cell.nth(1)
  await expect(whole).toHaveAttribute('aria-pressed', 'true')
  await expect(whole).toHaveAttribute('aria-label', /拼接而成|Stitched from several shots/)
  await expect(cell.first()).toHaveAttribute('aria-label', /已拼入另一张照片|Part of a stitched photo/)
  await expect(page.locator('[data-feature="contact.stitched"]')).toHaveCount(4)
  // The badge leaves the label of a negative readable.
  const badge = await whole.locator('[data-feature="contact.stitched"]').boundingBox(),
    label = await whole.locator('[data-feature="contact.negative"]').boundingBox()
  expect(badge!.y + badge!.height).toBeLessThanOrEqual(label!.y)
  if (shots) {
    await page.screenshot({ path: shots + '/done.png' })
    await load(page, 'lang=en&theme=light&sharing=60')
    await cell.first().click()
    await cell.nth(2).click({ modifiers: ['Shift'] })
    await cell.nth(1).click({ button: 'right' })
    await page.screenshot({ path: shots + '/menu-light.png' })
    await feature(page, 'photo.stitch').click()
    await expect(page.locator('[data-feature="contact.stitched"]')).toHaveCount(4)
    await page.screenshot({ path: shots + '/done-light.png' })
  }

  // One step back takes everything along.
  await page.keyboard.press('Control+z')
  await expect(page.locator('[data-feature="contact.stitched"]')).toHaveCount(0)
})

test('stitching can be cancelled and is reached from the roll menu and the palette', async ({ page }) => {
  await load(page, 'sharing=200', 'paused')
  const cell = page.locator(cells)
  const open = async () => {
    await page.locator('nav button').nth(3).click()
    await submenu(page, 'copyStand').click()
  }
  await cell.first().click()
  await open()
  await expect(feature(page, 'photo.stitch')).toBeDisabled()
  await page.keyboard.press('Escape')
  await page.keyboard.press('Escape')
  await cell.nth(1).click({ modifiers: ['Control'] })
  await open()
  await feature(page, 'photo.stitch').click()
  await expect(feature(page, 'stitch.progress')).toBeVisible()
  await click(page, 'share.cancel')
  await page.clock.resume()
  await expect(feature(page, 'share.progress')).toHaveCount(0)
  await expect(page.locator(toast)).toContainText(/已取消拼接|Stitching cancelled/)
  await expect(page.locator('[data-feature="contact.stitched"]')).toHaveCount(0)

  await page.keyboard.press('Control+k')
  const palette = page.locator('[data-feature="shell.palette"] input')
  await palette.fill((await page.locator('html').getAttribute('lang'))?.startsWith('zh') ? '拼接翻拍' : 'Stitch Shots')
  await expect(page.getByRole('option').filter({ hasText: /拼接翻拍|Stitch Shots/ }).first()).toBeVisible()
})
