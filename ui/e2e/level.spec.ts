import { expect, test } from '@playwright/test'
import { feature, load, shot, tab } from './helpers'

test('a roll is looked over before its frames are straightened', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+Shift+l')
  const sheet = feature(page, 'level.show'),
    frames = feature(page, 'level.frame').getByRole('button')
  await expect(sheet).toBeVisible()
  await expect(feature(page, 'level.progress')).toHaveCount(0)
  const tilted = feature(page, 'level.frame').locator('[data-status=tilted]')
  expect(await tilted.count()).toBeGreaterThan(5)
  const apply = feature(page, 'level.apply')
  const count = async () => Number((await apply.innerText()).match(/\d+/)?.[0] ?? 0)
  const suggested = await count()
  expect(suggested).toBeGreaterThan(5)

  // A chosen frame is shown level; pointing at it shows it as it is.
  const first = tilted.first(),
    picture = first.locator('canvas').locator('..')
  await expect(first).toHaveAttribute('aria-pressed', 'true')
  await expect(picture).toHaveAttribute('style', /rotate\(1\.4/)
  await page.mouse.move(5, 5)
  await expect.poll(() => picture.evaluate((el) => getComputedStyle(el).transform)).toMatch(/^matrix/)
  await first.hover()
  await expect.poll(() => picture.evaluate((el) => getComputedStyle(el).transform)).toBe('none')
  await shot(page, 'level-hover')
  await page.mouse.move(5, 5)
  await shot(page, 'level')

  await first.click()
  await expect(first).toHaveAttribute('aria-pressed', 'false')
  expect(await count()).toBe(suggested - 1)
  // Frames without a line, or level already, cannot be chosen.
  await feature(page, 'level.frame').locator('[data-status=unknown]').first().click()
  expect(await count()).toBe(suggested - 1)
  await feature(page, 'level.all').click()
  await feature(page, 'level.all').click()
  await expect(apply).toBeDisabled()
  await feature(page, 'level.all').click()

  await feature(page, 'level.reference').selectOption('frame')
  await expect(feature(page, 'level.frame').locator('[data-status=unknown]')).toHaveCount(await frames.count())
  await feature(page, 'level.reference').selectOption('automatic')
  await apply.click()
  await expect(sheet).toHaveCount(0)
  await tab(page, 'frame')
  const angle = feature(page, 'inspector.frame.straighten').locator('input[type=number]')
  await expect(angle).toHaveValue(/^1\.40?$/)
  // One undo for the whole roll.
  await page.keyboard.press('Control+z')
  await expect(angle).toHaveValue(/^0(\.0+)?$/)
})

test('one photo is straightened at once', async ({ page }) => {
  await load(page)
  await tab(page, 'frame')
  const angle = feature(page, 'inspector.frame.straighten').locator('input[type=number]')
  await feature(page, 'inspector.frame.level').click()
  await expect(angle).toHaveValue(/^1\.40?$/)
  await page.keyboard.press('Control+z')
  await expect(angle).toHaveValue(/^0(\.0+)?$/)
  await page.keyboard.press('Control+l')
  await expect(angle).toHaveValue(/^1\.40?$/)

  await feature(page, 'library.roll').click({ button: 'right' })
  await feature(page, 'library.level').click()
  await expect(feature(page, 'level.show')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(feature(page, 'level.show')).toHaveCount(0)
})
