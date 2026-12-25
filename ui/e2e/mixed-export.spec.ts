import { expect, test } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

test('a mixed selection exports what is ready and says what it skips', async ({ page }) => {
  await load(page, 'lang=en')
  const cells = page.locator('[data-feature="contact.select"]'),
    skipped = feature(page, 'export.skipped'),
    panel = page.locator('dialog[data-feature="export.setup"]')
  await cells.first().click()
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Control+Shift+e')
  await expect(skipped).toContainText(/\d+ skipped: \d+ not converted, \d+ with offline originals/)
  await shot(page, 'export-skipped')
  const ready = Number((await feature(page, 'export.summary').textContent())!.match(/\d+/)![0])
  expect(ready).toBeGreaterThan(0)

  await click(page, 'export.skipped.select')
  await expect(panel).toHaveCount(0)
  const chosen = await page.locator('[data-feature="contact.select"][aria-pressed="true"]').count()
  expect(chosen).toBeGreaterThan(0)

  // Converting them comes back with everything but the offline originals.
  await cells.first().click()
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Control+Shift+e')
  await click(page, 'export.skipped.convert')
  await expect(panel).toHaveCount(0)
  await expect(panel).toBeVisible({ timeout: 20000 })
  await expect(skipped).not.toContainText('not converted')
  await expect(feature(page, 'export.skipped.convert')).toHaveCount(0)
  await expect(feature(page, 'export.summary')).not.toContainText(ready + ' frames')
  await page.keyboard.press('Escape')
})

test('a negative that is exported is offered for conversion first', async ({ page }) => {
  await load(page, 'lang=en')
  await page.locator('[data-feature="contact.select"]').nth(4).click()
  await page.keyboard.press('Control+Shift+e')
  const prompt = page.getByRole('dialog', { name: 'Convert first?' })
  await expect(prompt).toBeVisible()
  await shot(page, 'export-convert')
  await prompt.getByRole('button', { name: 'Convert first' }).click()
  await expect(page.locator('dialog[data-feature="export.setup"]')).toBeVisible({ timeout: 5000 })
  await expect(feature(page, 'export.skipped')).toHaveCount(0)
})
