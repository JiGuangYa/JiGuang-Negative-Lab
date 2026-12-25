import { expect, test } from '@playwright/test'
import { click, feature, load, shot, submenu, tab } from './helpers'

test('photos changed since their export are marked and exported again', async ({ page }) => {
  await load(page, 'lang=en')
  const cells = page.locator('[data-feature="contact.select"]'),
    badges = page.locator('[data-feature="contact.changed"]'),
    queue = page.locator('dialog[data-feature="queue.show"]')
  await tab(page, 'info')
  const info = feature(page, 'inspector.info.exported')
  await expect(info).toContainText('Not exported')
  await expect(feature(page, 'inspector.info.exported-file')).toHaveCount(0)

  await page.keyboard.press('Control+Shift+e')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(queue).toContainText('Complete')
  await page.keyboard.press('Escape')
  await expect(info).not.toContainText('Not exported')
  await expect(badges).toHaveCount(0)
  await click(page, 'inspector.info.exported-file')
  await expect(page.getByText(/-JNL\.jpg/).first()).toBeVisible()

  // A rating leaves the file up to date; an edit does not, until it is undone.
  await page.keyboard.press('3')
  await expect(badges).toHaveCount(0)
  await page.keyboard.press(']')
  await feature(page, 'preview.hud.rotate-right').click()
  await expect(badges).toHaveCount(1)
  await expect(page.getByText('Changed since export').first()).toBeVisible()
  await expect(cells.first()).toHaveAccessibleName(/Changed since export/)
  await page.keyboard.press('Control+z')
  await expect(badges).toHaveCount(0)
  await page.keyboard.press('Control+Shift+z')
  await expect(badges).toHaveCount(1)
  await shot(page, 'export-changed')

  await click(page, 'contact.filter')
  await feature(page, 'contact.exported').selectOption('changed')
  await expect(cells).toHaveCount(1)
  await feature(page, 'contact.exported').selectOption('never')
  await expect(badges).toHaveCount(0)
  await click(page, 'contact.reset')
  await page.keyboard.press('Escape')
  await feature(page, 'workspace.search').fill('is:changed')
  await expect(cells).toHaveCount(1)
  await feature(page, 'workspace.search').fill('')

  // From the photo, and from the roll.
  await cells.first().click({ button: 'right' })
  await submenu(page, 'photoOutput').click()
  await click(page, 'export.changed')
  await expect(feature(page, 'export.summary')).toContainText('1 frame')
  await page.keyboard.press('Escape')
  await page.locator('[data-feature="library.roll"]').first().click({ button: 'right' })
  await submenu(page, 'rollOutput').click()
  await click(page, 'library.export-changed')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(queue).toContainText('Complete')
  await page.keyboard.press('Escape')
  await expect(badges).toHaveCount(0)
})
