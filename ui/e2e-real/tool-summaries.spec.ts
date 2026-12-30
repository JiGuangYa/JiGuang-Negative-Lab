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

test('match photos translates both the caption and the spoken label', async () => {
  const root = sandbox(), original = negative(root), second = join(root, '02-negative.bmp')
  copyFileSync(original, second)
  await run(root, [[original, second]], async (page) => {
    const lang = await page.locator('html').getAttribute('lang') as Language
    await convert(page)
    const photos = page.locator('[data-feature="contact.select"]')
    await photos.nth(1).click()
    const status = feature(page, 'preview.status')
    await expect(status).toContainText('02-negative.bmp')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    const before = await status.innerText()
    await page.keyboard.press('Control+n')
    await expect(status).not.toHaveText(before)
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await photos.first().click({ modifiers: ['Shift'] })
    await photos.first().click({ button: 'right' })
    await click(page, 'match.show')
    const card = feature(page, 'match.frame').getByRole('img')
    await expect(card).toBeVisible()
    await expect(feature(page, 'match.progress')).toHaveCount(0)
    await click(page, 'match.colour')
    await expect(card).toHaveAttribute('data-status', 'same')
    const caption = translate(lang, 'match.status.same')
    await expect(card.locator('small')).toHaveText(caption)
    await expect(card).toHaveAccessibleName('02-negative · ' + caption)
    await expect(page.getByRole('dialog').getByRole('status')).toHaveText(translate(lang, 'match.hint'))
    await page.keyboard.press('Escape')
    await expect(page.getByRole('dialog')).toHaveCount(0)
  })
})
