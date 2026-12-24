import { test, expect } from '@playwright/test'
import { feature, click, load, preview, drag } from './helpers'

test('navigator follows the viewport without moving the floating controls', async ({ page }) => {
  await load(page)
  const nav = feature(page, 'preview.navigator')
  await expect(nav).toHaveCount(0)
  await page.keyboard.press('z')
  const box = (await nav.boundingBox())!
  const top = (await feature(page, 'preview.status').boundingBox())!
  expect(box.y).toBeGreaterThan(top.y + top.height)
  const before = (await preview(page).boundingBox())!
  await nav.locator('canvas').click({ position: { x: 2, y: 2 } })
  await expect.poll(async () => (await preview(page).boundingBox())!.x).toBeGreaterThan(before.x)
  await drag(page, nav.locator('canvas'), 100, 80)
  await expect.poll(async () => (await preview(page).boundingBox())!.x).toBeLessThan(before.x)
  await click(page, 'preview.zoom')
  await expect(nav).toHaveCount(0)
})

test('dust contrast only covers the photo while the brush is active', async ({ page }) => {
  await load(page)
  await click(page, 'heal.brush')
  const toggle = feature(page, 'heal.contrast')
  const overlay = feature(page, 'preview.clipping').locator('canvas')
  await expect(overlay).toBeHidden()
  await toggle.click()
  await expect(overlay).toBeVisible()
  expect(await overlay.evaluate((el: HTMLCanvasElement) => {
    const bytes = el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data
    return bytes.some((v, i) => i % 4 === 0 && v > 0) &&
      bytes.every((v, i) => i % 4 !== 0 || (v === bytes[i + 1] && v === bytes[i + 2]))
  })).toBe(true)
  await page.keyboard.press('Escape')
  await expect(toggle).toHaveCount(0)
  await click(page, 'heal.brush')
  await expect(overlay).toBeHidden()
})

test('scopes draw from the displayed frame and remember the selection', async ({ page }) => {
  await load(page)
  const mode = feature(page, 'inspector.scopes')
  await expect(mode).toHaveValue('histogram')
  for (const scope of ['waveform', 'parade', 'vectorscope']) {
    await mode.selectOption(scope)
    const plot = page.locator('canvas[data-scope=' + scope + ']')
    await expect.poll(() => plot.evaluate((el: HTMLCanvasElement) =>
      el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data.some((v, i) => i % 4 !== 3 && v > 60),
    )).toBe(true)
  }
  await page.reload()
  await expect(mode).toHaveValue('vectorscope')
})
