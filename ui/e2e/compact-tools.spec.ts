import { expect, test, type Locator } from '@playwright/test'
import { feature, load } from './helpers'

const issues = (tool: Locator) =>
  tool.evaluate((panel) => {
    const stage = panel.closest('main')!.getBoundingClientRect()
    const found: string[] = []
    const controls: DOMRect[] = []
    for (const el of panel.querySelectorAll<HTMLElement>('button,output,[data-ready] .floating')) {
      const b = el.getBoundingClientRect()
      const name = el.dataset.key ?? el.innerText
      if (b.left < stage.left || b.right > stage.right || b.bottom > stage.bottom || b.top < stage.top)
        found.push('outside ' + name)
      if (el.scrollWidth > el.clientWidth + 1 || el.scrollHeight > el.clientHeight + 1) found.push('overflow ' + name)
      if (el.matches('button[data-ready]') && stage.width <= 480) {
        const photo = el.querySelector('canvas')!.getBoundingClientRect()
        const numbers = el.querySelector('.floating')!.getBoundingClientRect()
        if (photo.bottom > numbers.top + 0.1 || photo.height < 1 || numbers.bottom > b.bottom + 0.1)
          found.push('reading over small photo ' + name)
      }
      if (el.matches('button[data-key]')) {
        const text = el.lastChild!
        const range = document.createRange()
        for (const word of text.textContent!.matchAll(/[A-Za-z]+/g)) {
          range.setStart(text, word.index)
          range.setEnd(text, word.index + word[0].length)
          if (range.getClientRects().length > 1) found.push('split word ' + word[0])
        }
      }
      if (!el.matches('button')) continue
      if (b.width < 24 || b.height < 24 || !el.contains(document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2)))
        found.push('target ' + name)
      if (controls.some((c) => c.left < b.right && b.left < c.right && c.top < b.bottom && b.top < c.bottom))
        found.push('overlap ' + name)
      controls.push(b)
    }
    return found
  })

for (const [lang, scale] of [['en', 1.25], ['zh-Hans', 1], ['zh-Hant', 1.5], ['ja', 1.5]] as const) {
  test.describe(lang + ' at ' + scale, () => {
    test.use({ deviceScaleFactor: scale })

    test('printer keys keep all labels beside the correct shortcuts', async ({ page }) => {
      await load(page, 'lang=' + lang + '&text=larger')
      await page.keyboard.press('k')
      const panel = feature(page, 'edit.fine-tune')
      await expect(panel.locator('[data-key]:visible')).toHaveCount(8)
      for (const width of [1520, 980, 1280]) {
        await page.setViewportSize({ width, height: 680 })
        expect.soft(await issues(panel), 'printer at ' + width).toEqual([])
      }
      await panel.locator('[data-key="fineTune.contrast.up"]').click()
      await expect(panel.locator('output[data-changed]')).toBeVisible()
      await feature(panel, 'edit.printer-keys').press('Enter')
      await expect(panel).toHaveCount(0)
    })

    test('all test strip choices, readings and action buttons stay in the stage', async ({ page }) => {
      await load(page, 'lang=' + lang + '&text=larger')
      const strip = feature(page.locator('main'), 'edit.test-strip')
      await page.keyboard.press('t')
      await expect(strip.locator('button[data-ready]')).toHaveCount(9)
      await expect(strip.getByRole('radio')).toHaveCount(5)
      for (const [width, height] of [[1540, 900], [1440, 800], [980, 690], [980, 540]]) {
        await page.setViewportSize({ width, height })
        expect.soft(await issues(strip), 'strip at ' + width + 'x' + height).toEqual([])
        const bar = strip.locator('.floating:has([role=radiogroup])')
        const finish = await bar.locator('button:not([role])').evaluateAll((buttons) =>
          buttons.map((b) => b.getBoundingClientRect().top))
        expect(finish).toHaveLength(2)
        expect.soft(finish[0]).toEqual(finish[1])
      }
      await strip.getByRole('radio').nth(1).click()
      await expect(strip.getByRole('radio').nth(1)).toHaveAttribute('aria-checked', 'true')
      await expect(strip.locator('button[data-ready]')).toHaveCount(9)
      expect.soft(await issues(strip)).toEqual([])
      await page.keyboard.press('ArrowRight')
      await expect(strip.locator('button[data-ready]').nth(5)).toBeFocused()
      await strip.locator('button.primary').click()
      await expect(strip).toHaveCount(0)
    })
  })
}
