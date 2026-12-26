import { expect, test } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

for (const theme of ['light', 'dark'])
  test('a print size says how many pixels it comes to, ' + theme, async ({ page }) => {
    await load(page, 'lang=en&theme=' + theme)
    await page.keyboard.press('Control+Shift+e')
    const size = feature(page, 'export.size'),
      result = feature(page, 'export.print.result')
    await expect(feature(page, 'export.print.paper')).toHaveCount(0)
    await size.selectOption('print')
    await expect(feature(page, 'export.print.paper')).toHaveValue('30 × 20')
    await expect(result).toContainText('3543 × 2362 px')
    await expect(feature(page, 'export.summary')).toContainText('30 × 20 cm 300 dpi')
    await shot(page, 'print-size-' + theme)
    if (theme === 'dark') return

    // Inches measure the same paper; a length of one's own is kept.
    await feature(page, 'export.print.unit').selectOption('inches')
    const sides = feature(page, 'export.print.sides').locator('input')
    await expect(sides.first()).toHaveValue('11.81')
    await expect(feature(page, 'export.print.paper')).toHaveValue('custom')
    await feature(page, 'export.print.paper').selectOption('10 × 8')
    await expect(result).toContainText('3000 × 2000 px')
    await sides.first().fill('12')
    await sides.last().fill('8')
    await expect(result).toContainText('3600 × 2400 px')
    // Nonsense does not reach the settings.
    await sides.first().fill('0')
    await sides.first().blur()
    await expect(sides.first()).toHaveValue('12')

    // More than the scan has is said, not made up.
    await feature(page, 'export.print.resolution').selectOption('600')
    await expect(result).toHaveClass(/warn/)
    await expect(result).toContainText('6000 × 4000 px')
    await expect(result).toContainText('500 dpi')
    await shot(page, 'print-size-short')

    await click(page, 'export.plan.save')
    await expect(feature(page, 'export.plans')).toContainText('12 × 8 in 600 dpi')
    await size.selectOption('2048')
    await expect(result).toHaveCount(0)
    await size.selectOption('print')
    await click(page, 'export.archive')
    await expect(size).toHaveValue('0')
  })
