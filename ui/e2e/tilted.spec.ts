import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, preview, tab } from './helpers'

const angle = (page: Page) => feature(page, 'inspector.frame.straighten').locator('input').last()
const box = async (page: Page, selector: string) => (await page.locator(selector).first().boundingBox())!
const outline = '[data-feature="canvas.aperture"] rect'
/** The tool that was chosen has its picture on screen. */
const still = async (page: Page, selector: string) => {
  let last = ''
  await expect.poll(async () => {
    const now = JSON.stringify(await box(page, selector)),
      same = now === last
    last = now
    return same
  }).toBe(true)
}
/** How light the canvas is along a line of the picture, from its top left. */
const pixels = (page: Page, points: [number, number][]) =>
  page.locator('main canvas').first().evaluate((el, at) => {
    const canvas = el as HTMLCanvasElement,
      data = canvas.getContext('2d')?.getImageData(0, 0, canvas.width, canvas.height)
    return at.map(([x, y]) => {
      const n = 4 * (Math.floor(y * (canvas.height - 1)) * canvas.width + Math.floor(x * (canvas.width - 1)))
      return data ? Array.from(data.data.slice(n, n + 4)) : []
    })
  }, points)

test('the hint of the crop makes way for the hand', async ({ page }) => {
  await load(page)
  await page.keyboard.press('r')
  const hint = page.getByRole('status').filter({ hasText: '拖动四角或四边调整' })
  await expect(hint).toBeVisible()
  await still(page, '[data-feature="canvas.crop"]')
  const crop = await box(page, '[data-feature="canvas.crop"]')
  await page.mouse.move(crop.x + crop.width / 2, crop.y + crop.height / 2)
  await page.mouse.down()
  await expect(hint).toHaveCount(0, { timeout: 1000 })
  await page.mouse.up()
})

test('one click sets tilted film upright and frames it', async ({ page }) => {
  await load(page, 'tilt=4')
  await tab(page, 'frame')
  await click(page, 'inspector.frame.fit')
  await expect(page.getByText('已框到画格，扶正 −4.0°')).toBeVisible()
  await expect(angle(page)).toHaveValue('-4')
  await click(page, 'inspector.frame.manual')
  await still(page, outline)
  const frame = await box(page, outline)
  // Half as high again as wide as the exposed frame of the simulated film.
  expect(frame.width / frame.height).toBeCloseTo((0.93 * 1.5) / 0.77, 1)
  await expect(feature(page, 'canvas.frame-size')).toHaveText(/^\d+ × \d+$/)
  // The clear film around the frame lies level: the same tone along its top.
  const svg = await box(page, 'main svg[viewBox="0 0 1 1"]'),
    y = (frame.y - svg.y - 4) / svg.height,
    at = (share: number) => (frame.x - svg.x + frame.width * share) / svg.width
  await expect.poll(async () => Math.max(...(await pixels(page, [[at(0.05), y], [at(0.35), y], [at(0.65), y], [at(0.95), y]])).map(
    ([r, g, b]) => Math.max(r, g, b)))).toBeLessThan(90)
  // One step for undo.
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+z')
  await expect(angle(page)).toHaveValue('0')
})

for (const [name, clicks] of [['upright', []], ['turned', ['preview.hud.rotate-right']], ['mirrored', ['preview.hud.rotate-left', 'preview.hud.flip']]] as const)
  test('the frame tool works on the ' + name + ' scan once it is straight', async ({ page }) => {
    await load(page, 'tilt=4')
    await tab(page, 'frame')
    for (const id of clicks) await click(page, id)
    await click(page, 'inspector.frame.fit')
    await click(page, 'inspector.frame.manual')
    await still(page, outline)
    const before = await box(page, outline),
      sizes = await feature(page, 'canvas.frame-size').textContent()
    // Each side alone follows the pointer; the other three stay where they are.
    for (const [side, dx, dy] of [['left', 24, 0], ['top', 0, 18], ['right', -24, 0], ['bottom', 0, -18]] as const) {
      const from = await box(page, outline),
        grip = await box(page, `[data-feature="canvas.aperture"] [data-edge="${side}"]`)
      await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2)
      await page.mouse.down()
      await page.mouse.move(grip.x + grip.width / 2 + dx, grip.y + grip.height / 2 + dy, { steps: 4 })
      await page.mouse.up()
      const want = {
        left: from.x + Math.max(0, dx), top: from.y + Math.max(0, dy),
        right: from.x + from.width + Math.min(0, dx), bottom: from.y + from.height + Math.min(0, dy),
      }
      await expect.poll(async () => {
        const r = await box(page, outline)
        return Math.max(Math.abs(r.x - want.left), Math.abs(r.y - want.top), Math.abs(r.x + r.width - want.right), Math.abs(r.y + r.height - want.bottom))
      }, side).toBeLessThan(1.5)
    }
    await expect(feature(page, 'canvas.frame-size')).not.toHaveText(sizes!)
    expect(before.width).toBeGreaterThan(0)
    // The angle is not touched, and the crop starts from the new frame.
    await page.keyboard.press('Escape')
    await expect(angle(page)).toHaveValue(name === 'mirrored' ? '4' : '-4')
    await click(page, 'inspector.frame.crop')
    const crop = '[data-feature="canvas.crop"] rect'
    await still(page, crop)
    const picture = await box(page, 'main svg[viewBox="0 0 1 1"]'),
      whole = await box(page, crop)
    expect(Math.abs(whole.width - picture.width)).toBeLessThan(2)
    expect(Math.abs(whole.height - picture.height)).toBeLessThan(2)
  })

test('the frame stops where the tilted scan ends', async ({ page }) => {
  await load(page, 'tilt=4')
  await tab(page, 'frame')
  await click(page, 'inspector.frame.fit')
  await click(page, 'inspector.frame.manual')
  await still(page, outline)
  const grip = await box(page, '[data-feature="canvas.aperture"] [data-edge="topLeft"]'),
    svg = await box(page, 'main svg[viewBox="0 0 1 1"]')
  await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2)
  await page.mouse.down()
  await page.mouse.move(svg.x - 40, svg.y - 40, { steps: 6 })
  await page.mouse.up()
  const frame = await box(page, outline)
  // Not a corner of the rectangle around the scan, which is empty there.
  expect(frame.x - svg.x + (frame.y - svg.y)).toBeGreaterThan(20)
})

test('lines help to compose and follow the key', async ({ page }) => {
  await load(page)
  await click(page, 'inspector.frame.crop')
  const lines = page.locator('[data-feature="canvas.guides"] line')
  await expect(lines).toHaveCount(8)
  await page.keyboard.press('o')
  await expect(feature(page, 'canvas.guide')).toHaveValue('golden')
  await feature(page, 'canvas.guide').selectOption('triangle')
  await expect(lines).toHaveCount(6)
  await feature(page, 'canvas.guide').selectOption('none')
  await expect(lines).toHaveCount(0)
  // Turning always shows the fine net.
  const b = (await preview(page).boundingBox())!
  await page.mouse.move(b.x + b.width / 2, b.y + b.height + 30)
  await page.mouse.down()
  await page.mouse.move(b.x + b.width / 2 + 60, b.y + b.height + 30, { steps: 3 })
  await expect(lines).toHaveCount(32)
  await page.mouse.up()
  await expect(lines).toHaveCount(0)
})

test('marks keep their place on the photo when it is turned', async ({ page }) => {
  await load(page, 'tilt=4')
  await click(page, 'heal.brush')
  const svg = (await preview(page).boundingBox())!
  await page.mouse.click(svg.x + svg.width * 0.3, svg.y + svg.height * 0.4)
  const spot = await box(page, '[data-feature="canvas.spot"]')
  expect(Math.abs(spot.x + spot.width / 2 - svg.x - svg.width * 0.3)).toBeLessThan(1.5)
  expect(Math.abs(spot.width - spot.height)).toBeLessThan(0.5)
  await page.keyboard.press('Escape')
  await click(page, 'preview.hud.rotate-right')
  await click(page, 'heal.brush')
  await expect.poll(async () => {
    const now = (await preview(page).boundingBox())!,
      at = await box(page, '[data-feature="canvas.spot"]')
    // A quarter turn to the right takes (x, y) to (1 − y, x).
    return Math.hypot((at.x + at.width / 2 - now.x) / now.width - 0.6, (at.y + at.height / 2 - now.y) / now.height - 0.3)
  }).toBeLessThan(0.01)
})
