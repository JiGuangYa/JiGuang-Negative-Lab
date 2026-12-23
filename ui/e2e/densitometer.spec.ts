import { expect, test } from '@playwright/test'
import { feature, load, preview, shot } from './helpers'

test('D reads the photo under the pointer and keeps up to eight spots', async ({ page }) => {
  await load(page)
  const panel = feature(page, 'inspector.densitometer'),
    spots = page.locator('[data-feature="preview.densitometer.spot"]')
  await expect(panel).toHaveCount(0)
  await page.keyboard.press('d')
  await expect(panel).toBeVisible()
  const picture = (await preview(page).boundingBox())!
  const at = (x: number, y: number) => [picture.x + picture.width * x, picture.y + picture.height * y] as const

  // The first row follows the pointer.
  const pointer = panel.locator('tbody tr').first()
  await expect(pointer).toContainText('—')
  await page.mouse.move(...at(0.3, 0.2))
  await expect(pointer.locator('td').nth(1)).toHaveText('VIII')
  await page.mouse.move(...at(0.3, 0.8))
  await expect(pointer.locator('td').nth(1)).toHaveText(/^I+$/)
  await page.mouse.move(...at(0.3, 0.2))
  await expect(pointer.locator('td').nth(6)).toHaveText(/^1\.\d\d$/)

  await page.mouse.click(...at(0.3, 0.2))
  await page.mouse.click(...at(0.6, 0.5))
  await expect(spots).toHaveCount(2)
  await expect(panel.locator('tbody tr')).toHaveCount(3)
  await expect(panel).toContainText(/取样点相差 \d 区 · 密度 0\.\d\d|Zone spread \d/)

  // A spot keeps its distance from the pointer that drags it.
  const spot = spots.nth(1),
    before = (await spot.boundingBox())!,
    middle = [before.x + before.width / 2, before.y + before.height / 2] as const
  expect(Math.abs(middle[0] - at(0.6, 0.5)[0])).toBeLessThan(1.5)
  await page.mouse.move(middle[0] + 5, middle[1] + 4)
  await page.mouse.down()
  await page.mouse.move(middle[0] + 45, middle[1] + 34, { steps: 6 })
  await page.mouse.up()
  await expect.poll(async () => Math.round((await spot.boundingBox())!.x - before.x)).toBe(40)
  await expect(spots).toHaveCount(2)

  // A zone tints its part of the picture; the same zone again clears it.
  const zone = feature(page, 'inspector.densitometer.zones').getByRole('button').nth(5)
  await zone.click()
  await expect(zone).toHaveAttribute('aria-pressed', 'true')
  await page.mouse.move(...at(0.45, 0.35))
  await shot(page, 'densitometer')
  await zone.click()
  await expect(zone).toHaveAttribute('aria-pressed', 'false')

  // Double-click, the menu and the keyboard remove a spot, never zoom.
  await spot.dblclick()
  await expect(spots).toHaveCount(1)
  await spots.first().click({ button: 'right' })
  await page.locator('[role=group] button', { hasText: /移除取样点|Remove Spot/ }).click()
  await expect(spots).toHaveCount(0)
  for (let i = 0; i < 9; i++) await page.mouse.click(...at(0.1 + i * 0.09, 0.4))
  await expect(spots).toHaveCount(8)
  await spots.first().focus()
  await page.keyboard.press('Delete')
  await expect(spots).toHaveCount(7)
  await feature(page, 'inspector.densitometer.clear').click()
  await expect(spots).toHaveCount(0)

  // A tool takes the photo over; the readings come back after it.
  await page.mouse.click(...at(0.3, 0.2))
  await page.keyboard.press('q')
  await expect(spots).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(spots).toHaveCount(1)
  await page.keyboard.press('Escape')
  await expect(panel).toHaveCount(0)
})
