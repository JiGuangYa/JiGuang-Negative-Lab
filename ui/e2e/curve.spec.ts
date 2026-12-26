import { expect, test } from '@playwright/test'
import { click, feature, load, shot, tab } from './helpers'

test('the curve follows the pointer without a jump', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  const plot = feature(page, 'inspector.curve.point'),
    points = plot.locator('button'),
    value = feature(page, 'inspector.curve.value')
  await plot.scrollIntoViewIfNeeded()
  await expect(points).toHaveCount(2)
  await expect(feature(page, 'inspector.curve.reset')).toBeDisabled()
  const box = (await plot.boundingBox())!
  const at = (x: number, y: number) => [box.x + x * box.width, box.y + (1 - y) * box.height] as const

  // Pressed well below the line: the new point is on the line, not down there.
  await page.mouse.move(...at(0.25, 0.1))
  await page.mouse.down()
  await expect(points).toHaveCount(3)
  await expect(value).toContainText(/64 → .*64/)
  await page.mouse.move(...at(0.25, 0.05), { steps: 4 })
  await page.mouse.up()
  await expect(value).toContainText(/64 → .*51/)
  await page.mouse.click(...at(0.75, 0.9))
  await expect(points).toHaveCount(4)
  await shot(page, 'curve')

  // The arrow keys and Delete are for the point, not for the photo.
  const photo = page.locator('[data-feature="contact.select"][data-focus="true"]'),
    name = await photo.getAttribute('aria-label')
  const before = await value.textContent()
  await page.keyboard.press('Shift+ArrowUp')
  await expect(value).not.toHaveText(before!)
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('Delete')
  await expect(points).toHaveCount(3)
  expect(await photo.getAttribute('aria-label')).toBe(name)

  // Pulled out of the diagram, back in, and out for good.
  await page.mouse.move(...at(0.25, 0.2))
  await page.mouse.down()
  await page.mouse.move(...at(0.25, -0.4), { steps: 3 })
  await expect(points).toHaveCount(2)
  await page.mouse.move(...at(0.25, 0.3), { steps: 3 })
  await expect(points).toHaveCount(3)
  await page.mouse.up()
  await page.keyboard.press('Control+z')
  await expect(points.nth(1)).toHaveAttribute('aria-label', /51$/)
})

test('channels, styles and black and white', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  const channels = feature(page, 'inspector.curve.channel').getByRole('radio'),
    points = feature(page, 'inspector.curve.point').locator('button')
  await feature(page, 'inspector.curve').scrollIntoViewIfNeeded()
  await click(page, 'inspector.curve.style')
  await shot(page, 'curve-styles')
  await page.getByRole('button', { name: /褪色相纸|Faded Paper/ }).click()
  await expect(points).toHaveCount(4)
  await expect(channels.nth(0)).toHaveAttribute('data-bent', 'true')
  await channels.nth(3).click()
  await expect(points).toHaveCount(2)
  await points.first().focus()
  for (let i = 0; i < 3; i++) await page.keyboard.press('Shift+ArrowUp')
  await expect(channels.nth(3)).toHaveAttribute('data-bent', 'true')
  await shot(page, 'curve-blue')

  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+Alt+c')
  await tab(page, 'color')
  await click(page, 'inspector.color.mono')
  await tab(page, 'develop')
  await expect(channels).toHaveCount(0)
  await expect(points).toHaveCount(4)
  await click(page, 'inspector.curve.reset')
  await expect(points).toHaveCount(2)
})
