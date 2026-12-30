import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

for (const [language, scale] of [['en', 1], ['zh-Hans', 1.25], ['zh-Hant', 1.5], ['ja', 1.5]] as const) {
  test.describe(language + ' at ' + scale, () => {
    test.use({ deviceScaleFactor: scale })

    for (const kind of ['print', 'photoprint']) {
      test(kind + ' preview fits the paper above page navigation', async ({ page }) => {
        await page.setViewportSize({ width: 1280, height: 800 })
        await load(page, 'lang=' + language + (scale === 1.5 ? '&text=larger' : ''))
        if (kind === 'photoprint') {
          await page.locator('[data-feature="contact.select"]').nth(1).click({ modifiers: ['Shift'] })
        }
        await page.keyboard.press(kind === 'print' ? 'Control+p' : 'Control+Alt+p')
        const frame = feature(page, kind + '.preview')
        const canvas = frame.locator('canvas')
        const pages = feature(page, kind + '.page')
        // The initially empty canvas is only 300 x 150. Check the decoded page.
        await expect.poll(() => canvas.evaluate((c: HTMLCanvasElement) => c.width / c.height)).toBeCloseTo(210 / 297, 2)
        const paper = (await canvas.boundingBox())!, box = (await frame.boundingBox())!, controls = (await pages.boundingBox())!
        expect.soft(paper.width / paper.height).toBeCloseTo(210 / 297, 2)
        expect.soft(paper.x).toBeGreaterThanOrEqual(box.x - 0.1)
        expect.soft(paper.x + paper.width).toBeLessThanOrEqual(box.x + box.width + 0.1)
        expect.soft(paper.y + paper.height).toBeLessThanOrEqual(box.y + box.height + 0.1)
        expect.soft(controls.y - paper.y - paper.height).toBeGreaterThanOrEqual(7.9)
        if (kind === 'print') await feature(page, 'print.layout').selectOption('medium')
        const next = pages.getByRole('button').last(), previous = pages.getByRole('button').first()
        await expect(next).toBeEnabled()
        await next.click()
        await expect(next).toBeDisabled()
        await previous.press('Space')
        await expect(previous).toBeDisabled()
      })
    }
  })
}
