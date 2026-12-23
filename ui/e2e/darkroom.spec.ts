import { test, expect } from '@playwright/test'
import { feature, load } from './helpers'

test('J toggles the clipping warning and the histogram reports the share', async ({ page }) => {
  await load(page)
  const overlay = page.locator('[data-feature="preview.clipping"]').first()
  await expect(overlay).toBeHidden()
  await page.keyboard.press('j')
  await expect(overlay).toBeVisible()
  const painted = () =>
    overlay.locator('canvas').evaluate((el: HTMLCanvasElement) => {
      const data = el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data
      return data.some((v, i) => i % 4 === 3 && v > 0)
    })
  const slider = feature(page, 'inspector.develop.exposure').locator('input[type=number]')
  await slider.fill('2')
  await slider.press('Enter')
  await expect.poll(painted).toBe(true)
  const share = feature(page, 'inspector.clipping').getByRole('button').last()
  await expect(share).toHaveAttribute('data-clipped', 'true')
  await share.click()
  await expect(overlay).toBeHidden()
})
