import { expect, test } from '@playwright/test'
import { feature, load, submenu } from './helpers'

test('one film base and density range for a roll, and a way out per photo', async ({ page }) => {
  await load(page)
  const cells = page.locator('[data-feature="contact.select"]'),
    status = page.getByRole('status'),
    develop = page.locator('div[data-feature="inspector.develop"]'),
    own = feature(page, 'inspector.develop.own-range')
  await cells.first().click()
  await expect(own).toHaveCount(0)
  const openMenu = async () => {
    await feature(page, 'library.roll').click({ button: 'right' })
    await submenu(page, 'evenness').click()
  }
  await openMenu()
  const item = feature(page, 'library.shared-range')
  await expect(item).toHaveAttribute('aria-checked', 'false')
  await item.click()
  await expect(status.filter({ hasText: /共用片基与密度范围/ })).toBeVisible()
  await expect(develop).toContainText('Dmin 整卷')
  await expect(own).toHaveText('本张单独计算')

  // The panel of the roll shows the same switch.
  await openMenu()
  await expect(item).toHaveAttribute('aria-checked', 'true')
  await feature(page, 'library.consistency').click()
  const range = feature(page, 'consistency.range'), panel = feature(page, 'consistency.show')
  await expect(range.getByRole('switch')).toBeChecked()
  await expect(panel).toContainText(/共用 \d+ 张 · 单独计算 \d+ 张/)

  // One photo leaves, comes back, and undo is one step.
  await own.focus()
  await page.keyboard.press('Enter')
  await expect(own).toHaveText('与整卷共用')
  await expect(develop).not.toContainText('Dmin 整卷')
  await page.keyboard.press('Control+z')
  await expect(own).toHaveText('本张单独计算')
  await cells.nth(7).click()
  await expect(develop).toContainText('翻拍条件与整卷不同')
  await expect(own).toHaveCount(0)

  await range.getByRole('switch').click()
  await expect(range.getByRole('switch')).not.toBeChecked()
  await expect(status.filter({ hasText: '重新各自计算' })).toBeVisible()
  await cells.first().click()
  await expect(own).toHaveCount(0)
})
