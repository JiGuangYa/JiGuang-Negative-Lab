import { expect, test, type Page } from '@playwright/test'
import { feature, load, submenu } from './helpers'

async function row(page: Page, id: string) {
  await page.locator('nav button').nth(2).click()
  await submenu(page, 'secondDisplay').click()
  return feature(page.locator('[role=menu]'), id)
}
async function open(page: Page, query = 'lang=en') {
  await load(page, query)
  const [second] = await Promise.all([page.waitForEvent('popup'), page.keyboard.press('Control+Shift+d')])
  await expect.poll(() => widths(second)).toEqual([true])
  return second
}
const canvases = (second: Page) => second.locator('canvas[data-second]')
const widths = (second: Page) => canvases(second).evaluateAll((els) => els.map((el) => (el as HTMLCanvasElement).width > 1))
const shown = (second: Page) => canvases(second).evaluateAll((els) => els.map((el) => (el as HTMLElement).dataset.second!))
const cells = (page: Page) => page.locator('[data-feature="contact.select"]')

test('the second display follows the selection, or stays on a locked photo', async ({ page }) => {
  const second = await open(page)
  const [first] = await shown(second)
  await cells(page).nth(1).click()
  await expect.poll(() => shown(second)).not.toEqual([first])
  const [next] = await shown(second)

  await second.mouse.move(300, 300)
  await second.mouse.move(320, 300)
  const lock = second.getByRole('button', { name: 'Lock to this photo' })
  await lock.click()
  await expect(second.getByRole('button', { name: 'Locked' })).toHaveAttribute('aria-pressed', 'true')
  await cells(page).nth(3).click()
  await expect(cells(page).nth(3)).toHaveAttribute('aria-pressed', 'true')
  expect(await shown(second)).toEqual([next])
  await (await row(page, 'second-display.lock')).click()
  await expect.poll(() => shown(second)).not.toEqual([next])
})

test('it compares, and shows several photos in the lightbox', async ({ page }) => {
  const second = await open(page)
  await (await row(page, 'second-display.comparison')).click()
  await expect.poll(() => widths(second)).toEqual([true, true])
  const sides = (await shown(second)).map((x) => x.split(':')[1])
  expect(sides).toEqual(['original', 'current'])
  await expect(second.getByText('Original')).toBeVisible()

  await (await row(page, 'second-display.lightbox')).click()
  await expect(canvases(second)).toHaveCount(1)
  const name = await canvases(second).getAttribute('aria-label')
  await expect(second.locator('figcaption')).toContainText(name!)
  await cells(page).nth(0).click()
  await cells(page).nth(2).click({ modifiers: ['Shift'] })
  await expect(canvases(second)).toHaveCount(3)
  await expect.poll(() => widths(second)).toEqual([true, true, true])
})

test('keys work on both displays and Escape closes the second one', async ({ page }) => {
  const second = await open(page)
  const [first] = await shown(second)
  await second.keyboard.press('ArrowRight')
  await expect.poll(() => shown(second)).not.toEqual([first])
  await Promise.all([second.waitForEvent('close'), 
    // The window is gone before the key is up.
    second.keyboard.down('Escape').catch(() => {})])
  await expect(await row(page, 'second-display.window')).toHaveText(/Show photo on second display/)
})

test('a window closed by the system is closed for JNL, too', async ({ page }) => {
  const second = await open(page)
  await second.close()
  const title = await row(page, 'second-display.window')
  await expect(title).toHaveText(/Show photo on second display/)
  await title.click()
  await expect.poll(() => page.context().pages().length).toBe(2)
})

test('the display can be chosen, and without one the menu says why', async ({ page }) => {
  await load(page, 'lang=en')
  await row(page, 'second-display.window')
  const other = page.getByRole('menuitemradio', { name: 'LG TV' })
  await expect(page.getByRole('menuitemradio', { name: 'DELL U2723QE' })).toHaveAttribute('aria-checked', 'true')
  await Promise.all([page.waitForEvent('popup'), other.click()])
  await row(page, 'second-display.window')
  await expect(other).toHaveAttribute('aria-checked', 'true')

  await load(page, 'lang=en&onedisplay')
  const title = await row(page, 'second-display.window')
  await expect(title).toBeDisabled()
  await expect(title).toHaveAttribute('data-tip', 'Connect another display to use this.')
})

for (const theme of ['light', 'dark'])
  test('pictures of the second display, ' + theme + ' @screenshots', async ({ page }) => {
    const out = '/tmp/jnl-rounds/r7/shots/show/' + theme + '-'
    await page.emulateMedia({ colorScheme: theme as 'light' })
    const second = await open(page, theme === 'light' ? 'lang=en' : '')
    await second.setViewportSize({ width: 1600, height: 900 })
    for (const content of ['photo', 'comparison', 'lightbox']) {
      await (await row(page, 'second-display.' + content)).click()
      await second.waitForTimeout(700)
      await second.mouse.move(300, 300 + Math.random() * 90)
      await second.waitForTimeout(300)
      await second.screenshot({ path: out + content + '.png' })
    }
    await cells(page).nth(0).click()
    await cells(page).nth(4).click({ modifiers: ['Shift'] })
    await second.waitForTimeout(900)
    await second.screenshot({ path: out + 'several.png' })
    await row(page, 'second-display.window')
    await page.waitForTimeout(400)
    await page.screenshot({ path: out + 'menu.png' })
  })
