import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, runWithFrames } from './helpers'

// What the hand expects of the window: the movements of someone who scans,
// culls and prints film. The rules behind them are tested in HabitTests.swift.
const outline = (page: Page) => page.locator('[data-feature="canvas.crop"] rect').first()
const box = async (page: Page) => (await outline(page).boundingBox())!
const layer = (page: Page) => page.locator('main svg[viewBox="0 0 1 1"]')
const photo = async (page: Page) => (await layer(page).boundingBox())!
const near = (a: number, b: number, by = 1.5) => expect(Math.abs(a - b), `${a} ≈ ${b}`).toBeLessThanOrEqual(by)
const center = (b: { x: number; y: number; width: number; height: number }) => ({ x: b.x + b.width / 2, y: b.y + b.height / 2 })
const status = (page: Page) => feature(page, 'preview.status')

async function crop(page: Page) {
  await load(page)
  await click(page, 'inspector.frame.crop')
  await expect(outline(page)).toBeVisible()
  // Start with a frame that has room on all sides.
  const full = await box(page)
  await pull(page, [full.x + full.width, full.y + full.height], [-160, -110])
  await pull(page, [full.x, full.y], [120, 90])
  return box(page)
}
async function pull(page: Page, from: [number, number], by: [number, number], keys: string[] = []) {
  await page.mouse.move(...from)
  await page.mouse.down()
  for (const key of keys) await page.keyboard.down(key)
  await page.mouse.move(from[0] + by[0] / 2, from[1] + by[1] / 2, { steps: 4 })
  await page.mouse.move(from[0] + by[0], from[1] + by[1], { steps: 4 })
  await page.waitForTimeout(60)
  await page.mouse.up()
  for (const key of keys) await page.keyboard.up(key)
  await page.waitForTimeout(60)
}

test('a crop edge keeps its distance to the pointer and the other edges stay', async ({ page }) => {
  const before = await crop(page)
  // Grabbed 6 px beside the line.
  await pull(page, [before.x + 6, before.y + before.height / 2], [40, 25])
  const after = await box(page)
  near(after.x, before.x + 40)
  near(after.x + after.width, before.x + before.width)
  near(after.y, before.y)
  near(after.height, before.height)
})

test('Shift keeps the shape of a free crop, Alt its middle, also when pressed late', async ({ page }) => {
  const before = await crop(page)
  await pull(page, [before.x + before.width, before.y + before.height], [40, 0], ['Shift'])
  const shaped = await box(page)
  near(shaped.width / shaped.height, before.width / before.height, 0.02)
  near(shaped.width, before.width + 40)
  await pull(page, [shaped.x + shaped.width, shaped.y + shaped.height / 2], [-30, 0], ['Alt'])
  const middle = await box(page)
  near(center(middle).x, center(shaped).x)
  near(middle.width, shaped.width - 60, 2)
})

test('dragging beside the crop turns the photo with the hand and shows the angle', async ({ page }) => {
  const frame = await crop(page)
  const at = center(frame)
  const angle = feature(page, 'inspector.frame.straighten').locator('input[type=number]')
  await page.mouse.move(at.x + 260, at.y)
  await page.mouse.down()
  await page.mouse.move(at.x + 260, at.y + 22.75, { steps: 5 })
  await expect(feature(page, 'canvas.dimensions')).toHaveText('+5.0°')
  await expect(page.locator('[data-feature="canvas.guides"] line')).toHaveCount(32)
  await page.mouse.up()
  await expect(feature(page, 'canvas.dimensions')).toContainText('×')
  await expect(page.locator('[data-feature="canvas.guides"] line')).toHaveCount(8)
  expect(Number(await angle.inputValue())).toBeCloseTo(5, 0)
})

test('Escape and Cancel discard a crop, Enter and a double-click keep it', async ({ page }) => {
  await crop(page)
  await page.keyboard.press('Enter')
  await expect(outline(page)).toHaveCount(0)
  await click(page, 'inspector.frame.crop')
  const kept = await box(page)
  await pull(page, [kept.x, kept.y], [50, 40])
  await page.keyboard.press('Escape')
  await expect(outline(page)).toHaveCount(0)
  await expect(page.getByRole('status').filter({ hasText: '已放弃这次裁剪' })).toBeVisible()
  await click(page, 'inspector.frame.crop')
  near((await box(page)).x, kept.x)
  await pull(page, [kept.x, kept.y], [50, 40])
  await click(page, 'canvas.cancel')
  await click(page, 'inspector.frame.crop')
  near((await box(page)).x, kept.x)
  await pull(page, [kept.x, kept.y], [50, 40])
  const next = await box(page)
  await page.mouse.dblclick(center(next).x, center(next).y)
  await expect(outline(page)).toHaveCount(0)
  await click(page, 'inspector.frame.crop')
  near((await box(page)).x, next.x)
})

test('arrow keys nudge the crop and browse again afterwards', async ({ page }) => {
  const before = await crop(page)
  const name = await status(page).textContent()
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('Shift+ArrowDown')
  const after = await box(page)
  expect(after.x).toBeGreaterThan(before.x + 0.5)
  expect(after.x).toBeLessThan(before.x + 6)
  expect(after.y).toBeGreaterThan(before.y + 5)
  near(after.width, before.width)
  await expect(status(page)).toHaveText(name!)
  await page.keyboard.press('Enter')
  await page.keyboard.press('ArrowRight')
  await expect(status(page)).not.toHaveText(name!)
})

test('crop grips keep their size and shape on a tall window', async ({ page }) => {
  await page.setViewportSize({ width: 1120, height: 900 })
  await load(page)
  await click(page, 'preview.hud.rotate-right')
  await click(page, 'inspector.frame.crop')
  await expect(outline(page)).toBeVisible()
  const sizes = await page.locator('[data-feature="canvas.crop"] .grip').evaluateAll((els) =>
    els.map((el) => { const b = el.getBoundingClientRect(); return [el.getAttribute('data-edge-shape'), Math.round(b.width), Math.round(b.height)] }))
  expect(sizes.filter(([shape]) => shape === 'corner')).toEqual(Array(4).fill(['corner', 12, 12]))
  // On a turned photo the sides are the ones on screen.
  expect(sizes.filter(([shape]) => shape === 'vertical')).toEqual(Array(2).fill(['vertical', 6, 22]))
  expect(sizes.filter(([shape]) => shape === 'horizontal')).toEqual(Array(2).fill(['horizontal', 22, 6]))
})

test('a double-click shows the pixels under the pointer and the next one the whole photo', async ({ page }) => {
  await load(page)
  const before = await photo(page)
  const x = before.x + before.width * 0.7, y = before.y + before.height * 0.35
  await page.mouse.dblclick(x, y)
  await expect(feature(page, 'preview.zoom').last()).toHaveText('100%')
  await expect.poll(async () => { const b = await photo(page); return Math.round(((x - b.x) / b.width) * 100) }).toBe(70)
  const zoomed = await photo(page)
  near(((y - zoomed.y) / zoomed.height) * 100, 35)
  await page.mouse.dblclick(x, y)
  await expect.poll(async () => Math.round((await photo(page)).width)).toBe(Math.round(before.width))
})

test('the wheel zooms around the pointer and the photo cannot be dragged away', async ({ page }) => {
  await load(page)
  const before = await photo(page)
  const x = before.x + before.width * 0.3, y = before.y + before.height * 0.6
  await page.mouse.move(x, y)
  for (let i = 0; i < 6; i++) await page.mouse.wheel(0, -120)
  await expect.poll(async () => (await photo(page)).width).toBeGreaterThan(before.width * 3)
  const zoomed = await photo(page)
  near(((x - zoomed.x) / zoomed.width) * 100, 30)
  near(((y - zoomed.y) / zoomed.height) * 100, 60)
  for (let i = 0; i < 8; i++) await pull(page, [x, y], [420, 200])
  const moved = await photo(page)
  near(moved.x, before.x)
  near(moved.y, before.y)
})

test('zoom and place stay while browsing, so sharpness can be compared', async ({ page }) => {
  await load(page)
  await feature(page, 'preview.detail').last().click()
  const first = await photo(page)
  await pull(page, [first.x + first.width / 2, first.y + first.height / 2], [-90, -60])
  const before = await photo(page)
  await page.keyboard.press('ArrowRight')
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  const after = await photo(page)
  near(after.width, before.width)
  near(after.x, before.x)
  near(after.y, before.y)
})

test('holding Space moves the photo while the dust brush stays in the hand', async ({ page }) => {
  await load(page)
  await click(page, 'heal.brush')
  const ring = feature(page, 'heal.ring')
  const area = await photo(page)
  const at: [number, number] = [area.x + area.width / 2, area.y + area.height / 2]
  await page.mouse.move(...at)
  await expect(ring).toBeVisible()
  const size = (await ring.boundingBox())!
  near(center(size).x, at[0])
  near(size.width, size.height, 0.5)
  await page.keyboard.press(']')
  expect((await ring.boundingBox())!.width).toBeGreaterThan(size.width)
  for (let i = 0; i < 4; i++) await page.mouse.wheel(0, -120)
  await page.waitForTimeout(100)
  const before = await photo(page)
  await page.keyboard.down('Space')
  await pull(page, at, [70, 40])
  await page.keyboard.up('Space')
  const after = await photo(page)
  near(after.x, before.x + 70)
  near(after.y, before.y + 40)
  await expect(page.locator('[data-feature="canvas.heal"] g')).toHaveCount(0)
  await pull(page, at, [8, 4])
  await expect(page.locator('[data-feature="canvas.heal"] g')).not.toHaveCount(0)
})

test('the original shows while its key is held and stays after a tap', async ({ page }) => {
  await load(page, '', 'paused')
  const positive = await status(page).textContent()
  await page.keyboard.down('\\')
  await expect(status(page)).not.toHaveText(positive!)
  await page.clock.runFor(420)
  await page.keyboard.up('\\')
  await expect(status(page)).toHaveText(positive!)
  await page.keyboard.press('\\')
  await page.clock.runFor(420)
  await expect(status(page)).not.toHaveText(positive!)
})

test('the original key returns before the delayed scan arrives', async ({ page }) => {
  await load(page, 'decoding=900', 'paused')
  const positive = (await status(page).textContent())!
  // The label changes immediately. Also check each completed canvas upload.
  const frames = await feature(page, 'preview.ahead').evaluateHandle((canvas: HTMLCanvasElement) => {
    const pixel = () => [...canvas.getContext('2d')!.getImageData(canvas.width >> 1, canvas.height >> 1, 1, 1).data]
    const paints = { before: pixel(), after: [] as number[][] }
    new MutationObserver(() => paints.after.push(pixel())).observe(canvas, { attributeFilter: ['data-sharp'] })
    return paints
  })
  for (const [index, duration] of [350, 349].entries()) {
    await page.keyboard.down('\\')
    await expect(status(page)).not.toHaveText(positive)
    await page.clock.runFor(duration)
    await page.keyboard.up('\\')
    if (duration === 349) {
      await expect(status(page)).not.toHaveText(positive)
      await page.keyboard.press('\\')
    }
    await expect(status(page)).toHaveText(positive)
    const painted = expect.poll(() => frames.evaluate(({ after }) => after.length)).toBe(index + 1)
    await runWithFrames(page, painted)
    const { before, after } = await frames.jsonValue()
    expect(after).toEqual(Array(index + 1).fill(before))
    await expect(status(page)).toHaveText(positive)
  }
})

test('a late original-key release leaves the next photo alone', async ({ page }) => {
  await load(page, '', 'paused')
  await page.keyboard.down('\\')
  await page.clock.runFor(350)
  await page.keyboard.press('ArrowRight')
  await runWithFrames(page, expect(status(page)).toHaveText(/正片 · KAM_002/))
  const next = (await status(page).textContent())!
  await page.keyboard.up('\\')
  await expect(status(page)).toHaveText(next)

  // Even coming back to this exact photo must not revive a previous press.
  await page.keyboard.press('\\')
  await expect(status(page)).not.toHaveText(next)
  await page.keyboard.down('\\')
  await expect(status(page)).toHaveText(next)
  await page.keyboard.press('ArrowLeft')
  await runWithFrames(page, expect(status(page)).toHaveText(/正片 · KAM_001/))
  await page.keyboard.press('ArrowRight')
  await runWithFrames(page, expect(status(page)).toHaveText(next))
  await page.clock.runFor(350)
  await page.keyboard.up('\\')
  await expect(status(page)).toHaveText(next)
})

test('a held original is put back if the window loses focus', async ({ page }) => {
  await load(page, '', 'paused')
  const positive = (await status(page).textContent())!
  await page.keyboard.down('\\')
  await expect(status(page)).not.toHaveText(positive)
  await page.clock.runFor(350)
  await page.evaluate(() => window.dispatchEvent(new Event('blur')))
  await expect(status(page)).toHaveText(positive)
  await page.keyboard.up('\\')
  await expect(status(page)).toHaveText(positive)
})

test('opening a menu restores the original if it was already showing', async ({ page }) => {
  await load(page, '', 'paused')
  const compare = feature(page, 'preview.compare')
  await page.keyboard.press('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.down('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'false')
  await page.clock.runFor(350)
  await page.locator('nav button').first().click()
  await expect(page.getByRole('menu')).toBeVisible()
  await expect(compare).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.press('Escape')
  await page.keyboard.up('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'true')
})

test('reopening the same comparison cannot revive a held key', async ({ page }) => {
  await load(page, '', 'paused')
  const swap = feature(page, 'compare.swap')
  await page.keyboard.press('c')
  await page.keyboard.press('\\')
  await expect(swap).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.down('\\')
  await expect(swap).toHaveAttribute('aria-pressed', 'false')
  await page.keyboard.press('Escape')
  await expect(swap).toHaveCount(0)
  await page.keyboard.press('c')
  await expect(swap).toHaveAttribute('aria-pressed', 'false')
  await page.clock.runFor(350)
  await page.keyboard.up('\\')
  await expect(swap).toHaveAttribute('aria-pressed', 'false')
})

test('the original key restores the prior side only in the same lightbox', async ({ page }) => {
  await load(page, '', 'paused')
  const box = page.getByRole('region', { name: '灯箱看片' })
  const compare = feature(box, 'preview.compare')
  await page.keyboard.press('f')
  await expect(box).toBeFocused()
  await page.keyboard.press('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.down('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'false')
  await page.clock.runFor(350)
  await page.keyboard.up('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.down('\\')
  await page.keyboard.press('Escape')
  await expect(box).toHaveCount(0)
  await page.keyboard.press('f')
  await expect(compare).toHaveAttribute('aria-pressed', 'false')
  await page.clock.runFor(350)
  await page.keyboard.up('\\')
  await expect(compare).toHaveAttribute('aria-pressed', 'false')
})

/** Stop just the first compare at the bridge, before Studio has received it. */
async function delayedLightbox(page: Page, original = false) {
  await load(page, 'lang=en', 'paused')
  await page.keyboard.press('f')
  const button = page.locator('[data-feature="preview.compare"]:visible').last()
  await expect(feature(page, 'lightbox.options')).toBeVisible()
  if (original) await page.keyboard.press('\\')
  await expect(button).toHaveAttribute('aria-pressed', String(original))
  const gate = await page.evaluateHandle(async (path) => {
    const { client, get } = await import(path)
    const invoke = client.invoke.bind(client)
    let calls = 0, deliver: (refuse: boolean) => Promise<void>
    client.invoke = (method: string, args: { type: string; action: string }, ...rest: unknown[]) => {
      if (method !== 'studio.command' || args.type !== 'lightbox' || args.action !== 'compare' || ++calls !== 1)
        return invoke(method, args, ...rest)
      return new Promise((resolve, reject) => {
        deliver = async (refuse) => {
          if (refuse) reject(new Error('Comparison refused'))
          else await invoke(method, args, ...rest).then(resolve, reject)
        }
      })
    }
    return {
      release: (refuse: boolean) => deliver(refuse),
      state: () => [calls, get().state.lightbox?.showsOriginal],
    }
  }, '/src/store.ts')
  return {
    button,
    state: () => gate.evaluate((g) => g.state()),
    release: (refuse = false) => gate.evaluate((g, reject) => g.release(reject), refuse),
  }
}

for (const exit of ['key-up', 'blur'] as const)
  test('the lightbox restores its side after a delayed compare and ' + exit, async ({ page }) => {
    const original = exit === 'blur'
    const gate = await delayedLightbox(page, original)
    await page.keyboard.down('\\')
    await page.clock.runFor(400)
    if (exit === 'blur') await page.evaluate(() => window.dispatchEvent(new Event('blur')))
    else await page.keyboard.up('\\')
    expect(await gate.state()).toEqual([1, original])
    await gate.release()
    await expect.poll(gate.state).toEqual([2, original])
    if (exit === 'blur') await page.keyboard.up('\\')
    await expect(gate.button).toHaveAttribute('aria-pressed', String(original))
    expect(await gate.state()).toEqual([2, original])
  })

for (const change of ['the next photo', 'the same photo revisited', 'a reopened lightbox'] as const)
  test('a delayed lightbox comparison cannot reach ' + change, async ({ page }) => {
    const gate = await delayedLightbox(page)
    await page.keyboard.down('\\')
    await page.clock.runFor(400)
    await page.keyboard.up('\\')
    if (change !== 'a reopened lightbox') {
      await page.keyboard.press('ArrowRight')
      await expect(feature(page, 'lightbox.photo')).toHaveAttribute('aria-label', /^KAM_002/)
      if (change === 'the same photo revisited') {
        await page.keyboard.press('ArrowLeft')
        await expect(feature(page, 'lightbox.photo')).toHaveAttribute('aria-label', /^KAM_001/)
      }
    } else {
      await page.keyboard.press('Escape')
      await expect(feature(page, 'lightbox.options')).toHaveCount(0)
      await page.keyboard.press('f')
      await expect(feature(page, 'lightbox.options')).toBeVisible()
    }
    await gate.release()
    expect(await gate.state()).toEqual([1, false])
    await expect(gate.button).toHaveAttribute('aria-pressed', 'false')
  })

test('a refused lightbox press has no return toggle', async ({ page }) => {
  const gate = await delayedLightbox(page)
  await page.keyboard.down('\\')
  await page.clock.runFor(400)
  await page.keyboard.up('\\')
  await gate.release(true)
  await expect(page.getByText('Comparison refused')).toBeVisible()
  expect(await gate.state()).toEqual([1, false])
})

test('two rapid lightbox taps still switch twice when the first compare is delayed', async ({ page }) => {
  const gate = await delayedLightbox(page)
  await page.keyboard.press('\\')
  await page.keyboard.press('\\')
  await gate.release()
  await expect.poll(gate.state).toEqual([2, false])
})

test('a tap after a delayed lightbox hold still counts', async ({ page }) => {
  const gate = await delayedLightbox(page)
  await page.keyboard.down('\\')
  await page.clock.runFor(400)
  await page.keyboard.up('\\')
  await page.keyboard.press('\\')
  await gate.release()
  await expect.poll(gate.state).toEqual([3, true])
})

test('the lightbox leaves a manually restored side alone on key-up', async ({ page }) => {
  await load(page, '', 'paused')
  await page.keyboard.press('f')
  const button = page.locator('[data-feature="preview.compare"]:visible').last()
  await expect(feature(page, 'lightbox.options')).toBeVisible()
  await page.keyboard.down('\\')
  await expect(button).toHaveAttribute('aria-pressed', 'true')
  await button.click()
  await expect(button).toHaveAttribute('aria-pressed', 'false')
  await page.clock.runFor(400)
  await page.keyboard.up('\\')
  await expect(button).toHaveAttribute('aria-pressed', 'false')
})

test('up and down move by rows and a double-click opens the lightbox', async ({ page }) => {
  await load(page)
  const cells = page.locator('[data-feature="contact.select"]')
  const pressed = () => cells.evaluateAll((els) => els.findIndex((el) => (el as HTMLElement).dataset.focus === 'true'))
  await cells.first().click()
  const columns = await cells.evaluateAll((els) => els.filter((el) => (el as HTMLElement).style.top === '0px').length)
  expect(columns).toBeGreaterThan(1)
  await page.keyboard.press('ArrowDown')
  await expect.poll(pressed).toBe(columns)
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowUp')
  await expect.poll(pressed).toBe(1)
  await page.keyboard.press('Shift+ArrowDown')
  await expect(page.locator('[data-feature="contact.select"][aria-pressed=true]')).toHaveCount(columns + 1)
  await cells.nth(2).dblclick()
  await expect(feature(page, 'lightbox.photo')).toBeVisible()
})

test('a number can be stepped with the arrows at once and Escape restores it', async ({ page }) => {
  await load(page)
  const field = feature(page, 'inspector.develop.exposure').locator('input[type=number]'),
    slider = feature(page, 'inspector.develop.exposure').locator('input[type=range]')
  const before = Number(await field.inputValue()), name = await status(page).textContent()
  await field.click()
  await page.keyboard.press('ArrowUp')
  await expect.poll(async () => Number(await slider.inputValue())).toBeGreaterThan(before)
  await page.keyboard.press('ArrowUp')
  await page.keyboard.press('Escape')
  await expect.poll(async () => Number(await slider.inputValue())).toBe(before)
  await expect(status(page)).toHaveText(name!)
  // Typing replaces the value.
  await field.blur()
  await field.click()
  await page.keyboard.type('0.75')
  await page.keyboard.press('Enter')
  await expect(field).toHaveValue('0.75')
})

test('Ctrl+F finds the search field, Escape empties it and Enter returns to the photos', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+f')
  const search = feature(page, 'workspace.search')
  await expect(search).toBeFocused()
  await page.keyboard.type('zzz')
  await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(search).toHaveValue('')
  await expect(page.locator('[data-feature="contact.select"]')).not.toHaveCount(0)
  await page.keyboard.press('Enter')
  await expect(search).not.toBeFocused()
})

test('the panes come back the way they were left', async ({ page }) => {
  await load(page)
  const cells = page.locator('[data-feature="contact.select"]')
  const size = feature(page, 'contact.size'), before = (await cells.first().boundingBox())!.width
  await size.fill('180')
  await expect.poll(async () => (await cells.first().boundingBox())!.width).toBeGreaterThan(before)
  const wide = (await cells.first().boundingBox())!.width
  await click(page, 'shell.sidebar')
  await expect(feature(page, 'library.all')).toHaveCount(0)
  await expect.poll(() => page.evaluate(() => JSON.parse(sessionStorage.getItem('jnl.mock.layout') ?? 'null')))
    .toMatchObject({ sidebar: false, thumbnail: 180 })
  await load(page)
  await expect(feature(page, 'library.all')).toHaveCount(0)
  await expect.poll(async () => (await cells.first().boundingBox())!.width).toBe(wide)
})

test('the notice of a finished export leads to the files, or to why some failed', async ({ page }) => {
  await load(page)
  const send = async () => {
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.enqueue')
    await page.keyboard.press('Escape')
  }
  await send()
  const follow = feature(page, 'export.notice')
  await expect(follow).toBeVisible()
  // One photo, however many the list still shows from before.
  await expect(follow.locator('..')).toContainText('1')
  await send()
  await expect(follow).toBeVisible()
  await expect(follow.locator('..')).not.toContainText('2')
  await follow.click()
  await expect(follow).toHaveCount(0)
  await expect(page.getByRole('status').filter({ hasText: '/' }).first()).toBeVisible()
  await load(page, 'fail')
  await send()
  await expect(follow).toBeVisible()
  await follow.click()
  await expect(feature(page, 'queue.retry')).toBeVisible()
})

test('a mask, its radius, a chart corner and a dust source stay under the pointer where they were grabbed', async ({ page }) => {
  await load(page)
  const middle = async (id: string) => center((await feature(page, id).boundingBox())!)
  // Grabbed 5 px beside the middle, moved by a known distance.
  const move = async (id: string, dx: number, dy: number) => {
    const from = await middle(id)
    await pull(page, [from.x + 5, from.y + 4], [dx, dy])
    await page.waitForTimeout(120)
    const to = await middle(id)
    near(to.x - from.x, dx, 2)
    near(to.y - from.y, dy, 2)
  }
  await feature(page, 'inspector.local').click()
  await click(page, 'inspector.local.add')
  await move('canvas.mask', 48, 30)
  await move('canvas.radius', 22, 16)
  await page.keyboard.press('Escape')
  await click(page, 'heal.brush')
  const b = await photo(page)
  await page.mouse.click(b.x + b.width * 0.45, b.y + b.height * 0.5)
  await expect(feature(page, 'canvas.source')).toBeVisible()
  await move('canvas.source', 40, -24)
  await page.keyboard.press('Escape')
  await feature(page, 'inspector.develop').click()
  await click(page, 'inspector.develop.chart')
  const corner = page.locator('[data-feature="canvas.chart"] ellipse').first()
  const before = center((await corner.boundingBox())!)
  await pull(page, [before.x + 4, before.y + 3], [30, 20])
  const after = center((await corner.boundingBox())!)
  near(after.x - before.x, 30)
  near(after.y - before.y, 20)
})

test('the film frame follows the hand on turned and mirrored photos, and the sliders name what one sees', async ({ page }) => {
  await load(page)
  const outline = page.locator('[data-feature="canvas.aperture"] rect').first()
  const box = async () => {
    const b = (await outline.boundingBox())!
    return { left: b.x, top: b.y, right: b.x + b.width, bottom: b.y + b.height }
  }
  const sides = ['left', 'top', 'right', 'bottom'] as const
  const sliders = () => Promise.all(sides.map(async (side) =>
    Number(await feature(page, 'inspector.frame.' + side).locator('input[type=number]').inputValue())))
  const drag = async (x: number, y: number, dx: number, dy: number) => {
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x + dx, y + dy, { steps: 6 })
    await page.mouse.up()
    await page.waitForTimeout(80)
  }
  await page.getByRole('tab').nth(3).click()
  for (const turn of [undefined, 'preview.hud.rotate-right', 'preview.hud.flip', 'preview.hud.rotate-right']) {
    if (turn) await click(page, turn)
    await feature(page, 'inspector.frame.manual').click()
    await expect(feature(page, 'canvas.sample')).toHaveCount(0)
    for (const [index, side] of sides.entries()) {
      const from = await box(), values = await sliders()
      // Off the grip, anywhere along the side.
      const across = side === 'left' || side === 'right', step = side === 'left' || side === 'top' ? 24 : -24
      await drag(
        across ? from[side] : from.left + (from.right - from.left) * 0.3,
        across ? from.top + (from.bottom - from.top) * 0.3 : from[side],
        across ? step : 9, across ? 9 : step,
      )
      const to = await box(), now = await sliders()
      for (const [other, name] of sides.entries()) {
        const moved = name === side ? step : 0
        expect(Math.abs(to[name] - from[name] - moved), `${turn} ${side} moves ${name}`).toBeLessThan(1.5)
        if (other === index) expect(now[other], `${turn} slider ${name}`).toBeGreaterThan(values[other] + 0.01)
        else expect(now[other], `${turn} slider ${name}`).toBeCloseTo(values[other], 2)
      }
    }
    // A corner takes its two sides along.
    const from = await box()
    await drag(from.right, from.bottom, -20, -30)
    const to = await box()
    expect(Math.abs(to.right - from.right + 20) + Math.abs(to.bottom - from.bottom + 30)).toBeLessThan(3)
    expect(Math.abs(to.left - from.left) + Math.abs(to.top - from.top)).toBeLessThan(3)
    await feature(page, 'inspector.frame.auto').click()
    if (await feature(page, 'inspector.frame.left').isVisible()) await feature(page, 'inspector.frame.manual').click()
  }
})

for (const [width, height] of [[1300, 812], [1000, 640]])
  test(`no floating bar covers an edge one drags at ${width} × ${height}`, async ({ page }) => {
    await page.setViewportSize({ width, height })
    await load(page)
    await page.getByRole('tab').nth(3).click()
    await click(page, 'preview.hud.rotate-right')
    for (const [tool, overlay] of [['inspector.frame.manual', 'canvas.aperture'], ['inspector.frame.crop', 'canvas.crop']]) {
      await click(page, tool)
      await expect(feature(page, overlay)).toBeVisible()
      await page.waitForTimeout(200)
      const covered = await page.evaluate((id) => {
        const el = document.querySelector(`[data-feature="${id}"]`)!, b = (el.querySelector('rect') ?? el).getBoundingClientRect()
        const points = [0, 0.5, 1].flatMap((x) => [0, 0.5, 1].map((y) => [x, y])).filter(([x, y]) => x !== 0.5 || y !== 0.5)
        return points.filter(([x, y]) => {
          const hit = document.elementFromPoint(b.x + b.width * x, b.y + b.height * y)
          return !hit || !hit.closest('main') || !!hit.closest('[data-edges]')
        })
      }, overlay)
      expect(covered, tool).toEqual([])
      await page.keyboard.press('Escape')
    }
  })
