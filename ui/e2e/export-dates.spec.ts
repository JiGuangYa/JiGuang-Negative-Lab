import { expect, test } from '@playwright/test'
import { click, feature, load, tab } from './helpers'

test('dates fill only the blanks and follow the metadata switch', async ({ page }) => {
  await load(page, 'lang=en')
  await tab(page, 'info')
  await click(page, 'record.open')
  const cells = page.locator('[name="record.date"][data-cell]')
  await cells.nth(1).fill('1997-02-02 10:30')
  const fill = feature(page, 'record.fill-dates')
  await fill.locator('input').fill('1997-02-29')
  await fill.getByRole('button').click()
  await expect(feature(page, 'record.notice')).toContainText('Enter a date')
  await fill.locator('input').fill('1997-02-28')
  await fill.getByRole('button').click()
  await expect(cells.first()).toHaveValue('1997-02-28')
  await expect(cells.nth(1)).toHaveValue('1997-02-02 10:30')
  await page.getByRole('dialog').getByRole('button', { name: 'Done' }).click()
  await page.keyboard.press('Control+Shift+e')
  await expect(feature(page, 'export.exposure-date')).toContainText('1997-02-28')
  await click(page, 'export.xmp')
  await expect(feature(page, 'export.exposure-date')).toHaveCount(0)
})
