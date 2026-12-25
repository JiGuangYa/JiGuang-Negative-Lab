import { expect, test, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

const panes = (page: Page) => page.evaluate(() =>
  [...document.querySelectorAll('[data-feature="contact.grid"],[data-feature="library.all"],aside,[role=separator]')]
    .map((e) => { const r = e.getBoundingClientRect(); return [Math.round(r.x), Math.round(r.width)] }))
const inspector = (page: Page) => page.locator('[role=tab][data-feature="inspector.develop"]')
const sidebar = (page: Page) => feature(page, 'library.all')
const cells = (page: Page) => page.locator('[data-feature="contact.select"]')

test('H leaves only the photo, a tool works there, and H brings the same panes back', async ({ page }) => {
  await load(page, 'strip')
  const before = await panes(page)
  expect(before.length).toBeGreaterThan(2)
  const main = page.locator('main'), narrow = (await main.boundingBox())!.width
  await page.keyboard.press('h')
  await expect(sidebar(page)).toHaveCount(0)
  await expect(inspector(page)).toHaveCount(0)
  await expect(cells(page)).toHaveCount(0)
  await expect(page.getByText('按 H 恢复面板')).toBeVisible()
  expect((await main.boundingBox())!.width).toBeGreaterThan(narrow + 500)
  // A tool does not bring its panel back.
  await page.keyboard.press('r')
  await expect(page.locator('main').getByRole('button', { name: '完成' })).toBeVisible()
  await expect(inspector(page)).toHaveCount(0)
  await page.keyboard.press('Enter')
  const name = feature(page, 'preview.status'), first = await name.innerText()
  await page.keyboard.press('ArrowRight')
  await expect(name).not.toHaveText(first)
  // The strip names the photo, so the same one is compared.
  await page.keyboard.press('ArrowLeft')
  await expect(name).toHaveText(first)
  await page.keyboard.press('h')
  await expect(sidebar(page)).toBeVisible()
  expect(await panes(page)).toEqual(before)
})

test('Escape ends the open tool first, then the photo on its own', async ({ page }) => {
  await load(page)
  await page.keyboard.press('h')
  await page.keyboard.press('r')
  await page.keyboard.press('Escape')
  await expect(page.locator('main').getByRole('button', { name: '完成' })).toHaveCount(0)
  await expect(inspector(page)).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(inspector(page)).toBeVisible()
  // The letter is typed in a field.
  await feature(page, 'workspace.search').click()
  await page.keyboard.press('h')
  await expect(sidebar(page)).toBeVisible()
})

test('one pane called back ends it and leaves the others hidden', async ({ page }) => {
  await load(page)
  await page.keyboard.press('h')
  await expect(feature(page, 'shell.inspector')).toHaveAttribute('aria-pressed', 'false')
  await click(page, 'shell.inspector')
  await expect(inspector(page)).toBeVisible()
  await expect(cells(page).first()).toBeVisible()
  await expect(sidebar(page)).toHaveCount(0)
})

test('it is in the view menu and is not kept', async ({ page }) => {
  await load(page)
  await page.locator('nav button').nth(2).click()
  await click(page, 'shell.photo-only')
  await expect(sidebar(page)).toHaveCount(0)
  await page.waitForTimeout(600)
  await load(page)
  await expect(sidebar(page)).toBeVisible()
  await expect(inspector(page)).toBeVisible()
})

for (const theme of ['light', 'dark'] as const) test('photo only in ' + theme, async ({ page }) => {
  test.skip(!process.env.JNL_SHOTS)
  await page.emulateMedia({ colorScheme: theme })
  await load(page, 'theme=' + theme)
  await page.keyboard.press('h')
  await page.keyboard.press('r')
  await page.waitForTimeout(500)
  await page.screenshot({ path: process.env.JNL_SHOTS + '/photo-only-' + theme + '.png' })
})
