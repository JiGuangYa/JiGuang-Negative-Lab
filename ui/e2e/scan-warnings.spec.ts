import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

const shots = process.env.JNL_SHOTS
const picture = async (page: Page, name: string) => {
  if (shots) await page.screenshot({ path: shots + '/' + name + '.png', animations: 'disabled' })
}

for (const theme of ['dark', 'light'])
  test('a badly scanned photo carries a quiet mark that says why, ' + theme, async ({ page }) => {
    await load(page, 'theme=' + theme)
    const photo = page.locator('[data-feature="contact.select"]').nth(2)
    const mark = feature(photo, 'contact.scan-warning')
    await expect(mark).toBeVisible()
    await expect(photo).toHaveAttribute('aria-label', /翻拍过曝/)
    await expect(page.locator('[data-feature="contact.select"]').nth(0)).not.toHaveAttribute('aria-label', /翻拍/)
    await mark.hover()
    await expect(page.locator('[role=tooltip]')).toContainText('翻拍过曝')
    await picture(page, 'scan-warning-' + theme)
    // Nothing is held back.
    await photo.click()
    await expect(feature(page, 'edit.convert')).toBeEnabled()
  })

test('a tethered scan is judged while the film lies on the stand', async ({ page }) => {
  await load(page, 'lang=en')
  await feature(page, 'library.roll').click({ button: 'right' })
  await submenu(page, 'copyStand').click()
  await click(page, 'library.tether')
  await feature(page, 'tether.folder').getByRole('button').click()
  await click(page, 'tether.start')
  await expect(feature(page, 'tether.status')).toContainText('3')
  await expect(feature(page, 'tether.scan-warning')).toContainText('Overexposed')
  await feature(page, 'tether.scan-warning').hover()
  await expect(page.locator('[role=tooltip]')).toContainText('shoot it again')
  await picture(page, 'scan-warning-tether')
})
