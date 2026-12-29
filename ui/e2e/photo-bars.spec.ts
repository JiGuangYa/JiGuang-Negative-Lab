import { expect, test, type Locator, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

// Measure actual buttons (including localized text), not flex item counts.
async function checkBar(bar: Locator) {
  return bar.evaluate((bar) => {
    const bounds = bar.getBoundingClientRect()
    const stage = bar.closest('main')!.getBoundingClientRect()
    const issues: string[] = []
    if (bounds.left < stage.left || bounds.right > stage.right) issues.push('bar outside stage')
    const boxes: DOMRect[] = []
    const context = document.createElement('canvas').getContext('2d')!
    for (const el of bar.querySelectorAll<HTMLElement>('button, select, input')) {
      const b = el.getBoundingClientRect()
      if (!b.width) continue // the existing compact edge-edit mode omits browsing and rating
      const name = el.dataset.feature || el.innerText || el.ariaLabel
      if (b.width < 24 || b.height < 24 || b.left < bounds.left || b.right > bounds.right ||
          b.top < bounds.top || b.bottom > bounds.bottom) issues.push(name + ' outside bar or too small')
      if (el.matches('button') && el.scrollWidth > el.clientWidth + 1) issues.push(name + ' clipped')
      if (el instanceof HTMLSelectElement) {
        const style = getComputedStyle(el)
        context.font = style.font
        const content = el.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
        if (context.measureText(el.selectedOptions[0].text).width > content + 1) issues.push(name + ' clipped')
      }
      if (!el.contains(document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2))) issues.push(name + ' covered')
      if (boxes.some((a) => b.left < a.right && a.left < b.right && b.top < a.bottom && a.top < b.bottom))
        issues.push(name + ' overlaps')
      boxes.push(b)
    }
    // A separator carried to the start of a new line shifts its controls to the right.
    if (bar.querySelector('[data-feature="compare.end"]')) {
      for (const y of new Set(boxes.map((b) => Math.round(b.y + b.height / 2)))) {
        const row = boxes.filter((b) => Math.round(b.y + b.height / 2) === y)
        const left = Math.min(...row.map((b) => b.left)) - bounds.left
        const right = bounds.right - Math.max(...row.map((b) => b.right))
        if (Math.abs(left - right) > 1) issues.push('uneven row insets ' + left + ' / ' + right)
      }
    }
    return issues
  })
}

async function pair(page: Page, cancelID: string, widths: number[]) {
  const cancel = feature(page, cancelID)
  const bar = page.locator('main .floating.wrap').filter({ has: cancel })
  const done = bar.locator('button.primary')
  await expect(done).toBeEnabled()
  for (const width of widths) {
    await page.setViewportSize({ width, height: 800 })
    const a = (await cancel.boundingBox())!, b = (await done.boundingBox())!
    const gap = b.x - a.x - a.width
    expect.soft([Math.round(b.y - a.y), gap > 0 && gap <= 8], cancelID + ' at ' + width).toEqual([0, true])
    expect.soft(await checkBar(bar), 'tools at ' + width).toEqual([])
    expect.soft(await checkBar(page.locator('main .commandbar')), 'commands at ' + width).toEqual([])
  }
  await cancel.focus()
  await page.keyboard.press('Tab')
  await expect(done).toBeFocused()
  return { cancel, done }
}

for (const [language, scale] of [['en', 1], ['zh-Hans', 1.25], ['zh-Hant', 1.5], ['ja', 1.25]] as const) {
  test.describe(language + ' at ' + scale, () => {
    test.use({ deviceScaleFactor: scale })

    test('spatial actions wrap together with and without other tools', async ({ page }) => {
      await load(page, 'lang=' + language)
      await page.keyboard.press('r')
      const controls = page.locator('main .floating.wrap')
      await expect(controls.locator('button:visible')).toHaveCount(5)
      await expect(controls.locator('select:visible')).toHaveCount(2)
      // Resize through the wrap boundary, which depends on the typeface and language.
      const { done } = await pair(page, 'canvas.cancel', [980, 1150, 1190, 1230, 1270, 1310, 1350, 1390, 1430, 1470, 1510, 1560, 1900])
      await done.press('Space')
      await expect(feature(page, 'canvas.cancel')).toHaveCount(0)
      await load(page, 'lang=' + language + '&text=larger')
      await page.keyboard.press('r')
      await pair(page, 'canvas.cancel', [980, 1280, 1440, 1520, 1600, 1680])
      await click(page, 'canvas.perspective')
      const { cancel } = await pair(page, 'canvas.cancel', [1440, 1280, 980])
      await cancel.click()
      await expect(feature(page, 'canvas.perspective')).toHaveCount(0)
    })

    test('comparison labels clear the notice and every command row', async ({ page }) => {
      for (const size of ['standard', 'larger']) {
        await load(page, 'lang=' + language + '&text=' + size)
        await page.keyboard.press('y')
        const bar = page.locator('main .commandbar')
        const labels = page.locator('main .floating[data-end]')
        for (const [layout, width] of [['wipe', 1900], ['wipe', 1440], ['sideBySide', 1280], ['flip', 980], ['sideBySide', 980]] as const) {
          await page.setViewportSize({ width, height: 800 })
          await feature(page, 'compare.layout').selectOption(layout)
          await expect(labels).toHaveCount(layout === 'flip' ? 1 : 2)
          await expect(bar.locator('button:visible')).toHaveCount(layout === 'sideBySide' ? 8 : 7)
          await expect(bar.locator('select:visible')).toHaveCount(2)
          const fit = (await feature(bar, 'preview.zoom').boundingBox())!
          const done = (await feature(bar, 'compare.end').boundingBox())!
          expect.soft(done.y, 'comparison finish row at ' + width).toBeCloseTo(fit.y, 1)
          await page.keyboard.press('Control+Shift+c')
          const notice = page.locator('main .acrylic[role=status]')
          await expect(notice).toBeVisible()
          const gaps = await labels.evaluateAll((elements) => {
            const notice = document.querySelector('main .acrylic[role=status]')!.getBoundingClientRect()
            const bar = document.querySelector('main .commandbar')!.getBoundingClientRect()
            return elements.map((el) => {
              const label = el.getBoundingClientRect()
              return [label.top - notice.bottom, bar.top - label.bottom, el.scrollWidth - el.clientWidth]
            })
          })
          const at = [size, width, layout].join(' ')
          for (const [above, below, cut] of gaps) {
            expect.soft(Math.min(above, below), at + ' gaps ' + above + ', ' + below).toBeGreaterThanOrEqual(8)
            expect.soft(cut, at + ' truncated label').toBeLessThanOrEqual(1)
          }
          expect.soft(await checkBar(bar), at).toEqual([])
        }
        await click(page, 'compare.end')
        await expect(feature(page, 'compare.stage')).toHaveCount(0)
      }
    })
  })
}

test('the optional fade and grey controls leave room for both actions in high contrast', async ({ page }) => {
  await page.emulateMedia({ forcedColors: 'active', reducedMotion: 'reduce' })
  await load(page, 'lang=en&text=larger')
  await click(page, 'inspector.curve.fade')
  await expect(feature(page, 'canvas.fade-strength')).toBeVisible()
  await pair(page, 'canvas.fade-discard', [980, 1280, 1440])
  await click(page, 'canvas.fade-group')
  await expect(feature(page, 'canvas.fade-apply')).toBeVisible()
  await pair(page, 'canvas.fade-discard', [1280, 1440, 1560])
  await click(page, 'canvas.fade-discard')
  await click(page, 'inspector.curve.grey-pair')
  await pair(page, 'canvas.grey-discard', [1440, 1280, 980])
  await click(page, 'canvas.grey-discard')
})
