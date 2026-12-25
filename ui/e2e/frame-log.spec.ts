import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, shot, tab } from './helpers'

const cell = (page: Page, row: number, field: string) =>
  page.locator('[role=row]').nth(row).locator(`[name="record.${field}"]`)

test('the notes of a photo read what the hand writes', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  const notes = feature(page, 'record.photo')
  const type = async (field: string, text: string) => {
    await notes.locator(`[name="record.${field}"]`).fill(text)
    await notes.locator(`[name="record.${field}"]`).press('Enter')
  }
  await type('aperture', '2.8')
  await expect(notes.locator('[name="record.aperture"]')).toHaveValue('f/2.8')
  await type('shutter', '125')
  await expect(notes.locator('[name="record.shutter"]')).toHaveValue('1/125')
  await expect(feature(page, 'record.ev')).toHaveCount(0)
  const archive = feature(page, 'inspector.info.roll-archive').locator('[name=ratedISO]')
  await archive.fill('100')
  await archive.press('Enter')
  await expect(feature(page, 'record.ev')).toHaveText('EV 9.9')

  // What cannot be read leaves the old note alone.
  await type('aperture', 'wide open')
  await expect(notes.locator('[name="record.aperture"]')).toHaveValue('f/2.8')
  await type('place', 'Kamo River')
  await notes.locator('[name="record.place"]').fill('typo')
  await page.keyboard.press('Escape')
  await expect(notes.locator('[name="record.place"]')).toHaveValue('Kamo River')
  await feature(page, 'workspace.search').fill('kamo')
  await expect(page.locator('[data-feature="contact.grid"] canvas')).toHaveCount(1)
  await shot(page, 'record-photo')
})

test('the frame log is filled in like a spreadsheet', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  await click(page, 'record.open')
  const rows = page.locator('[role=row]')
  const count = (await rows.count()) - 1
  expect(count).toBeGreaterThan(4)

  // Counting down from the end of the roll.
  await feature(page, 'record.numbering').locator('input[type=number]').fill('36')
  await feature(page, 'record.numbering').getByRole('switch').click()
  await expect(cell(page, 1, 'number')).toHaveValue('36')
  await expect(cell(page, 3, 'number')).toHaveValue('34')

  await cell(page, 1, 'aperture').fill('4')
  await page.keyboard.press('Enter')
  await expect(cell(page, 2, 'aperture')).toBeFocused()
  await page.keyboard.type('5.6')
  await page.keyboard.press('ArrowUp')
  await expect(cell(page, 1, 'aperture')).toBeFocused()
  await expect(cell(page, 2, 'aperture')).toHaveValue('f/5.6')

  // Filling also takes text that was just typed.
  await cell(page, 2, 'place').fill('Kyoto')
  await page.keyboard.press('Control+d')
  await expect(cell(page, count, 'place')).toHaveValue('Kyoto')
  await expect(cell(page, 1, 'place')).toHaveValue('')
  await expect(cell(page, 2, 'place')).toBeFocused()
  await cell(page, 2, 'date').fill('2026-10-03')
  await click(page, 'record.fill')
  await expect(cell(page, 4, 'date')).toHaveValue('2026-10-03')

  await cell(page, 3, 'shutter').fill('quick')
  await page.keyboard.press('Tab')
  await expect(feature(page, 'record.notice')).toContainText('quick')
  await click(page, 'record.import')
  await expect(cell(page, 1, 'shutter')).toHaveValue('1/125')
  await expect(feature(page, 'record.notice')).toContainText('3')
  await click(page, 'record.export')
  await expect(feature(page, 'record.notice')).toContainText('.csv')
  await shot(page, 'record-table')
  await page.keyboard.press('Escape')
  await expect(page.getByRole('dialog')).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'record.photo').locator('[name="record.shutter"]')).toHaveValue('')
})

test('photos line up by frame number and the roll menu opens the log', async ({ page }) => {
  await load(page)
  const rolls = feature(page, 'library.roll')
  await rolls.click({ button: 'right' })
  await click(page, 'library.records')
  await feature(page, 'record.numbering').getByRole('switch').click()
  await page.getByRole('dialog').getByRole('button', { name: '完成' }).click()
  await click(page, 'contact.sort')
  await page.getByRole('button', { name: '按胶卷与帧号' }).click()
  await page.keyboard.press('Escape')
  await tab(page, 'info')
  await page.locator('[data-feature="contact.grid"] canvas').first().click()
  await expect(feature(page, 'record.photo').locator('[name="record.number"]')).not.toHaveValue('1')
})
