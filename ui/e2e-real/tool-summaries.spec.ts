import { expect, test } from '@playwright/test'
import { copyFileSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature, submenu } from '../e2e/helpers'
import { type Language, translate } from '../src/i18n'
import { convert, negative, run, sandbox } from './host'

test('photo tools use the page language even when Studio has no translation bundle', async () => {
  const root = sandbox()
  const original = negative(root)
  // Identical exposures cannot establish recurring dust across different scenes.
  const copies = [2, 3, 4].map((n) => {
    const file = join(root, '0' + n + '-negative.bmp')
    copyFileSync(original, file)
    return file
  })
  await run(root, [[original, ...copies]], async (page) => {
    const lang = await page.locator('html').getAttribute('lang') as Language
    await convert(page)
    await click(page, 'inspector.curve.grey-pair')
    await expect(feature(page, 'canvas.grey-summary')).toHaveText(translate(lang, 'grey.first'))
    await click(page, 'canvas.grey-discard')
    await expect(feature(page, 'canvas.grey-summary')).toHaveCount(0)

    await click(page, 'inspector.curve.fade')
    const fade = feature(page, 'canvas.fade-summary')
    await expect(fade).toBeVisible()
    const measured = ['fade.ready', 'fade.even', 'fade.unclear'].map((key) => translate(lang, key))
    await expect.poll(async () => {
      const text = await fade.innerText()
      return measured.some((message) => text.startsWith(message))
    }).toBe(true)
    await click(page, 'canvas.fade-discard')
    await expect(fade).toHaveCount(0)

    for (const [group, action, key] of [
      ['evenness', 'library.white-source', 'whiteSource.empty'],
      ['copyStand', 'library.fixed-dust', 'fixedDust.few'],
    ]) {
      await feature(page, 'library.roll').click({ button: 'right' })
      await submenu(page, group).click()
      await click(page, action)
      const dialog = page.getByRole('dialog')
      await expect(dialog.getByRole('status')).toHaveText(translate(lang, key))
      await page.keyboard.press('Escape')
      await expect(dialog).toHaveCount(0)
    }
  })
})
