import { expect, test } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

test('frames in similar light are selected together and matched to the photo in view', async ({ page }) => {
  await load(page, 'lang=en')
  await page.locator('nav button').nth(3).click()
  await submenu(page, 'evenness').click()
  await page.getByRole('menuitemcheckbox', { name: 'Group by light' }).or(page.getByRole('menuitem', { name: 'Group by light' })).first().click()
  const panel = feature(page, 'consistency.show').and(page.locator('section')),
    rows = page.locator('[data-feature="consistency.groups.select"]'),
    match = feature(page, 'consistency.groups.match')
  await expect(panel).toContainText('3 groups of frames in similar light')
  await expect(rows).toHaveCount(3)
  await expect(rows.nth(1)).toContainText('Frames 7–11')
  await expect(rows.nth(1)).toContainText('Cool')
  await expect(match).toBeDisabled()
  await expect(feature(page, 'consistency.outliers')).toHaveCount(0)
  await rows.nth(1).click()
  await expect(rows.nth(1)).toHaveAttribute('aria-pressed', 'true')
  await expect(page.locator('[data-feature="contact.select"][aria-pressed="true"]')).toHaveCount(5)
  await expect(panel.locator('[data-feature="lightbox.survey"]')).toBeEnabled()
  await expect(match).toBeEnabled()
  await match.click()
  const sheet = page.getByRole('dialog')
  await expect(sheet).toBeVisible()
  await expect(feature(page, 'match.brightness')).not.toBeChecked()
  await page.keyboard.press('Escape')
  // The other views are one click away.
  await click(page, 'consistency.table')
  await expect(panel.locator('tbody tr')).toHaveCount(18)
  await click(page, 'consistency.groups')
  await expect(rows).toHaveCount(3)
  await click(page, 'consistency.groups')
  await expect(rows).toHaveCount(0)
})

test('the survey opens for a group', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+Shift+K')
  await click(page, 'consistency.groups')
  await page.locator('[data-feature="consistency.groups.select"]').nth(2).click()
  await feature(page, 'consistency.show').and(page.locator('section')).locator('[data-feature="lightbox.survey"]').click()
  await expect(feature(page, 'survey.zoom')).toBeVisible()
})
