import { test, expect } from '@playwright/test'
import { load, feature, click } from './helpers'

test('soft proof is preview-only and keeps the profile controls accessible', async ({ page }) => {
  await load(page, 'softproof')
  await click(page, 'shell.settings')
  await expect(feature(page, 'settings.general')).toBeVisible()
  const proof = feature(page, 'softproof.preview')
  await expect(proof).toBeVisible()
  const switches = proof.getByRole('switch')
  await expect(switches.first()).toBeChecked()
  await expect(proof.locator('select')).toBeVisible()
  const gamut = switches.last()
  await gamut.click()
  await expect(gamut).toBeChecked()
  await page.keyboard.press('Escape')
  await expect(page.locator('main[aria-label]').first()).toBeVisible()
})
