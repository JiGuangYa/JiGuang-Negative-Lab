import { test, expect } from '@playwright/test'
import { join } from 'node:path'
import { readFileSync } from 'node:fs'
import { convert, negative, run, sandbox } from './host'
import { click, feature, tab } from '../e2e/helpers'

// The app answers every step of a drag with its own state. Neither that answer
// nor the redrawn photo may pull the edge out of the hand.
test('the film frame stays under the hand while the app answers', async () => {
  const root = sandbox()
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await tab(page, 'frame')
    for (const turned of [false, true]) {
      if (turned) await click(page, 'preview.hud.rotate-right')
      await expect(feature(page, 'preview.loading')).toHaveCount(0)
      await click(page, 'inspector.frame.manual')
      const outline = page.locator('[data-feature="canvas.aperture"] rect').first()
      await expect(outline).toBeVisible()
      await page.waitForTimeout(400)
      for (const side of ['left', 'top', 'right', 'bottom'] as const) {
        const b = (await outline.boundingBox())!,
          across = side === 'left' || side === 'right',
          way = side === 'left' || side === 'top' ? 1 : -1
        // A share of the frame, so a small window never reaches the smallest frame.
        const far = Math.round((across ? b.width : b.height) * 0.2),
          dx = across ? far * way : 0,
          dy = across ? 0 : far * way,
          name = side + (turned ? ', turned' : '')
        const x = dx ? (side === 'left' ? b.x : b.x + b.width) : b.x + b.width * 0.3
        const y = dy ? (side === 'top' ? b.y : b.y + b.height) : b.y + b.height * 0.3
        // Every painted frame counts, not only where the edge ends.
        await page.evaluate((side) => {
          const seen: number[] = ((window as unknown as { seen: number[] }).seen = [])
          const look = () => {
            if ((window as unknown as { seen: number[] }).seen !== seen) return
            const el = document.querySelector('[data-feature="canvas.aperture"] rect')
            if (el) seen.push(el.getBoundingClientRect()[side])
            requestAnimationFrame(look)
          }
          look()
        }, side)
        await page.mouse.move(x, y)
        await page.mouse.down()
        for (let i = 1; i <= 24; i++) {
          await page.mouse.move(x + (dx * i) / 24, y + (dy * i) / 24)
          await page.waitForTimeout(12)
        }
        await page.mouse.up()
        await page.waitForTimeout(700)
        const seen = await page.evaluate(() => {
          const w = window as unknown as { seen: number[] }, all = w.seen
          w.seen = []
          return all
        })
        const moved = seen.map((at) => (at - seen[0]) * way)
        const back = moved.filter((at, i) => i && at < moved[i - 1] - 0.5)
        expect(back, `${name} never steps back`).toEqual([])
        expect(new Set(moved.map(Math.round)).size, `${name} moves step by step`).toBeGreaterThan(6)
        expect(Math.abs(moved.at(-1)! - far), `${name} ends under the hand`).toBeLessThan(1.5)
        const e = (await outline.boundingBox())!
        const change = {
          left: e.x - b.x,
          top: e.y - b.y,
          right: e.x + e.width - b.x - b.width,
          bottom: e.y + e.height - b.y - b.height,
        }
        for (const other of ['left', 'top', 'right', 'bottom'] as const)
          if (other !== side) expect(Math.abs(change[other]), `${name} leaves ${other} alone`).toBeLessThan(1.5)
      }
      await click(page, 'inspector.frame.manual')
      await expect(outline).toHaveCount(0)
    }
  })
  const { manualAperture } = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))[0].assets[0].filmAnalysis
  expect(manualAperture.width).toBeLessThan(0.8)
  expect(manualAperture.height).toBeLessThan(0.8)
})
