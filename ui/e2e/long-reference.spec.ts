import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

for (const language of ['en', 'zh-Hans', 'zh-Hant', 'ja']) {
  test('long comparison names clear the picker chevron in ' + language, async ({ page }) => {
    const name = 'Long comparison sample · 調整済み露光見本 2026 · 四季景色と夕暮れの光'
    await load(page, 'lang=' + language + '&text=larger')
    await click(page, 'snapshot.save')
    await page.getByRole('dialog').locator('input').fill(name)
    await page.keyboard.press('Enter')
    await click(page, 'snapshot.compare')
    const reference = feature(page, 'compare.reference')
    await expect(reference).toHaveValue(/^snapshot:/)
    await expect(reference.locator('option:checked')).toHaveText(name)
    for (const width of [1440, 980]) {
      await page.setViewportSize({ width, height: 800 })
      await feature(page, 'compare.layout').selectOption('sideBySide')
      const clip = await reference.evaluate((el) => el.scrollWidth - el.clientWidth)
      expect.soft(clip, 'selected name fits beside the chevron at ' + width).toBeLessThanOrEqual(1)
      await expect(feature(page, 'compare.end')).toBeInViewport({ ratio: 1 })
      await reference.focus()
      await page.keyboard.press('Alt+ArrowDown')
      await expect(page.locator('select:open')).toHaveCount(1)
      await page.keyboard.press('Escape')
      await expect(reference).toHaveValue(/^snapshot:/)
    }
    await click(page, 'compare.end')
    await expect(feature(page, 'compare.stage')).toHaveCount(0)
  })
}
