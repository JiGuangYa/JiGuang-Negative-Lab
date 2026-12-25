import { test, expect, type Page } from '@playwright/test'
import { load, tab, feature } from './helpers'

async function capture(page: Page, name: string) {
  if (process.env.STAND_SHOTS)
    await page.screenshot({ path: process.env.STAND_SHOTS + '/stand-' + name + '.png', animations: 'disabled' })
}

test('film gate crops keep the old print ratio separate and reach both pickers and the palette', async ({ page }) => {
  for (const theme of ['light', 'dark']) {
    await load(page, 'lang=en&theme=' + theme)
    await tab(page, 'frame')
    const ratio = feature(page, 'inspector.frame.ratio')
    await expect(ratio.locator('option[value=ratio6x7]')).toHaveText('7:6')
    await expect(ratio.locator('option[value=film67]')).toHaveAttribute('title', /69.5 × 56 mm/)
    await ratio.selectOption('film67')
    await expect(ratio).toHaveValue('film67')
    await ratio.click()
    await capture(page, 'formats-' + theme)
    await page.keyboard.press('Escape')
    await page.keyboard.press('Enter')
    await page.keyboard.press('Control+k')
    await page.getByRole('dialog').getByRole('searchbox').fill('XPan')
    await page.getByRole('button', { name: /XPan/ }).click()
    await expect(ratio).toHaveValue('xpan')
  }
})
