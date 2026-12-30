import { expect, test } from '@playwright/test'
import { drag, feature, load, preview } from './helpers'

for (const [lang, clone] of [['zh-Hans', '仿制'], ['en', 'Clone'], ['zh-Hant', '仿製'], ['ja', 'コピースタンプ']]) {
  test('the brush and selected repair show the whole clone label in ' + lang, async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 })
    await load(page, 'lang=' + lang + '&text=larger')
    await page.keyboard.press('q')
    const brush = feature(page, 'heal.mode')
    const spot = feature(page, 'heal.method')
    await brush.selectOption('clone')
    await drag(page, preview(page), 56, -32, 0.35, 0.5)
    await expect(spot).toHaveValue('clone')
    for (const control of [brush, spot]) {
      await expect(control).toHaveAccessibleName(/\S/)
      const reading = await control.evaluate((element: HTMLSelectElement) => {
        const text = element.selectedOptions[0].text
        const style = getComputedStyle(element)
        const measure = document.createElement('canvas').getContext('2d')!
        measure.font = style.fontWeight + ' ' + style.fontSize + ' ' + style.fontFamily
        const room = element.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
        return { text, needed: measure.measureText(text).width, room }
      })
      expect(reading.text).toBe(clone)
      expect(reading.needed).toBeLessThanOrEqual(reading.room + 1)
    }
    await spot.selectOption('heal')
    await expect(spot).toHaveValue('heal')
    await expect(brush).toHaveValue('clone')
  })
}
