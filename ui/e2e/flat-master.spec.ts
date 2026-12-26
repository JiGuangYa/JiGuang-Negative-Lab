import { expect, test } from '@playwright/test'
import { click, feature, load, tab } from './helpers'

test('selects a flat master TIFF export', async ({ page }) => {
  await load(page)
  await tab(page, 'frame')
  await feature(page, 'inspector.frame.sprockets').locator('input').uncheck()
  await tab(page, 'color')
  await click(page, 'inspector.color.mono')
  await page.keyboard.press('Control+Shift+e')
  const dialog = page.getByRole('dialog')
  await click(dialog, 'export.flat-master')
  await expect(feature(dialog, 'export.format')).toHaveValue('tiff')
  await expect(feature(dialog, 'export.depth')).toHaveValue('16')
  await expect(feature(dialog, 'export.flat-master.mode')).toHaveValue('flatMaster')
})
