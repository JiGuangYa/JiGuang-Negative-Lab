import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, submenu, tab } from './helpers'

const menu = async (page: Page, index: number, name: string) => {
  await page.locator('nav button').nth(index).click()
  await submenu(page, name).click()
  return page.locator('[data-submenu]')
}
const pixel = (page: Page) =>
  page.locator('main canvas').first().evaluate((el: HTMLCanvasElement) => {
    const copy = document.createElement('canvas')
    copy.width = copy.height = 1
    const at = copy.getContext('2d')!
    at.drawImage(el, 0, 0, 1, 1)
    return [...at.getImageData(0, 0, 1, 1).data].join()
  })

test('a slide is shown as scanned and keeps the settings of the negative', async ({ page }) => {
  await load(page, 'lang=en')
  const status = feature(page, 'preview.status')
  await expect(status).toContainText('Positive')
  const exposure = feature(page, 'inspector.develop.exposure').locator('input[type=range]')
  await exposure.fill('1')
  const before = await exposure.inputValue()
  const kinds = await menu(page, 4, 'filmKind')
  await expect(feature(kinds, 'edit.negative')).toBeDisabled()
  await expect(feature(kinds, 'edit.negative')).toHaveAttribute('aria-checked', 'true')
  await feature(kinds, 'edit.slide').click()
  await expect(status).toContainText('Slide')
  await expect(feature(page, 'inspector.develop.dmin')).toHaveCount(0)
  await expect(feature(page, 'inspector.develop.method')).toHaveCount(0)
  await expect(page.getByText('A slide is already a positive')).toBeVisible()
  await expect(exposure).toHaveValue('0')
  // The tools that belong to every picture stay.
  await tab(page, 'local')
  await expect(feature(page, 'inspector.local.add')).toBeEnabled()
  await expect(feature(page, 'inspector.local.sample')).toBeEnabled()
  await tab(page, 'frame')
  await expect(feature(page, 'inspector.frame.fit')).toHaveCount(0)
  await expect(feature(page, 'inspector.frame.sprockets')).toHaveCount(0)
  await expect(feature(page, 'inspector.frame.crop')).toBeEnabled()
  await tab(page, 'develop')
  await exposure.fill('0.5')
  await click(page, 'edit.negative')
  await expect(status).toContainText('Positive')
  await expect(exposure).toHaveValue(before)
  // One step back is the slide again, with its own look.
  await page.keyboard.press('Control+z')
  await expect(status).toContainText('Slide')
  await expect(exposure).toHaveValue('0.5')
})

test('every selected photo is marked from the photo menu and leaves the negatives', async ({ page }) => {
  await load(page, 'lang=en')
  const pending = feature(page, 'library.unconverted').locator('[data-feature="library.counts"]')
  const before = Number(await pending.textContent())
  await page.keyboard.press('Control+a')
  await page.locator('[data-feature="contact.select"]').first().click({ button: 'right' })
  await submenu(page, 'filmKind').hover()
  await page.getByRole('menuitemradio', { name: 'Treat as slide film' }).click()
  await expect(page.locator('[data-feature="contact.negative"]')).toHaveCount(0)
  await expect.poll(async () => Number((await pending.textContent()) || 0)).toBeLessThan(before)
  // Nothing is left for the batch, and it says why.
  await page.locator('nav button').nth(5).click()
  await feature(page, 'edit.batch').click()
  await expect(page.getByRole('status').filter({ hasText: /skipped \d+ slides/ })).toBeVisible()
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'contact.negative')).toBeVisible()
})

test('a roll of slides stays one for the photos added later', async ({ page }) => {
  await load(page, 'lang=en')
  const roll = feature(page, 'library.roll')
  await roll.click({ button: 'right' })
  await submenu(page, 'rollFilmKind').hover()
  await feature(page, 'library.slides').click()
  await expect(page.getByRole('status').filter({ hasText: 'Photos added later will be too' })).toBeVisible()
  await roll.click({ button: 'right' })
  await expect(feature(page, 'library.batch')).toBeDisabled()
  await expect(feature(page, 'library.export')).toHaveCount(0)
  await submenu(page, 'rollOutput').hover()
  await expect(feature(page, 'library.export')).toBeEnabled()
  await feature(page, 'library.add').click()
  await roll.click()
  await expect(page.locator('[data-feature="contact.negative"]')).toHaveCount(0)
  await roll.click({ button: 'right' })
  await submenu(page, 'rollFilmKind').hover()
  await feature(page, 'library.negatives').click()
  await expect(feature(page, 'preview.status')).not.toContainText('Slide')
})

test('the palette finds both ways', async ({ page }) => {
  await load(page, 'lang=en')
  const before = await pixel(page)
  await page.keyboard.press('Control+k')
  await feature(page, 'shell.palette').locator('input').fill('slide film')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('Enter')
  await expect(feature(page, 'preview.status')).toContainText('Slide')
  await expect.poll(() => pixel(page)).not.toBe(before)
})
