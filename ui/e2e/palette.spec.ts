import { expect, test, type Page } from '@playwright/test'
import { feature, load } from './helpers'

const rows = (page: Page) => page.getByRole('dialog').getByRole('option')
const open = async (page: Page, text = '') => {
  await page.keyboard.press('Control+k')
  await expect(feature(page, 'shell.palette')).toBeVisible()
  if (text) await page.keyboard.type(text)
}

test('a roll is opened from the palette with the keyboard', async ({ page }) => {
  await load(page, 'lang=en')
  const rolls = page.locator('[data-feature="library.roll"]'),
    here = await rolls.nth(0).innerText(),
    name = (await rolls.nth(1).locator('.cut').innerText()).trim()
  await open(page, name)
  await expect(rows(page).first()).toContainText(name)
  await expect(rows(page).first()).toHaveAttribute('aria-selected', 'true')
  await expect(page.getByRole('dialog').getByRole('group', { name: 'Rolls' })).toBeVisible()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('dialog')).toHaveCount(0)
  await expect(page.locator('h1').first()).toHaveText(name)
  // The way back is the first row of an empty palette.
  await open(page)
  await expect(page.getByRole('dialog').getByRole('group').first()).toHaveAccessibleName('Recently opened')
  expect(here).toContain((await rows(page).first().locator('.cut').first().innerText()).trim())
  await page.keyboard.press('Enter')
  await expect(rolls.nth(0)).toHaveAttribute('aria-pressed', 'true')
})

test('a preset is applied and what was used comes first', async ({ page }) => {
  await load(page, 'lang=en')
  await open(page, 'contrast street')
  await expect(page.getByRole('dialog').getByRole('group').first()).toHaveAccessibleName('Presets')
  await page.keyboard.press('Enter')
  await expect(feature(page, 'preset.choose')).toContainText(/street/i)
  await open(page, 'rotate counter')
  await page.keyboard.press('Enter')
  await open(page, 'move to trash')
  await page.keyboard.press('Escape')
  await open(page)
  await expect(page.getByRole('dialog').getByRole('group', { name: 'Recently used' }).getByRole('option')).toHaveCount(1)
})

test('without a photo a preset says why it cannot be applied', async ({ page }) => {
  await load(page, 'lang=en&empty')
  await open(page, 'contrast street')
  const preset = rows(page).filter({ hasText: /street/i }).first()
  await expect(preset).toHaveAttribute('aria-disabled', 'true')
  await expect(preset).toContainText('Select a photo first')
  await page.keyboard.press('Enter')
  await expect(page.getByRole('dialog')).toBeVisible()
  await page.keyboard.type('qqqqq')
  await expect(page.getByRole('dialog').getByRole('status')).toBeVisible()
})

test('palette pictures @screenshots', async ({ page }) => {
  for (const theme of ['dark', 'light']) {
    await load(page, 'theme=' + theme)
    await page.locator('[data-feature="library.roll"]').nth(1).click()
    await open(page)
    await page.screenshot({ path: `/tmp/jnl-rounds/r2/shots/palette-empty-${theme}.png` })
    await page.keyboard.type('gold')
    await page.waitForTimeout(200)
    await page.screenshot({ path: `/tmp/jnl-rounds/r2/shots/palette-gold-${theme}.png` })
    await page.keyboard.press('Escape')
  }
})
