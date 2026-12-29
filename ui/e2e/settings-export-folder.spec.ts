import { expect, test } from '@playwright/test'
import { click, load } from './helpers'

for (const leave of ['Escape', 'switch tabs']) {
  test('discard a folder chosen in Export settings on ' + leave, async ({ page }) => {
    await load(page, 'lang=en')
    const dialog = page.getByRole('dialog')
    const exportTab = dialog.getByRole('tab', { name: /export/i })
    await page.keyboard.press('Control+,')
    await exportTab.click()
    await expect(dialog).toContainText('JNL Exports')
    await click(page, 'export.folder')
    await expect(dialog).toContainText('D:\\Studio')
    if (leave === 'switch tabs') {
      await page.getByRole('tab', { name: 'General', exact: true }).click()
      await exportTab.click()
      await expect(dialog).toContainText('JNL Exports')
    }
    await page.keyboard.press('Escape')
    await expect(dialog).toHaveCount(0)
    await page.keyboard.press('Control+Shift+e')
    await expect(dialog).toContainText('JNL Exports')
    await page.keyboard.press('Escape')
    await expect(dialog).toHaveCount(0)
    await page.keyboard.press('Control+,')
    await exportTab.click()
    await click(page, 'export.folder')
    await expect(dialog).toContainText('D:\\Studio')
    await dialog.getByRole('button', { name: 'Save', exact: true }).press('Enter')
    await expect(dialog).toHaveCount(0)
    await page.keyboard.press('Control+Shift+e')
    await expect(dialog).toContainText('D:\\Studio')
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(dialog).toContainText('D:\\Studio\\')
  })
}
