import { expect, test } from '@playwright/test'
import { click, feature, load, shot, submenu } from './helpers'

const toast = 'main [role=status].acrylic'
const cells = '[data-feature="contact.select"]'

test('photos are laid out on paper and sent to a printer', async ({ page }) => {
  await load(page, '', 'paused')
  await page.locator(cells).first().click()
  await page.locator(cells).nth(1).click({ modifiers: ['Shift'] })
  await page.locator(cells).nth(1).click({ button: 'right' })
  await submenu(page, 'output').click()
  await shot(page, 'photo-print-menu')
  await click(page, 'photoprint.show')
  const dialog = page.getByRole('dialog'), preview = feature(page, 'photoprint.preview').locator('canvas')
  await expect(preview).toBeVisible()
  await expect(dialog).toContainText('A4')
  await expect(dialog).toContainText('sRGB')
  await page.clock.runFor(40) // Release the debounced print preview.
  // White paper around the photo, the photo in the middle.
  const pixel = (x: number, y: number) =>
    preview.evaluate((c: HTMLCanvasElement, [x, y]) => {
      const copy = new OffscreenCanvas(c.width, c.height).getContext('2d')!
      copy.drawImage(c, 0, 0)
      return [...copy.getImageData(c.width * x, c.height * y, 1, 1).data].slice(0, 3)
    }, [x, y])
  await expect.poll(() => pixel(0.01, 0.01)).toEqual([255, 255, 255])
  await shot(page, 'photo-print')

  await expect(dialog).not.toContainText(/裁掉|cut off/)
  await feature(page, 'photoprint.fit').selectOption('fill')
  await expect(dialog).toContainText(/裁掉|cut off/)
  await feature(page, 'photoprint.margin').locator('input[type=range]').fill('20')
  await feature(page, 'photoprint.page').getByRole('button').last().click()
  await expect(feature(page, 'photoprint.page')).toContainText('2')
  await page.clock.runFor(40)
  await shot(page, 'photo-print-fill')
  await click(page, 'photoprint.print')
  await click(page, 'photoprint.cancel')
  // Cancelled, the panel stays for another try.
  await expect(feature(page, 'photoprint.progress')).toHaveCount(0)
  await click(page, 'photoprint.print')
  await expect(feature(page, 'photoprint.progress')).toBeVisible()
  await shot(page, 'photo-print-progress')
  await page.clock.resume()
  await expect(dialog).toHaveCount(0, { timeout: 10000 })
  await expect(page.locator(toast)).toContainText(/已送到打印机：2|Pages sent to the printer: 2/)

  // The settings are offered again; the keys open the same panel.
  await page.keyboard.press('Control+Alt+p')
  await expect(feature(page, 'photoprint.fit')).toHaveValue('fill')
  await expect(feature(page, 'photoprint.left')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)

  // Photos that cannot be printed are named.
  await page.locator(cells).first().click()
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Control+Alt+p')
  await expect(feature(page, 'photoprint.left')).toContainText(/KAM_\d+\.tif/)
  await shot(page, 'photo-print-left')
})

test('a contact sheet goes to the printer', async ({ page }) => {
  await load(page, '', 'paused')
  await page.keyboard.press('Control+p')
  await click(page, 'print.send')
  await expect(feature(page, 'print.progress')).toBeVisible()
  await page.clock.resume()
  await expect(feature(page, 'print.sent')).toContainText('96')
  await shot(page, 'print-sent')
  await page.keyboard.press('Escape')
  await expect(page.getByRole('dialog')).toHaveCount(0)
})
