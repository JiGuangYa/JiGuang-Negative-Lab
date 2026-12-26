import { expect, test } from '@playwright/test'
import { feature, load, tab } from './helpers'

test('photo title caption and keywords are editable in info', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  const words = feature(page, 'inspector.info.words')
  await words.scrollIntoViewIfNeeded()
  await words.locator('input[aria-label="标题"]').fill('京都春日')
  await words.locator('input[aria-label="标题"]').blur()
  await expect(words.locator('input[aria-label="标题"]')).toHaveValue('京都春日')
  await words.locator('[aria-label="说明"]').fill('鸭川边')
  await words.locator('[aria-label="说明"]').blur()
  await words.locator('input[aria-label="关键词"]').fill('地点/京都, 春天')
  await words.locator('input[aria-label="关键词"]').blur()
})

test('editing one word in a mixed selection leaves other words untouched', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  const cells = page.locator('[data-feature="contact.select"]')
  await cells.nth(0).click()
  await cells.nth(1).click({ modifiers: ['Shift'] })
  const words = feature(page, 'inspector.info.words')
  await words.scrollIntoViewIfNeeded()
  await words.locator('input[aria-label="标题"]').fill('两张照片')
  await words.locator('input[aria-label="标题"]').blur()
  await cells.nth(1).click()
  await expect(words.locator('input[aria-label="标题"]')).toHaveValue('两张照片')
  await expect(words.locator('textarea[aria-label="说明"]')).toHaveValue('')
})

test('words screenshots', async ({ page }) => {
  test.skip(!process.env.JNL_SHOTS)
  for (const theme of ['light', 'dark']) {
    await load(page, 'theme=' + theme)
    await tab(page, 'info')
    const one = feature(page, 'inspector.info.words')
    await one.scrollIntoViewIfNeeded()
    await page.screenshot({ path: `${process.env.JNL_SHOTS}/words-one-${theme}.png`, animations: 'disabled' })
    await page.locator('[data-feature="contact.select"]').nth(1).click({ modifiers: ['Shift'] })
    await expect(page.locator('[data-feature="preview.loading"]')).toHaveCount(0)
    await one.scrollIntoViewIfNeeded()
    await page.screenshot({ path: `${process.env.JNL_SHOTS}/words-mixed-${theme}.png`, animations: 'disabled' })
    await page.keyboard.press('Control+Shift+e')
    await page.screenshot({ path: `${process.env.JNL_SHOTS}/words-export-${theme}.png`, animations: 'disabled' })
  }
})
