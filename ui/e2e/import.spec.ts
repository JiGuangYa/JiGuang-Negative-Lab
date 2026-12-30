import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

const rolls = '[data-feature="library.roll"]'

test('shows how far an import has come and cancels it without a trace', async ({ page }) => {
  await load(page, 'lang=en&slow=900', 'paused')
  const before = await page.locator(rolls).count()
  const progress = feature(page, 'shell.import-progress')
  await click(page, 'shell.import')
  await expect(progress).toContainText('Looking for photos…')
  await page.clock.runFor(900)
  await expect(progress).toContainText(/Scan_00\d\.tif\d \/ 3/)
  await expect(feature(page, 'shell.import').first()).toBeDisabled()
  // The library stays at hand meanwhile.
  await page.locator('[data-feature="contact.select"]').nth(2).click()
  await expect(feature(page, 'preview.status')).toContainText('KAM_003')
  await click(page, 'shell.cancel-import')
  await page.clock.resume()
  await expect(progress).toHaveCount(0)
  await expect(page.getByRole('status').filter({ hasText: 'Import cancelled' })).toBeVisible()
  await expect(page.locator(rolls)).toHaveCount(before)
  await expect(feature(page, 'edit.undo').first()).toBeDisabled()
  // Again, to the end.
  await click(page, 'shell.import')
  await expect(page.locator(rolls)).toHaveCount(before + 1, { timeout: 10000 })
  await expect(progress).toHaveCount(0)
})

test('cancels from the menu and refuses a second import', async ({ page }) => {
  await load(page, 'lang=en&slow=1500', 'paused')
  await click(page, 'shell.import')
  await expect(feature(page, 'shell.import-progress')).toBeVisible()
  await page.locator('main').evaluate((main) => {
    const files = new DataTransfer()
    files.items.add(new File(['x'], 'Other.tif'))
    main.dispatchEvent(new DragEvent('drop', { bubbles: true, dataTransfer: files }))
  })
  await expect(page.getByText(/An import is running/)).toBeVisible()
  await page.keyboard.press('Escape')
  await page.locator('nav button').first().click()
  await page.getByRole('menuitem', { name: /Cancel import/ }).click()
  await page.clock.resume()
  await expect(feature(page, 'shell.import-progress')).toHaveCount(0)
})

test('the notice converts the new roll and nothing else', async ({ page }) => {
  await load(page, 'lang=en')
  await click(page, 'shell.import')
  const convert = feature(page, 'shell.convert-import')
  await expect(convert).toHaveText('Convert roll')
  await convert.click()
  await expect(page.getByRole('status').filter({ hasText: 'Converted 3' })).toBeVisible()
  await click(page, 'library.unconverted')
  await expect(page.getByText('Scan_001')).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await expect(page.locator(rolls)).toHaveCount(5)
})

test('converts after importing once the setting is on', async ({ page }) => {
  await load(page, 'lang=en')
  await click(page, 'shell.settings')
  const setting = feature(page, 'settings.convert-imports').getByRole('switch').or(feature(page, 'settings.convert-imports').getByRole('checkbox'))
  await expect(setting).not.toBeChecked()
  await setting.click()
  await expect(setting).toBeChecked()
  await page.keyboard.press('Escape')
  await click(page, 'shell.import')
  await expect(page.locator(rolls)).toHaveCount(5)
  await expect(page.getByRole('status').filter({ hasText: 'Converted 3' })).toBeVisible()
  await expect(feature(page, 'shell.convert-import')).toHaveCount(0)
  // The conversion first, the import after it.
  await page.keyboard.press('Control+z')
  await expect(page.locator(rolls)).toHaveCount(5)
  await page.keyboard.press('Control+z')
  await expect(page.locator(rolls)).toHaveCount(4)
})

test('explains the orange mask under the first roll, beside the photo', async ({ page }) => {
  await load(page, 'lang=en&empty')
  const hint = feature(page, 'preview.mask-hint')
  await expect(hint).toHaveCount(0)
  await feature(page, 'shell.import').first().click()
  await expect(hint).toContainText('The orange is the mask of the film.')
  const row = (await hint.boundingBox())!, stage = (await page.locator('main').boundingBox())!
  expect(row.y).toBeGreaterThanOrEqual(stage.y + stage.height)
  await page.keyboard.press('Control+n')
  await expect(hint).toHaveCount(0)
  await page.keyboard.press('ArrowRight')
  await expect(hint).toHaveCount(0)
})
