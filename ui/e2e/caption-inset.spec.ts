import { expect, test } from '@playwright/test'
import { load } from './helpers'

for (const language of ['en', 'zh-Hans', 'zh-Hant', 'ja']) {
  test('larger ' + language + ' commands clear the native caption buttons', async ({ page }) => {
    await load(page, 'lang=' + language + '&text=larger')
    // A normal 148 DIP caption, plus the 168 DPI review display at 100/125/150% WebView scale.
    const results = []
    for (const [width, inset] of [[980, 148], [1080, 148], [1280, 148], [1440, 148], [1691, 259], [1422, 207], [1424, 173]]) {
      await page.setViewportSize({ width, height: 800 })
      const metrics = await page.locator('[data-jnl-titlebar]').evaluate((bar, reserved) => {
        document.documentElement.dataset.host = 'true'
        bar.style.paddingRight = reserved + 'px'
        const controls = Array.from(bar.querySelectorAll('button, input'), (el) => el.getBoundingClientRect())
        const gap = innerWidth - reserved - Math.max(...controls.map((b) => b.right))
        const overlap = controls.some((b, i) => controls.slice(i + 1).some((a) =>
          b.left < a.right - 0.1 && a.left < b.right - 0.1 && b.top < a.bottom && a.top < b.bottom,
        ))
        const hidden = controls.some((r) => r.width < 24 || r.height < 24 || r.bottom > bar.getBoundingClientRect().bottom)
        const field = bar.querySelector<HTMLInputElement>('input[type=search]')!
        const style = getComputedStyle(field)
        const context = document.createElement('canvas').getContext('2d')!
        context.font = style.font
        const room = field.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
        const clipped = getComputedStyle(field, '::placeholder').color !== 'rgba(0, 0, 0, 0)' &&
          context.measureText(field.placeholder).width > room + 1
        return { gap, overlap, hidden, clipped }
      }, inset)
      if (metrics.overlap || metrics.hidden || metrics.clipped || metrics.gap < 0) results.push({ width, inset, ...metrics })
    }
    expect(results).toEqual([])
  })
}
