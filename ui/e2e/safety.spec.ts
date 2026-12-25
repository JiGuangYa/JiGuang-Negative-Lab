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

for (const theme of ['light', 'dark']) {
  test('preview a roll by date and skip an unreadable backup in ' + theme, async ({ page }) => {
    await load(page, 'lang=en&theme=' + theme)
    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.history')
    const picker = page.getByRole('combobox', { name: 'Backup date' })
    const restore = page.getByRole('button', { name: 'Restore this roll' })
    await expect(restore).toBeDisabled()
    await picker.selectOption({ index: 3 })
    await expect(page.getByText(/This backup is unreadable/)).toBeVisible()
    await expect(restore).toBeDisabled()
    await picker.selectOption({ index: 2 })
    await expect(page.getByText(/Missing LUTs · Amber/)).toBeVisible()
    await capture(page, 'history-' + theme)
    await restore.click()
    await expect(restore).toHaveCount(0)
    await page.keyboard.press('Control+z')
    await expect(feature(page, 'edit.undo')).toBeDisabled()
  })
}

for (const theme of ['light', 'dark']) {
  test('choose an archive disk and cancel a scheduled restore in ' + theme, async ({ page }) => {
    await load(page, 'lang=en&theme=' + theme)
    await page.keyboard.press('Control+,')
    const archive = feature(page, 'settings.archive')
    await archive.getByRole('button', { name: /Choose backup folder/ }).click()
    await expect(archive).toContainText('Backups')
    await archive.getByRole('button', { name: 'Back up now' }).click()
    await archive.scrollIntoViewIfNeeded()
    await capture(page, 'archive-' + theme)
    await archive.getByRole('button', { name: /Restore from backup folder/ }).click()
    await page.getByRole('button', { name: 'Restore on next launch' }).click()
    await expect(archive).toContainText('Quit and reopen JNL')
    await archive.getByRole('button', { name: 'Cancel restore' }).click()
    await archive.getByRole('button', { name: 'Stop daily backups' }).click()
    await expect(archive).not.toContainText('Backups')
    await expect(archive.getByRole('button', { name: 'Back up now' })).toHaveCount(0)
  })
}

for (const theme of ['light', 'dark']) {
  test('copy paired photos from a card and keep originals after undo in ' + theme, async ({ page }) => {
    await load(page, 'lang=en&card&theme=' + theme)
    const rolls = page.locator('[data-feature="library.roll"]')
    const before = await rolls.count()
    await click(page, 'shell.import')
    await expect(feature(page, 'shell.card-import')).toContainText('RAW and JPEG')
    await capture(page, 'card-' + theme)
    await page.keyboard.press('Escape')
    await expect(rolls).toHaveCount(before)
    await click(page, 'shell.import')
    await page.getByRole('button', { name: 'Copy and import' }).click()
    await expect(feature(page, 'shell.card-import')).toContainText('D:/Studio/100CAM')
    await capture(page, 'destination-' + theme)
    await page.getByRole('button', { name: 'Save a second copy…' }).click()
    await expect(rolls).toHaveCount(before + 1)
    await expect(page.getByRole('status').filter({ hasText: 'Verified 2 files' })).toBeVisible()
    await page.keyboard.press('Control+z')
    await expect(rolls).toHaveCount(before)
    await expect(page.getByRole('status').filter({ hasText: 'Copies remain' })).toBeVisible()
    await click(page, 'shell.import')
    await page.getByRole('button', { name: 'Link directly' }).click()
    await expect(rolls).toHaveCount(before + 1)
  })
}

test('a failed copy never reports safe removal', async ({ page }) => {
  await load(page, 'lang=en&card&cardFail')
  await click(page, 'shell.import')
  await page.getByRole('button', { name: 'Copy and import' }).click()
  await page.getByRole('button', { name: 'Start copying' }).click()
  await expect(page.getByRole('status').filter({ hasText: 'Nothing was imported' })).toBeVisible()
  await expect(page.getByText(/You can remove the card/)).toHaveCount(0)
  await expect(feature(page, 'edit.undo')).toBeDisabled()
})
