import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

const cells = '[data-feature="contact.select"]'
const rolls = '[data-feature="library.roll"]'

test('moves a selection to another roll, says what changes and undoes it at once', async ({ page }) => {
  await load(page, 'lang=en')
  const count = page.locator(rolls).first().locator('[data-feature="library.counts"]')
  await expect(count).toHaveText('18')
  await page.locator(cells).nth(1).click()
  await page.locator(cells).nth(2).click({ modifiers: ['Control'] })
  await page.locator(cells).nth(2).click({ button: 'right' })
  await feature(page, 'photo.move').click()
  const sheet = page.getByRole('dialog')
  await expect(sheet).toContainText('KAM_002.tif – KAM_003.tif')
  const targets = sheet.getByRole('radio')
  await expect(targets).toHaveCount(4)
  await targets.nth(1).check()
  await expect(sheet.getByRole('status')).toContainText('film base')
  await expect(sheet.getByRole('textbox')).toHaveCount(0)
  await page.keyboard.press('Enter')
  await expect(sheet).toHaveCount(0)
  await expect(count).toHaveText('16')
  await expect(feature(page, 'preview.status')).toContainText('KAM_004.tif')
  await page.keyboard.press('Control+z')
  await expect(count).toHaveText('18')
})

test('splits a roll at a photo into a named one', async ({ page }) => {
  await load(page, 'lang=en')
  const before = await page.locator(rolls).count()
  await page.locator(cells).first().click({ button: 'right' })
  await expect(feature(page, 'photo.split-roll')).toBeDisabled()
  await page.keyboard.press('Escape')
  await page.locator(cells).nth(9).click({ button: 'right' })
  await feature(page, 'photo.split-roll').click()
  const sheet = page.getByRole('dialog')
  await expect(sheet).toContainText('9 photos')
  await sheet.getByRole('textbox').fill('Night walk')
  await sheet.getByRole('button', { name: 'Move' }).click()
  await expect(page.locator(rolls)).toHaveCount(before + 1)
  const added = page.locator(rolls).nth(1)
  await expect(added).toContainText('Night walk')
  await expect(added.locator('[data-feature="library.counts"]')).toHaveText('9')
})
