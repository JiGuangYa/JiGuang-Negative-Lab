import { expect, test, type Page } from '@playwright/test'
import { feature, load, tab } from './helpers'

const film = (page: Page) => page.locator('[data-feature="frame.roll-edge"][data-canvas]')
const section = (page: Page) => page.locator('[data-feature="frame.roll-edge"][data-phase]')
const picture = (page: Page) => page.locator('[data-feature="preview.ahead"]')

test('the film lies whole on the stage and the picture keeps its place in it', async ({ page }) => {
  await load(page, 'filmEdge=source')
  await expect(film(page)).toBeVisible()
  const boxes = async () => {
    const stage = (await feature(page, 'preview.zoom').first().boundingBox().catch(() => null)) && (await page.locator('main').boundingBox())
    return { stage: stage!, film: (await film(page).boundingBox())!, picture: (await picture(page).boundingBox())! }
  }
  const fitted = await boxes()
  expect(fitted.film.x).toBeGreaterThanOrEqual(fitted.stage.x)
  expect(fitted.film.y).toBeGreaterThanOrEqual(fitted.stage.y)
  expect(fitted.film.x + fitted.film.width).toBeLessThanOrEqual(fitted.stage.x + fitted.stage.width)
  expect(fitted.film.y + fitted.film.height).toBeLessThanOrEqual(fitted.stage.y + fitted.stage.height)
  const share = ({ film, picture }: { film: { x: number; y: number; width: number; height: number }; picture: { x: number; y: number; width: number; height: number } }) => [
    (picture.x - film.x) / film.width, (picture.y - film.y) / film.height, picture.width / film.width, picture.height / film.height]
  const place = share(fitted)
  for (const [i, value] of [0.03, 0.16, 0.94, 0.68].entries()) expect(place[i]).toBeCloseTo(value, 2)

  // Zoomed in, both move as one.
  await picture(page).dblclick({ position: { x: fitted.picture.width * 0.3, y: fitted.picture.height * 0.3 } })
  await expect.poll(async () => (await boxes()).picture.width).toBeGreaterThan(fitted.picture.width * 1.2)
  await page.waitForTimeout(400)
  for (const [i, value] of share(await boxes()).entries()) expect(value).toBeCloseTo(place[i], 2)
})

test('a tool and the original have the stage to themselves', async ({ page }) => {
  await load(page, 'filmEdge=source')
  await expect(film(page)).toBeVisible()
  await page.keyboard.press('r')
  await expect(film(page)).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(film(page)).toBeVisible()
})

test('choosing, changing and removing the frame of the roll', async ({ page }) => {
  await load(page, 'lang=en')
  await tab(page, 'frame')
  const choice = feature(page, 'inspector.frame.sprockets')
  await expect(section(page)).toHaveCount(0)
  await choice.selectOption('roll')
  await expect(section(page)).toBeVisible()
  await expect(film(page)).toHaveCount(0)
  await section(page).getByRole('button', { name: 'Choose a frame with sprocket holes…' }).click()
  const dialog = page.getByRole('dialog')
  await dialog.getByRole('button').filter({ has: page.locator('canvas') }).nth(1).click()
  await expect(dialog).toHaveCount(0)
  await expect(film(page)).toBeVisible()
  await expect(section(page).getByRole('button', { name: 'Change…' })).toBeVisible()
  await section(page).getByRole('button', { name: 'Remove' }).click()
  await expect(film(page)).toHaveCount(0)
  await choice.selectOption('own')
  await expect(section(page)).toHaveCount(0)
})

test('says what is wrong with a frame and lets one cancel', async ({ page }) => {
  await load(page, 'lang=en&filmEdge=noWholeHolesOnBothSides')
  await tab(page, 'frame')
  await expect(section(page).getByRole('status')).toHaveText('Both rows of sprocket holes are not shown in full. Try another frame.')
  await load(page, 'lang=en&filmEdge=offline')
  await tab(page, 'frame')
  await expect(section(page).getByRole('status')).toContainText('offline')
  await expect(film(page)).toBeVisible()
  await load(page, 'lang=en&filmEdge=measuring')
  await tab(page, 'frame')
  await section(page).getByRole('button', { name: 'Cancel' }).click()
  await expect(section(page)).toHaveAttribute('data-phase', 'cancelled')
})

test('a photo offers its own film to the roll', async ({ page }) => {
  await load(page, 'lang=en&filmEdge')
  await expect(film(page)).toHaveCount(0)
  await feature(page, 'contact.select').nth(1).click({ button: 'right' })
  await page.getByRole('menuitem', { name: 'Use This Film Edge for the Roll' }).click()
  await expect(film(page)).toBeVisible()
})
