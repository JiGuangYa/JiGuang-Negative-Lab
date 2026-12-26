import { expect, test } from '@playwright/test'
import { feature, load, shot, submenu } from './helpers'

test('dust at the same place is repaired on the whole roll', async ({ page }) => {
  await load(page)
  const open = async () => {
    await feature(page, 'library.roll').click({ button: 'right' })
    await submenu(page, 'copyStand').click()
    await feature(page, 'library.fixed-dust').click()
  }
  await open()
  const sheet = feature(page, 'dust.fixed'),
    places = page.locator('[data-feature="dust.fixed.place"]'),
    apply = feature(page, 'dust.fixed.apply')
  await expect(sheet).toBeVisible()
  await expect(places).toHaveCount(4)
  const all = Number((await apply.innerText()).match(/\d+/)![0])
  expect(all).toBeGreaterThan(4)
  await shot(page, 'fixed-dust')

  // A place is where its circle is, also a hair.
  const map = (await places.first().locator('..').boundingBox())!,
    dot = (await places.first().boundingBox())!
  expect(Math.abs((dot.x + dot.width / 2 - map.x) / map.width - 0.22)).toBeLessThan(0.01)
  expect(Math.abs((dot.y + dot.height / 2 - map.y) / map.height - 0.31)).toBeLessThan(0.01)

  expect(Math.abs(dot.width - dot.height)).toBeLessThan(1)

  await feature(page, 'dust.fixed.all').click()
  await expect(apply).toBeDisabled()
  // The keyboard reaches a place.
  await places.nth(3).focus()
  await page.keyboard.press('Space')
  await expect(places.nth(3)).toHaveAttribute('aria-pressed', 'true')
  const some = Number((await apply.innerText()).match(/\d+/)![0])
  expect(some).toBeLessThan(all)
  await shot(page, 'fixed-dust-one')
  await apply.click()
  await expect(sheet).toHaveCount(0)

  // It is not offered again, until it is undone.
  await open()
  await expect(places).toHaveCount(3)
  await page.keyboard.press('Escape')
  await expect(sheet).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await open()
  await expect(places).toHaveCount(4)
})
