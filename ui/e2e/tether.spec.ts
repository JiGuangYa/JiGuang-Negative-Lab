import { expect, test } from '@playwright/test'
import { click, feature, load, shot, submenu } from './helpers'

test('photos from the camera join a new roll as they are taken', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+t')
  const panel = page.getByRole('dialog')
  await expect(feature(panel, 'tether.start')).toBeDisabled()
  await feature(panel, 'tether.folder').getByRole('button').click()
  await expect(feature(panel, 'tether.name')).toHaveValue('Portra 400')
  await expect(feature(panel, 'tether.existing')).toContainText('3')
  await shot(page, 'tether-setup')

  // The roll keeps the name typed here.
  await feature(panel, 'tether.name').fill('Kodak Gold')
  await feature(panel, 'tether.convert').getByRole('switch').click()
  await expect(feature(panel, 'tether.carry').getByRole('switch')).toBeDisabled()
  await feature(panel, 'tether.convert').getByRole('switch').click()
  await page.keyboard.press('Enter')
  await expect(panel).toHaveCount(0)

  const status = feature(page, 'tether.status')
  await expect(status).toContainText('Kodak Gold')
  await expect(status).toContainText('3')
  await expect(feature(page, 'preview.status')).toContainText('DSCF0123')
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  await shot(page, 'tether-bar')

  // The options stay open while they are changed.
  await click(page, 'tether.options')
  await feature(page, 'tether.follow').getByRole('switch').click()
  await expect(feature(page, 'tether.follow').getByRole('switch')).not.toBeChecked()
  await shot(page, 'tether-options')
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+t')
  await expect(status).toHaveCount(0)
  await expect(page.getByRole('status').filter({ hasText: '3' })).toBeVisible()
})

test('photos can go to the roll that is open', async ({ page }) => {
  await load(page, 'lang=en')
  await feature(page, 'library.roll').click({ button: 'right' })
  await submenu(page, 'copyStand').click()
  await click(page, 'library.tether')
  const panel = page.getByRole('dialog')
  await expect(feature(panel, 'tether.target')).toHaveValue('roll')
  await expect(feature(panel, 'tether.name')).toHaveCount(0)
  await feature(panel, 'tether.folder').getByRole('button').click()
  await feature(panel, 'tether.follow').getByRole('switch').click()
  await feature(panel, 'tether.existing').getByRole('switch').click()
  await click(panel, 'tether.start')
  await expect(feature(page, 'tether.newest')).toHaveText('Show 3 new')
  // What could not be read is named, not dropped silently.
  await expect(feature(page, 'tether.failures')).toHaveText('1 not imported')
  await expect(feature(page, 'tether.failures')).toHaveAttribute('data-tip', /DSCF0099\.RAF/)
  await click(page, 'tether.newest')
  await expect(feature(page, 'preview.status')).toContainText('DSCF0123')
  // One session at a time.
  await feature(page, 'library.roll').click({ button: 'right' })
  await submenu(page, 'copyStand').click()
  await expect(feature(page, 'library.tether')).toBeDisabled()
  await page.keyboard.press('Escape')
  await click(page, 'tether.stop')
  await expect(feature(page, 'tether.stop')).toHaveCount(0)
})
