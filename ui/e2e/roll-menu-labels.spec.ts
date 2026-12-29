import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

for (const language of ['en', 'zh-Hans', 'zh-Hant', 'ja']) {
  test('the roll list menu shows all three labels in ' + language, async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 })
    await load(page, 'lang=' + language + '&text=larger')
    await page.locator('aside h2 button[aria-haspopup=menu]').first().click()
    const choices = page.getByRole('menuitemradio')
    await expect(choices).toHaveCount(3)
    for (const choice of await choices.all()) {
      const label = await choice.getAttribute('aria-label')
      expect(label).toBeTruthy()
      expect.soft(await choice.innerText()).toBe(label)
      await expect(choice).toBeInViewport({ ratio: 1 })
      expect.soft(await choice.evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(1)
    }
    await choices.first().focus()
    await page.keyboard.press('ArrowDown')
    await expect(choices.nth(1)).toBeFocused()
    await page.keyboard.press('Enter')
    await expect(feature(page, 'library.roll-group')).toBeVisible()
  })
}
