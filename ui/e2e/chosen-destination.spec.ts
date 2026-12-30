import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

test('choosing the same folder twice refreshes the draft and cancelling restores the saved choice', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+Shift+e')
  const dialog = page.getByRole('dialog')
  await expect(dialog).toContainText('JNL Exports')
  for (let pick = 0; pick < 2; pick++) {
    await feature(page, 'export.folder').press('Enter')
    await expect(dialog).toContainText('D:\\Studio')
    await expect(feature(page, 'export.same-name.effect')).toBeVisible()
  }
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  await page.keyboard.press('Control+Shift+e')
  await expect(dialog).toContainText('JNL Exports')
  await click(page, 'export.folder')
  await expect(dialog).toContainText('D:\\Studio')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(dialog).toContainText('D:\\Studio\\')
})
