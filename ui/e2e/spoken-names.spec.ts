import { expect, test } from '@playwright/test'
import { load } from './helpers'

test('a cell says its name first and then all it shows', async ({ page }) => {
  await load(page)
  const offline = page.locator('[data-feature="contact.select"]:has([data-feature="contact.offline"])').first()
  await expect(offline).toHaveAccessibleName(/^KAM_\d+\.tif, .*原片已离线.*第 \d+ 张，共 \d+ 张$/)
  await page.keyboard.press('5')
  await page.keyboard.press('6')
  const chosen = page.locator('[data-feature="contact.select"][data-focus=true]').first()
  await expect(chosen).toHaveAccessibleName(/^KAM_\d+\.tif, 5 星, 红色色标, .*第 \d+ 张，共 \d+ 张$/)
  await expect(chosen).not.toHaveAccessibleName(/离线/)
})

test('the names are English in the English interface', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('3')
  await expect(page.locator('[data-feature="contact.select"][data-focus=true]').first())
    .toHaveAccessibleName(/^KAM_\d+\.tif, Rated 3, .*Photo \d+ of \d+$/)
})
