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

test('keywords take Chinese commas, keep what differs and follow the selection', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  const words = feature(page, 'inspector.info.words'),
    field = words.locator('input[aria-label="关键词"]'),
    chips = words.locator('[data-feature="inspector.info.keyword-chips"]'),
    cells = page.locator('[data-feature="contact.select"]')
  await cells.nth(0).click()
  await field.fill('地点/京都，夜景、鸭川')
  // Going straight on to the next photo keeps what was typed.
  await cells.nth(1).click()
  await expect(field).toHaveValue('')
  await field.fill('夜景; 人像')
  await field.blur()
  await cells.nth(0).click()
  await expect(field).toHaveValue('地点/京都, 夜景, 鸭川')

  // Together the field shows what both share, and leaving it changes nothing.
  await cells.nth(1).click({ modifiers: ['Shift'] })
  await expect(field).toHaveValue('夜景')
  await field.focus()
  await field.blur()
  await field.fill('夜景，展览')
  await field.press('Enter')
  await cells.nth(0).click()
  await expect(field).toHaveValue('地点/京都, 夜景, 鸭川, 展览')
  await cells.nth(1).click()
  await expect(field).toHaveValue('夜景, 人像, 展览')

  // Chips add and remove, and the field follows.
  await chips.filter({ hasText: '鸭川' }).click()
  await expect(field).toHaveValue('夜景, 人像, 展览, 鸭川')
  await chips.filter({ hasText: '夜景' }).click()
  await expect(field).toHaveValue('人像, 展览, 鸭川')

  await chips.filter({ hasText: '展览' }).click({ button: 'right' })
  await page.getByRole('button', { name: '从整个图库中删除' }).click()
  await expect(field).toHaveValue('人像, 鸭川')
  await cells.nth(0).click()
  await expect(field).toHaveValue('地点/京都, 夜景, 鸭川')
})

test('words cannot be edited in a protected library', async ({ page }) => {
  await load(page, 'locked')
  await tab(page, 'info')
  await expect(feature(page, 'inspector.info.words').locator('input[aria-label="标题"]')).toBeDisabled()
})
