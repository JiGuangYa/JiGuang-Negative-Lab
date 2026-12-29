import { test, expect } from '@playwright/test'
import { load, feature, click, shot } from './helpers'

const toast = 'main [role=status].acrylic'
const cells = '[data-feature="contact.select"]'

test('the program is chosen once and a finished photo joins the roll', async ({ page }) => {
  await load(page, 'editor=Affinity')
  await click(page, 'shell.settings')
  await page.getByRole('dialog').getByRole('tab').nth(1).click()
  const settings = page.getByRole('dialog')
  await expect(settings).toContainText(/尚未选择|Not chosen/)
  await click(page, 'settings.editor')
  await expect(settings).toContainText('Affinity')
  await shot(page, 'editor-settings')
  await page.keyboard.press('Escape')

  const count = await page.locator(cells).count()
  await page.locator(cells).first().click({ button: 'right' })
  await page.locator('[data-menu="output"]').click()
  const row = feature(page, 'edit.external')
  await shot(page, 'editor-menu')
  await expect(row).toHaveText(/用 Affinity 修图|Edit in Affinity/)
  await row.click()
  await expect(page.locator(toast)).toContainText(/已在 Affinity 中打开 1 张|Opened in Affinity: 1/)
  const added = page.locator(cells).nth(1)
  await expect(added.locator('[data-feature="contact.retouched"]')).toBeVisible()
  await expect(added).toHaveAttribute('aria-pressed', 'true')
  await expect(added).toHaveAttribute('aria-label', /已在外部修图|Retouched in another app/)
  expect(await page.locator(cells).count()).toBeGreaterThanOrEqual(count)

  await shot(page, 'editor-badge')
  // It is a positive for good.
  await added.click({ button: 'right' })
  await page.locator('[data-menu="filmKind"]').click()
  await expect(page.getByRole('menuitemradio', { name: /按彩色负片处理|Treat as color negative/i })).toBeDisabled()
  await page.keyboard.press('Escape')
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+z')
  await expect(page.locator('[data-feature="contact.retouched"]')).toHaveCount(0)
})

test('more than ten photos are asked about and slow ones can be cancelled', async ({ page }) => {
  await load(page, 'sharing=300&editor=Affinity', 'paused')
  await page.keyboard.press('Control+a')
  const run = async () => {
    await feature(page, 'shell.menu').getByRole('button').nth(4).click()
    await page.getByRole('menuitem', { name: /用 .+ 修图|用其他软件修图|Edit in/ }).click()
  }
  await run()
  const ask = page.getByRole('dialog').filter({ hasText: /TIFF/ })
  await expect(ask).toBeVisible()
  await ask.getByRole('button', { name: /取消|Cancel/ }).click()
  await expect(page.locator('[data-feature="contact.retouched"]')).toHaveCount(0)

  await page.locator(cells).first().click()
  await run()
  await expect(feature(page, 'share.progress')).toBeVisible()
  await click(page, 'share.cancel')
  await page.clock.runFor(300)
  await expect(page.locator(toast)).toContainText(/已取消准备|Cancelled/)
  await expect(page.locator('[data-feature="contact.retouched"]')).toHaveCount(0)
})
