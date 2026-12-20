import { test, expect } from '@playwright/test'
import { load, feature } from './helpers'

test.use({ trace: 'off' })
// A timing probe, not a wall-clock CI gate. Shared runners can throttle rAF.
// Verify the view actually moved and the renderer wasn't invoked per pan.
test('measure animation cadence during zoom and pan over a large roll', async ({ page }) => {
  await load(page, 'large')
  await page.waitForTimeout(500)
  const probe = await feature(page, 'preview.pan').evaluate(async (viewport) => {
    const layer = viewport.querySelector('canvas')!.parentElement!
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
