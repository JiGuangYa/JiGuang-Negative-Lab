import { test, expect } from '@playwright/test'
import { load, feature } from './helpers'

test.use({ trace: 'off' })
// A timing probe, not a wall-clock CI gate. Shared runners can throttle rAF.
// Verify the view actually moved and the renderer wasn't invoked per pan.
test('measure animation cadence during zoom and pan over a large roll', async ({ page }) => {
  await load(page, 'large')
  await page.waitForTimeout(500)
  const probe = await feature(page, 'preview.pan').evaluate(async (viewport) => {
    const layer = viewport.querySelector('canvas')!.closest<HTMLElement>('[style*=transform]')!
    const before = layer.style.transform
    const bounds = viewport.getBoundingClientRect()
    const x = bounds.x + bounds.width / 2,
      y = bounds.y + bounds.height / 2
    const samples: number[] = []
    const tick = () => new Promise<number>((r) => requestAnimationFrame(r))
    const transforms = new Set<string>()
    for (let n = 0; n < 125; n++) {
      samples.push(await tick())
      // Zoom at the pointer, then exercise the precision trackpad path.
      viewport.dispatchEvent(
        new WheelEvent('wheel', {
          bubbles: true,
          cancelable: true,
          clientX: x,
          clientY: y,
          ctrlKey: n < 45,
          deltaX: n < 45 ? 0 : Math.sin(n * 0.15) * 5,
          deltaY: n < 45 ? -7 : Math.cos(n * 0.15) * 5,
        }),
      )
      transforms.add(layer.style.transform)
    }
    const deltas = samples
      .slice(1)
      .map((v, i) => v - samples[i])
      .sort((a, b) => a - b)
    return {
      changed: before !== layer.style.transform,
      frames: transforms.size,
      fps: (1000 * (samples.length - 1)) / (samples.at(-1)! - samples[0]),
      p95: deltas[Math.floor(deltas.length * 0.95)],
    }
  })
  console.log('Headless viewport', probe)
  expect(probe.changed).toBeTruthy()
  expect(probe.frames).toBeGreaterThan(80)
})

test('measure exposure drag on a 5,000-frame roll', async ({ page }) => {
  await load(page, 'large')
  const slider = feature(page, 'inspector.develop.exposure').getByRole('slider')
  await slider.scrollIntoViewIfNeeded()
  await page.waitForTimeout(500)
  const box = (await slider.boundingBox())!
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down()
  // Keep the real pointer gesture open. Deliver samples at the display
  // cadence without measuring Playwright's cross-process round trip.
  const probe = await slider.evaluate(async (node) => {
    const input = node as HTMLInputElement
    const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!
    const ticks: number[] = [],
      values = new Set<string>()
    for (let i = 0; i < 125; i++) {
      ticks.push(await new Promise<number>((resolve) => requestAnimationFrame(resolve)))
      values.add(input.closest('[data-feature]')!.querySelector('input[type=number]')!.getAttribute('value')!)
      setValue.call(input, String(Math.sin(i / 17)))
      input.dispatchEvent(new Event('input', { bubbles: true }))
    }
    const deltas = ticks
      .slice(1)
      .map((v, i) => v - ticks[i])
      .sort((a, b) => a - b)
    return {
      values: values.size,
      fps: (1000 * (ticks.length - 1)) / (ticks.at(-1)! - ticks[0]),
      p95: deltas[Math.floor(deltas.length * 0.95)],
    }
  })
  await page.mouse.up()
  console.log('Headless slider', probe)
  expect(probe.values).toBeGreaterThan(35)
})

// Reporting probe only. It records startup, thumbnail work and heap usage so
// regressions can be compared on the same runner without making timing a gate.
test('measure startup and thumbnail work while leafing through 5,000 frames', async ({ page }) => {
  const started = Date.now()
  await page.goto('/?mock=1&large')
  await expect(feature(page, 'workspace.search')).toBeVisible()
  const shellReadyMs = Date.now() - started
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  const grid = feature(page, 'contact.grid')
  for (let i = 1; i <= 20; i++) {
    await grid.evaluate((node, step) => {
      node.scrollTop = (node.scrollHeight * step) / 20
    }, i)
    await page.waitForTimeout(20)
  }
  await page.waitForTimeout(250)
  const probe = await page.evaluate(() => {
    const memory = (performance as Performance & { memory?: { usedJSHeapSize: number } }).memory
    return {
      shellReadyMs: 0,
      readyThumbnails: document.querySelectorAll('canvas[data-ready="true"]').length,
      heapBytes: memory?.usedJSHeapSize ?? 0,
      bundleScripts: [...document.scripts].map((script) => script.src).filter(Boolean),
    }
  })
  probe.shellReadyMs = shellReadyMs
  console.log('Web speed probe', probe)
  expect(probe.readyThumbnails).toBeGreaterThan(0)
})


test('measure mock startup for 10,000 and 50,000 frame catalogs', async ({ page }) => {
  const results: Record<string, number> = {}
  for (const count of [10000, 50000]) {
    const started = Date.now()
    await page.goto('/?mock=1&large&count=' + count)
    await expect(feature(page, 'workspace.search')).toBeVisible()
    results[count] = Date.now() - started
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
  }
  const heapBytes = await page.evaluate(() =>
    (performance as Performance & { memory?: { usedJSHeapSize: number } }).memory?.usedJSHeapSize ?? 0,
  )
  console.log('Mock library speed probe', { results, heapBytes })
  expect(results[10000]).toBeGreaterThan(0)
  expect(results[50000]).toBeGreaterThan(0)
})
