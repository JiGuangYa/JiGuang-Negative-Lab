import { test, expect } from '@playwright/test'
import { load, feature } from './helpers'

test('a photo starts with its thumbnail and keeps its shape when it is sharp', async ({ page }) => {
  await load(page, 'decoding=900', 'paused')
  await page.keyboard.press('ArrowRight')
  // Let the thumbnail request through, keeping the full decode pending.
  await page.clock.runFor(100)
  const canvas = feature(page, 'preview.ahead')
  await expect.poll(() => canvas.evaluate((c: HTMLCanvasElement) => !c.dataset.sharp && c.width <= 320 && c.width > 0 && !!c.closest('[aria-busy=true]') &&
    c.getContext('2d')!.getImageData(c.width / 2, c.height / 2, 1, 1).data[3] === 255)).toBe(true)
  const early = (await canvas.boundingBox())!
  await page.clock.resume()
  await expect(canvas).toHaveAttribute('data-sharp', 'true')
  const sharp = (await canvas.boundingBox())!
  expect(sharp).toEqual(early)
  expect(await canvas.evaluate((c: HTMLCanvasElement) => c.width)).toBeGreaterThan(320)
})
