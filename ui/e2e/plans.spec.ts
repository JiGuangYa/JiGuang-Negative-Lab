import { expect, test } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

test('one export writes every chosen plan', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+Shift+e')
  const plans = feature(page, 'export.plans'),
    boxes = page.locator('[data-feature="export.plan.select"] input')
  await expect(boxes).toHaveCount(2)
  await expect(feature(page, 'export.plan.subfolders')).toHaveCount(0)
  await boxes.first().check()
  await expect(feature(page, 'export.plan.subfolders').locator('input')).toBeChecked()
  await expect(feature(page, 'export.summary')).toContainText('2')
  await shot(page, 'export-plans')

  // The settings below become a plan, and a plan becomes the settings.
  await feature(page, 'export.size').selectOption('1600')
  await click(page, 'export.plan.save')
  await expect(boxes).toHaveCount(3)
  await expect(plans).toContainText('JPEG 1600 px')
  const menu = page.locator('[data-feature="export.plan.menu"]')
  await menu.nth(1).click()
  await shot(page, 'export-plan-menu')
  await click(page, 'export.plan.apply')
  await expect(feature(page, 'export.size')).toHaveValue('2048')
  await menu.nth(2).click()
  await click(page, 'export.plan.update')
  await menu.nth(2).click()
  await click(page, 'export.plan.rename')
  await expect(plans).toContainText('JPEG 1600 px 2')
  await menu.nth(2).click()
  await click(page, 'export.plan.delete')
  await expect(boxes).toHaveCount(2)

  await click(page, 'export.enqueue')
  const queue = page.locator('dialog[data-feature="queue.show"]')
  await expect(queue).toContainText('\\TIFF 16-bit\\')
  await expect(queue.locator('strong.cut')).toHaveCount(2)
})
