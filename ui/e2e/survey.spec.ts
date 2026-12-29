import { expect, test, type Page } from '@playwright/test'
import { drag, feature, load, submenu } from './helpers'

async function open(page: Page, last: number, query = 'lang=en', clock?: 'paused') {
  await load(page, query, clock)
  await page.locator('[data-feature="contact.select"]').nth(last).click({ modifiers: ['Shift'] })
  await page.locator('nav button').nth(2).click()
  await submenu(page, 'compare').click()
  await page.getByRole('menuitem', { name: 'Survey' }).click()
  const survey = feature(page, 'lightbox.survey')
  const pages = survey.locator('canvas[data-lightbox]')
  await expect(pages).toHaveCount(last + 1)
  await expect.poll(() => pages.evaluateAll((els) => els.every((el) => (el as HTMLCanvasElement).width > 1))).toBe(true)
  return survey
}
/** Which point of each picture lies in the middle of its cell, and how large it is. */
const places = (page: Page) =>
  page.locator('canvas[data-lightbox]').evaluateAll((els) =>
    els.map((el) => {
      const p = el.getBoundingClientRect(),
        c = el.closest('button')!.getBoundingClientRect()
      return { x: (c.x + c.width / 2 - p.x) / p.width, y: (c.y + c.height / 2 - p.y) / p.height, z: p.width / el.parentElement!.offsetWidth }
    }),
  )
const cell = (page: Page, i: number) => page.locator('canvas[data-lightbox]').nth(i).locator('../..')

test('survey photos zoom and move together, one can be moved alone', async ({ page }) => {
  const survey = await open(page, 2)
  const readout = survey.locator('[data-feature="preview.zoom"]'),
    realign = feature(page, 'survey.realign')
  await expect(readout).toHaveText('Fit')
  await expect(realign).toBeDisabled()

  // The wheel zooms around the pointer, in all cells alike.
  const box = (await cell(page, 1).boundingBox())!
  await page.mouse.move(box.x + box.width * 0.7, box.y + box.height * 0.4)
  await page.mouse.wheel(0, -500)
  await expect(readout).toHaveText(/%/)
  const zoomed = await places(page)
  expect(zoomed[0].z).toBeGreaterThan(3)
  expect(zoomed[0].x).toBeGreaterThan(0.55)
  for (const p of zoomed) {
    expect(p.x).toBeCloseTo(zoomed[0].x, 2)
    expect(p.y).toBeCloseTo(zoomed[0].y, 2)
  }
  await drag(page, cell(page, 0), 60, 40)
  const moved = await places(page)
  expect(moved[2].x).toBeLessThan(zoomed[2].x - 0.01)
  expect(moved[2].x).toBeCloseTo(moved[0].x, 2)

  // Alt moves one alone; it keeps its distance while all move on.
  await page.keyboard.down('Alt')
  await drag(page, cell(page, 1), -50, 0)
  await page.keyboard.up('Alt')
  const apart = await places(page)
  expect(apart[0].x).toBeCloseTo(moved[0].x, 3)
  expect(apart[1].x).toBeGreaterThan(moved[1].x + 0.01)
  await drag(page, cell(page, 0), 30, 0)
  const on = await places(page)
  expect(on[1].x - on[0].x).toBeCloseTo(apart[1].x - apart[0].x, 2)

  // Dragging selects nothing, a click does, and marks keep the zoom.
  await expect(cell(page, 0)).toHaveAttribute('aria-pressed', 'false')
  await expect(cell(page, 1)).toHaveAttribute('aria-pressed', 'false')
  await cell(page, 1).click()
  await expect(cell(page, 1)).toHaveAttribute('aria-pressed', 'true')
  await page.keyboard.press('4')
  await expect(cell(page, 1).locator('../..').getByLabel('4 ★')).toBeVisible()
  expect((await places(page))[1].x).toBeCloseTo(on[1].x, 2)
  await realign.click()
  const level = await places(page)
  expect(level[1].x).toBeCloseTo(level[0].x, 2)
  await expect(realign).toBeDisabled()

  await page.keyboard.press('z')
  await expect(readout).toHaveText('Fit')
  await cell(page, 2).dblclick({ position: { x: 60, y: 60 } })
  await expect(readout).toHaveText('100%')
  await survey.getByRole('button', { name: 'Zoom out' }).click()
  await expect(readout).toHaveText('77%')
  await readout.click()
  await expect(readout).toHaveText('Fit')
  await page.keyboard.press('Escape')
  await expect(survey).toBeHidden()
  // The photo behind did not zoom along.
  await expect(feature(page, 'preview.zoom')).toHaveText('Fit')
})

test('zoomed survey photos say that their detail is loading and show it', async ({ page }) => {
  const survey = await open(page, 1, 'lang=en&decoding=900', 'paused')
  await page.keyboard.press('z')
  await page.clock.runFor(180) // Request detail, keeping the decode pending.
  await expect(survey.getByText('Loading detail').first()).toBeVisible()
  await page.clock.resume()
  const details = survey.locator('canvas[data-survey-detail]')
  await expect.poll(() => details.evaluateAll((els) => els.every((el) => !(el as HTMLCanvasElement).hidden))).toBe(true)
  await expect(survey.getByText('Loading detail')).toHaveCount(0)
  // The detail lies exactly over the part of the picture in view.
  for (let i = 0; i < 2; i++) {
    const d = (await details.nth(i).boundingBox())!,
      c = (await cell(page, i).boundingBox())!
    expect(Math.abs(d.x + d.width / 2 - c.x - c.width / 2)).toBeLessThan(2)
    expect(Math.abs(d.width - c.width)).toBeLessThan(2)
  }
  await survey.getByRole('button', { name: 'Remove from Survey' }).first().click()
  await expect(survey).toBeHidden()
})
