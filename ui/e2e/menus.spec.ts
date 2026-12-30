import { expect, test, type Page } from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
import { load, feature, submenu } from './helpers'

const title = (page: Page, index: number) => page.locator('nav button').nth(index)
const menu = (page: Page) => page.locator('.acrylic[role=menu]:not([data-submenu])')
const flyout = (page: Page) => page.locator('[data-submenu]')

test('the pointer walks along the menus and opens what belongs together', async ({ page }) => {
  await load(page, 'lang=en', 'paused')
  // Nothing opens before the first click.
  await title(page, 1).hover()
  await expect(menu(page)).toHaveCount(0)
  await title(page, 0).click()
  for (const [index, name] of ['File', 'Edit', 'View', 'Roll', 'Photo', 'Develop', 'Help'].entries()) {
    await title(page, index).hover()
    await expect(menu(page)).toHaveAccessibleName(name)
    await expect(title(page, index)).toHaveAttribute('aria-expanded', 'true')
    expect(await menu(page).locator(':scope > button').count(), name).toBeLessThanOrEqual(17)
  }
  await title(page, 4).hover()
  // The mark follows the photo, and choosing closes both levels.
  await submenu(page, 'rating').hover()
  await page.clock.runFor(220)
  await expect(flyout(page).getByRole('menuitemradio', { checked: true })).toHaveAccessibleName('4 ★')
  await flyout(page).getByRole('menuitemradio', { name: '2 ★' }).click()
  await expect(page.locator('[role=menu]')).toHaveCount(0)
  await title(page, 4).click()
  await submenu(page, 'rating').click()
  await expect(flyout(page).getByRole('menuitemradio', { checked: true })).toHaveAccessibleName('2 ★')
  // The way into the submenu may cross a neighbour. Resting there changes it.
  const row = (await submenu(page, 'label').boundingBox())!
  await page.mouse.move(row.x + row.width - 30, row.y + 6)
  await flyout(page).getByRole('menuitemradio').last().hover()
  await page.clock.runFor(320)
  await expect(flyout(page)).toHaveAccessibleName('Rating')
  await page.clock.resume()
  await submenu(page, 'label').hover()
  await expect(flyout(page)).toHaveAccessibleName('Color label')
  await feature(menu(page), 'contact.favorite').hover()
  await expect(flyout(page)).toHaveCount(0)
  await page.mouse.click(700, 420)
  await expect(menu(page)).toHaveCount(0)
})

test('the arrow keys reach every level of a menu', async ({ page }) => {
  await load(page, 'lang=en')
  const key = (name: string) => page.keyboard.press(name)
  await title(page, 0).focus()
  await key('ArrowLeft')
  await expect(title(page, 6)).toBeFocused()
  await key('ArrowLeft')
  await key('ArrowDown')
  await expect(menu(page)).toHaveAccessibleName('Develop')
  await expect(feature(menu(page), 'edit.convert')).toBeFocused()
  await key('End')
  await expect(feature(menu(page), 'heal.detect')).toBeFocused()
  await submenu(page, 'geometry').focus()
  await key('ArrowRight')
  await expect(feature(flyout(page), 'inspector.frame.level')).toBeFocused()
  await key('ArrowDown')
  await expect(feature(flyout(page), 'inspector.frame.line')).toBeFocused()
  await key('ArrowLeft')
  await expect(flyout(page)).toHaveCount(0)
  await expect(submenu(page, 'geometry')).toBeFocused()
  await key('Enter')
  await expect(feature(flyout(page), 'inspector.frame.level')).toBeFocused()
  // Escape goes back one level at a time.
  await key('Escape')
  await expect(flyout(page)).toHaveCount(0)
  await expect(menu(page)).toHaveCount(1)
  await key('ArrowDown')
  await expect(submenu(page, 'film')).toBeFocused()
  await key('ArrowLeft')
  await expect(menu(page)).toHaveAccessibleName('Photo')
  await key('ArrowRight')
  await key('ArrowRight')
  await expect(menu(page)).toHaveAccessibleName('Help')
  await key('Escape')
  await expect(menu(page)).toHaveCount(0)
  await expect(title(page, 6)).toBeFocused()
})

test('menus stay below their titles in a low window', async ({ page }) => {
  await page.setViewportSize({ width: 960, height: 520 })
  await load(page, 'lang=en')
  await title(page, 0).click()
  for (let index = 0; index < 7; index++) {
    await title(page, index).hover()
    const bar = (await title(page, index).boundingBox())!,
      box = (await menu(page).boundingBox())!
    expect(box.y).toBeGreaterThanOrEqual(bar.y + bar.height)
    expect(box.y + box.height).toBeLessThanOrEqual(520)
    expect(box.x + box.width).toBeLessThanOrEqual(960)
  }
  await title(page, 5).hover()
  await submenu(page, 'presets').click()
  const box = (await flyout(page).boundingBox())!
  expect(box.y).toBeGreaterThanOrEqual(48)
  expect(box.y + box.height).toBeLessThanOrEqual(520)
  await feature(flyout(page), 'recipe.open').click()
  await expect(feature(page, 'recipe.file')).toBeVisible()
})

/** Every row of every menu, by its name. */
async function menuRows(page: Page) {
  const all: (string | null)[] = []
  await title(page, 0).click()
  for (let index = 0; index < 7; index++) {
    await title(page, index).hover()
    await expect(title(page, index)).toHaveAttribute('aria-expanded', 'true')
    for (const row of await menu(page).locator(':scope > button').all()) all.push(await row.getAttribute('aria-label'))
  }
  return all
}

test('what cannot be done now keeps its place, dimmed', async ({ page }) => {
  await load(page, 'lang=en')
  const names = await menuRows(page)
  await load(page, 'lang=en&empty')
  // An empty library has no photos to count.
  const plain = (all: (string | null)[]) => all.map((name) => name?.replace(/ \(\d+\)$/, ''))
  expect(plain(await menuRows(page))).toEqual(plain(names))
  await expect(feature(menu(page), 'shell.about')).toBeEnabled()
  await title(page, 3).hover()
  for (const id of ['library.add', 'library.batch', 'library.rename', 'library.remove'])
    await expect(feature(menu(page), id)).toBeDisabled()
  // A submenu still shows what it holds.
  await submenu(page, 'rollOutput').click()
  await expect(feature(flyout(page), 'library.export')).toBeDisabled()
  await submenu(page, 'copyStand').click()
  await expect(feature(flyout(page), 'library.tether')).toBeDisabled()
  await submenu(page, 'orientation').click()
  const orientation = flyout(page).getByRole('menuitemradio')
  await expect(orientation).toHaveCount(2)
  await expect(orientation.first()).toBeDisabled()
  await expect(orientation.last()).toBeDisabled()
})

test('the command palette tells where a command lives', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+k')
  const results = page.getByRole('dialog').locator('[class*=results] button')
  await page.keyboard.type('straighten and rotate')
  await expect(results.first()).toContainText('Develop › Straighten and rotate')
  await expect(results).toHaveCount(6)
  await page.getByRole('searchbox').last().fill('contact')
  await expect(results.first()).toContainText('File')
  await expect(results.nth(1)).toContainText('Roll › Export roll')
  await results.nth(1).click()
  await expect(feature(page, 'print.layout')).toBeVisible()
})

test('open menus are accessible in light and dark', async ({ page }) => {
  for (const theme of ['dark', 'light']) {
    await load(page, 'lang=en&theme=' + theme)
    for (const [index, family] of [[4, 'label'], [5, 'presets']] as const) {
      await title(page, index).click()
      await submenu(page, family).click()
      await expect(flyout(page)).toBeVisible()
      const report = await new AxeBuilder({ page })
        // A menu floats above the landmarks of the page.
        .disableRules('region')
        .analyze()
      expect(report.violations.map((v) => [v.id, v.nodes.map((n) => [n.target, n.failureSummary])]), theme).toEqual([])
      await page.keyboard.press('Escape')
      await page.keyboard.press('Escape')
      await expect(menu(page)).toHaveCount(0)
    }
  }
})
