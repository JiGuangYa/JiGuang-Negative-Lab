import { test, expect, type Page } from '@playwright/test'
import { join } from 'node:path'
import { readFileSync } from 'node:fs'
import { convert, run, sandbox, tiltedNegative } from './host'
import { click, feature, preview, tab } from '../e2e/helpers'

const outline = (page: Page) => page.locator('[data-feature="canvas.aperture"] rect').first()
const angle = (page: Page) => feature(page, 'inspector.frame.straighten').locator('input[type=number]')
const settled = async (page: Page) => {
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  await page.waitForTimeout(500)
}
const asset = (root: string) => JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))[0].assets[0]

// Film rarely lies straight under a camera. Once it is upright, every tool
// has to work on the upright picture and never go back to the tilted scan.
test('tilted film is framed upright and every tool stays on the upright picture', async () => {
  const root = sandbox()
  await run(root, [[tiltedNegative(root, 4)]], async (page) => {
    await convert(page)
    await tab(page, 'frame')
    await click(page, 'inspector.frame.fit')
    await expect(angle(page)).toHaveValue(/^-(3\.9|4)$/, { timeout: 15000 })
    for (const change of [undefined, 'preview.hud.rotate-right', 'preview.hud.flip']) {
      if (change) await click(page, change)
      const turned = !!change
      await settled(page)
      await click(page, 'inspector.frame.manual')
      await expect(outline(page)).toBeVisible()
      await settled(page)
      const [w, h] = (await feature(page, 'canvas.frame-size').textContent())!.split(' × ').map(Number)
      expect(Math.abs((turned ? h : w) - 840), 'width of the frame').toBeLessThan(8)
      expect(Math.abs((turned ? w : h) - 560), 'height of the frame').toBeLessThan(8)
      const before = (await outline(page).boundingBox())!
      expect(before.width / before.height).toBeCloseTo(w / h, 1)
      // One side follows the pointer, the others stay.
      const x = before.x + before.width, y = before.y + before.height * 0.3
      await page.mouse.move(x, y)
      await page.mouse.down()
      await page.mouse.move(x - 30, y, { steps: 8 })
      await page.mouse.up()
      await settled(page)
      const after = (await outline(page).boundingBox())!
      expect(Math.abs(after.x + after.width - x + 30), 'the side is under the hand').toBeLessThan(1.5)
      for (const [name, off] of [['left', after.x - before.x], ['top', after.y - before.y], ['bottom', after.y + after.height - before.y - before.height]] as const)
        expect(Math.abs(off), name + ' stays').toBeLessThan(1.5)
      await page.keyboard.press('Control+z')
      await settled(page)
      expect(Math.abs((await outline(page).boundingBox())!.width - before.width), 'undone').toBeLessThan(1.5)
      await click(page, 'inspector.frame.manual')
      // The crop starts from the frame, and is as level as that.
      await click(page, 'inspector.frame.crop')
      await settled(page)
      const picture = (await preview(page).boundingBox())!
      expect(picture.width / picture.height).toBeCloseTo(w / h, 1)
      const size = (await feature(page, 'canvas.dimensions').textContent())!.split(' × ').map(Number)
      expect(Math.abs(size[0] - w) + Math.abs(size[1] - h)).toBeLessThan(6)
      await click(page, 'canvas.cancel')
      // Dust is healed where it was clicked.
      await click(page, 'heal.brush')
      await settled(page)
      const photo = (await preview(page).boundingBox())!,
        at = { x: photo.x + photo.width * 0.3, y: photo.y + photo.height * 0.35 }
      await page.mouse.click(at.x, at.y)
      const spot = page.locator('[data-feature="canvas.spot"]').last()
      await expect(spot).toBeVisible()
      const b = (await spot.boundingBox())!
      expect(Math.hypot(b.x + b.width / 2 - at.x, b.y + b.height / 2 - at.y), 'the spot is where one clicked').toBeLessThan(1.5)
      await click(page, 'heal.delete')
      await page.keyboard.press('Escape')
      await tab(page, 'frame')
    }
  })
  const { adjustments, filmAnalysis } = asset(root)
  expect(adjustments.geometryOrder).toBe('scanFirst')
  // Mirrored, the photo is turned the other way; the scan itself is not.
  expect(filmAnalysis.manualApertureLevel.degrees).toBeCloseTo(-4, 0)
})
