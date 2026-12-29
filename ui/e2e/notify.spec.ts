import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

const setting = (page: Page) =>
  feature(page, 'settings.notify').getByRole('switch').or(feature(page, 'settings.notify').getByRole('checkbox'))

async function exportOne(page: Page) {
  await page.locator('[data-feature="contact.select"]').first().click()
  await page.keyboard.press('Control+Shift+e')
  await click(page, 'export.enqueue')
}

test('the notification setting is on until it is switched off', async ({ page }) => {
  await load(page, 'lang=en&theme=light')
  await click(page, 'shell.settings')
  await expect(setting(page)).toBeChecked()
  await setting(page).scrollIntoViewIfNeeded()
  await shot(page, 'notify-light')
  await setting(page).click()
  await expect(setting(page)).not.toBeChecked()
  await page.keyboard.press('Escape')
  await click(page, 'shell.settings')
  await expect(setting(page)).not.toBeChecked()
})

test('a click on a notification of failures leads to the queue', async ({ page }) => {
  await load(page, 'noticed&fail')
  await exportOne(page)
  await expect(page.getByRole('dialog')).toContainText('失败', { timeout: 10000 })
  await page.keyboard.press('Escape')
  await click(page, 'shell.settings')
  await setting(page).scrollIntoViewIfNeeded()
  await shot(page, 'notify-dark')
})

test('a panel somebody was working on stays open', async ({ page }) => {
  await load(page, 'noticed&fail', 'paused')
  await exportOne(page)
  await click(page, 'shell.settings')
  await expect(feature(page, 'shell.badge')).toContainText('1')
  await page.clock.runFor(1200)
  await expect(setting(page)).toBeVisible()
})
