import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

const shots = process.env.JNL_SHOTS
const picture = async (page: Page, name: string) => {
  if (shots) await page.screenshot({ path: shots + '/' + name + '.png', animations: 'disabled' })
}
const rolls = (page: Page) => page.locator('[data-feature="library.roll"]')
const groups = (page: Page) => page.locator('[data-feature="library.roll-group"]')
const field = (page: Page) => feature(page, 'library.roll-filter').locator('input')

test('typing filters the rolls and never hides the open one without a word', async ({ page }) => {
  await load(page)
  const open = page.locator('[data-feature="library.roll"][aria-pressed=true]')
  const first = (await open.textContent())!
  await expect(rolls(page)).toHaveCount(4)
  const last = (await rolls(page).last().locator('span').first().innerText()).trim()
  await field(page).fill(last.toUpperCase())
  await expect(rolls(page)).toHaveCount(2)
  await expect(rolls(page).first()).toContainText(last)
  await expect(feature(page, 'library.roll-other')).toBeVisible()
  await expect(open).toHaveText(first)
  await picture(page, 'rolls-filter-dark')
  await field(page).fill('no such roll')
  await expect(feature(page, 'library.roll-none')).toBeVisible()
  await expect(rolls(page)).toHaveCount(1)
  // Return opens what was found.
  await field(page).fill(last)
  await field(page).press('Enter')
  await expect(open).toContainText(last)
  await expect(feature(page, 'library.roll-other')).toHaveCount(0)
  await expect(rolls(page)).toHaveCount(1)
  await field(page).press('Escape')
  await expect(field(page)).toHaveValue('')
  await expect(rolls(page)).toHaveCount(4)
})

test('rolls are grouped by film and by year, and groups fold', async ({ page }) => {
  await load(page, 'theme=light')
  await feature(page, 'library.roll').locator('xpath=../../..').first().waitFor()
  await page.getByRole('button', { name: /^(胶卷列表|Roll list)$/ }).click()
  await click(page, 'library.group-stock')
  const films = await groups(page).count()
  expect(films).toBeGreaterThan(1)
  await picture(page, 'rolls-groups-light')
  // The group of the open roll keeps showing it.
  const head = groups(page).first()
  await expect(head).toHaveAttribute('aria-expanded', 'true')
  for (let i = 0; i < films; i++) await groups(page).nth(i).click()
  await expect(groups(page).last()).toHaveAttribute('aria-expanded', 'false')
  await expect(rolls(page)).toHaveCount(1)
  await expect(rolls(page).first()).toHaveAttribute('aria-pressed', 'true')
  // A filter looks behind the folded headings too.
  await field(page).fill('o')
  await expect(head).toBeDisabled()
  expect(await rolls(page).count()).toBeGreaterThan(1)
  await field(page).fill('')
  await expect(rolls(page)).toHaveCount(1)

  await page.locator('nav button').nth(1).click()
  await submenu(page, 'rollList').click()
  await expect(page.getByRole('menuitemradio', { name: /按胶片型号|by film/ })).toHaveAttribute('aria-checked', 'true')
  await page.getByRole('menuitemradio', { name: /按年份|by year/ }).click()
  await expect(groups(page).first()).toContainText(/^20\d\d/)
  await page.getByRole('button', { name: /^(胶卷列表|Roll list)$/ }).click()
  await click(page, 'library.group-none')
  await expect(groups(page)).toHaveCount(0)
})

test('the shortcut brings the filter, also with a hidden sidebar', async ({ page }) => {
  await load(page, 'lang=en')
  await click(page, 'shell.sidebar')
  await expect(rolls(page)).toHaveCount(0)
  await page.keyboard.press('Control+Alt+r')
  await expect(field(page)).toBeFocused()
  await page.keyboard.type('zz')
  await expect(feature(page, 'library.roll-none')).toHaveText('No rolls match')
  await picture(page, 'rolls-none-en')
})

test('an empty library has no filter', async ({ page }) => {
  await load(page, 'empty')
  await expect(feature(page, 'library.roll-filter')).toHaveCount(0)
})
