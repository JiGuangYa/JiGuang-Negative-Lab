import { test, expect } from '@playwright/test'
import { feature, click, load, preview, drag, tab } from './helpers'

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

test('mask parts combine a movable gradient with sampled colour and tone', async ({ page }) => {
  await load(page, 'lang=en')
  await tab(page, 'local')
  await click(page, 'inspector.local.add')
  const local = page.locator('div[data-feature="inspector.local"]')
  const kind = local.getByRole('combobox', { name: 'Type', exact: true })
  const areas = feature(page, 'inspector.local.components')
  await kind.selectOption('linear')
  const mid = feature(page, 'canvas.gradient').locator('circle').nth(1)
  const before = (await mid.boundingBox())!
  await drag(page, mid, 38, 0)
  await expect.poll(async () => (await mid.boundingBox())!.x).toBeGreaterThan(before.x + 25)
  await click(page, 'inspector.local.overlay')
  const overlay = page.locator('[data-mask-tint]')
  await expect.poll(() => overlay.evaluate((el: HTMLCanvasElement) =>
    el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data.some((v, i) => i % 4 === 3 && v > 80),
  )).toBe(true)
  await local.getByRole('button', { name: 'Subtract area' }).click()
  await expect(areas).toHaveValue('1')
  await kind.selectOption('color')
  const swatch = local.locator('[data-sample]')
  const initial = await swatch.getAttribute('style')
  await preview(page).click()
  await expect(swatch).not.toHaveAttribute('style', initial!)
  await local.getByRole('button', { name: 'Add area' }).click()
  await kind.selectOption('luminance')
  await preview(page).click()
  await expect(swatch).not.toHaveAttribute('style', initial!)
  await local.getByText('Invert', { exact: true }).click()
  await local.getByRole('button', { name: 'Remove area' }).click()
  await expect(areas.locator('option')).toHaveCount(2)
  await click(page, 'inspector.local.overlay')
  await expect(overlay).toHaveCount(0)
})

test('four corners set the crop and keystone together and undo in one step', async ({ page }) => {
  await load(page)
  await page.keyboard.press('r')
  const initial = await feature(page, 'canvas.dimensions').textContent()
  await click(page, 'canvas.perspective')
  const handles = page.locator('[data-perspective] circle')
  await expect(handles).toHaveCount(4)
  await drag(page, handles.first(), 15, 0)
  await drag(page, handles.nth(1), -15, 0)
  await page.keyboard.press('Enter')
  await expect(feature(page, 'canvas.perspective')).toHaveCount(0)
  await page.keyboard.press('r')
  await expect(feature(page, 'canvas.dimensions')).not.toHaveText(initial!)
  await page.keyboard.press('Enter')
  await page.keyboard.press('Control+z')
  await page.keyboard.press('r')
  await expect(feature(page, 'canvas.dimensions')).toHaveText(initial!)
})

test('visible-light strokes remain proposals until accepted', async ({ page }) => {
  await load(page)
  await tab(page, 'local')
  await click(page, 'heal.detect')
  const hint = feature(page, 'heal.strokes')
  const stroke = feature(page, 'canvas.heal').locator('polyline[stroke-linecap="round"]').last()
  await expect(hint).toBeVisible()
  expect((await stroke.getAttribute('points'))!.split(' ').length).toBeGreaterThan(1)
  await expect(stroke.locator('..')).toHaveAttribute('stroke-dasharray', '5 3.5')
  await click(page, 'heal.accept')
  await expect(hint).toHaveCount(0)
  await expect(stroke.locator('..')).not.toHaveAttribute('stroke-dasharray')
  await page.keyboard.press('Control+z')
  await expect(hint).toBeVisible()
  await click(page, 'heal.discard')
  await expect(hint).toHaveCount(0)
})
