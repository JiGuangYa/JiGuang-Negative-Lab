import { test, expect, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

async function capture(page: Page, name: string) {
  const root = process.env.JNL_SAFETY_SHOTS
  if (root) await page.screenshot({ path: root + '/safety-' + name + '.png' })
}

for (const theme of ['light', 'dark']) {
  test('find originals across rolls, cancel and undo in ' + theme, async ({ page }) => {
    await load(page, 'lang=en&theme=' + theme)
    await click(page, 'library.missing')
    await click(page, 'library.find-originals')
    const accept = page.getByRole('button', { name: 'Relink all' })
    await expect(accept).toBeVisible()
    await capture(page, 'relink-' + theme)
    await page.keyboard.press('Escape')
    await expect(feature(page, 'preview.offline')).toBeVisible()
    await click(page, 'library.find-originals')
    await accept.click()
    await expect(feature(page, 'library.find-originals')).toBeDisabled()
    await page.keyboard.press('Control+z')
    await expect(feature(page, 'library.find-originals')).toBeEnabled()
  })
}
