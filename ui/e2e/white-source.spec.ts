import { expect, test } from '@playwright/test'
import { feature, load, submenu } from './helpers'

test('a roll takes its white from another one and gives it back', async ({ page }) => {
  await load(page)
  const status = page.getByRole('status'),
    develop = page.locator('div[data-feature="inspector.develop"]'),
    panel = feature(page, 'white.source'),
    choices = page.locator('[data-feature="white.choice"]')
  await page.locator('[data-feature="contact.select"]').first().click()
  const open = async () => {
    await feature(page, 'library.roll').click({ button: 'right' })
    await submenu(page, 'evenness').click()
    await feature(page, 'library.white-source').click()
    await expect(panel).toBeVisible()
  }
  await open()
  await expect(choices).not.toHaveCount(0)
  await expect(feature(page, 'white.remove')).toHaveCount(0)
  await choices.first().click()
  await expect(choices.first().getByRole('radio')).toBeChecked()
  const pictures = page.locator('[data-feature="white.picture"]')
  await expect(pictures).toHaveCount(6)
  await expect(pictures.last().locator('canvas')).toHaveAttribute('data-ready', 'true')
  await expect(panel).toContainText(/会改变 \d+ 张/)

  // Leaving changes nothing.
  await page.keyboard.press('Escape')
  await expect(panel).toHaveCount(0)
  await expect(develop).not.toContainText('Dmax 取自')

  await open()
  await choices.first().click()
  await feature(page, 'white.apply').click()
  await expect(panel).toHaveCount(0)
  await expect(status.filter({ hasText: /张的白点取自「/ })).toBeVisible()
  await expect(develop).toContainText('Dmax 取自「')
  await page.keyboard.press('Control+z')
  await expect(develop).not.toContainText('Dmax 取自')
  await page.keyboard.press('Control+Shift+z')
  await expect(develop).toContainText('Dmax 取自「')

  // The panel of the roll names the source and opens the same choice.
  await feature(page, 'library.roll').click({ button: 'right' })
  await submenu(page, 'evenness').click()
  await feature(page, 'library.consistency').click()
  await expect(feature(page, 'consistency.show')).toContainText('白点取自「')
  await feature(page, 'consistency.white-source').focus()
  await page.keyboard.press('Enter')
  await expect(panel).toContainText('现在取自「')
  await feature(page, 'white.remove').click()
  await expect(status.filter({ hasText: '已恢复本卷自己的白点' })).toBeVisible()
  await expect(develop).not.toContainText('Dmax 取自')
})
