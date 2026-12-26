import { expect, test } from '@playwright/test'
import { click, feature, load, submenu, tab } from './helpers'

test('faded colour is restored from the greys of a photo or of the roll', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  const cells = page.locator('[data-feature="contact.select"]'),
    summary = feature(page, 'canvas.fade-summary'),
    strength = feature(page, 'canvas.fade-strength').getByRole('slider'),
    bent = page.locator('[data-feature="inspector.curve.channel"] [data-bent="true"]'),
    status = page.getByRole('status')
  await cells.first().click()
  await expect(bent).toHaveCount(0)
  await click(page, 'inspector.curve.fade')
  await expect(summary).toHaveText('已按画面里的灰色还原')
  await expect(bent).toHaveCount(2)
  await strength.press('Home')
  await expect(bent).toHaveCount(0)
  await strength.press('End')
  await expect(bent).toHaveCount(2)
  // Escape takes it back, Return keeps it, and undo is one step.
  await page.keyboard.press('Escape')
  await expect(summary).toHaveCount(0)
  await expect(bent).toHaveCount(0)
  await click(page, 'inspector.curve.fade')
  await expect(bent).toHaveCount(2)
  await page.keyboard.press('Enter')
  await expect(summary).toHaveCount(0)
  await expect(bent).toHaveCount(2)
  await page.keyboard.press('Control+z')
  await expect(bent).toHaveCount(0)

  // The whole roll with one estimate.
  await click(page, 'inspector.curve.fade')
  await click(page, 'canvas.fade-group')
  await expect(summary).toContainText(/按 \d+ 张估算 · 1 张灰色太少/)
  await click(page, 'canvas.fade-apply')
  await expect(status.filter({ hasText: /已还原 \d+ 张的褪色/ })).toBeVisible()
  await expect(bent).toHaveCount(2)
  await cells.nth(1).click()
  await expect(bent).toHaveCount(2)
  // Asked again, the curves are replaced only after a question.
  await click(page, 'inspector.curve.fade')
  await expect(page.getByRole('dialog')).toContainText('替换红、绿、蓝曲线？')
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+z')
  await expect(bent).toHaveCount(0)

  // Too little grey changes nothing. It is in the photo menu as well.
  await cells.nth(2).click()
  await page.getByRole('navigation').getByRole('button', { name: '显影' }).click()
  await submenu(page, 'correction').click()
  await page.getByRole('menuitem', { name: '还原褪色' }).click()
  await expect(summary).toHaveText('画面里从暗到亮的灰色太少，无法判断褪色')
  await expect(strength).toHaveCount(0)
  await click(page, 'canvas.fade-discard')
  await expect(bent).toHaveCount(0)
})
