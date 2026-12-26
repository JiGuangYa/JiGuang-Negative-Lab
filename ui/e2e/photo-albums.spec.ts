import { expect, test, type Locator, type Page } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

const shots = process.env.JNL_SHOTS
const picture = async (page: Page, name: string) => {
  if (shots) await page.screenshot({ path: shots + '/' + name + '.png', animations: 'disabled' })
}
const cells = (page: Page) => page.locator('[data-feature="contact.select"]')
const albums = (page: Page) => page.locator('[data-feature="album.own"]')
const rolls = (page: Page) => page.locator('[data-feature="library.roll"]')
const order = (page: Page) => cells(page).evaluateAll((els) => els.map((x) => x.closest('[data-takes]')?.getAttribute('data-takes') ?? ''))
const centre = async (el: Locator, x = 0.5) => {
  const box = (await el.boundingBox())!
  return [box.x + box.width * x, box.y + box.height / 2] as const
}
async function carry(page: Page, from: Locator, to: Locator, x = 0.5) {
  const [ax, ay] = await centre(from), [bx, by] = await centre(to, x)
  await page.mouse.move(ax, ay)
  await page.mouse.down()
  await page.mouse.move(ax + 10, ay + 10)
  await page.mouse.move(bx, by, { steps: 5 })
}
async function create(page: Page, name: string) {
  await click(page, 'album.create')
  const field = page.getByRole('dialog').locator('input')
  await expect(field).not.toHaveValue('')
  await field.fill(name)
  await field.press('Enter')
  await expect(page.locator('h1').first()).toHaveText(name)
}
async function filled(page: Page, count = 3) {
  await load(page)
  await cells(page).nth(0).click()
  await cells(page).nth(count - 1).click({ modifiers: ['Shift'] })
  await cells(page).nth(0).click({ button: 'right' })
  await submenu(page, 'photoAlbums').click()
  await click(page, 'album.collect')
  await page.getByRole('dialog').locator('input').fill('Portfolio')
  await page.getByRole('dialog').locator('button.primary').click()
  await expect(albums(page)).toContainText('Portfolio')
  await expect(cells(page)).toHaveCount(count)
}

for (const theme of ['dark', 'light'])
  test('an empty album is filled by dragging and is one step back, ' + theme, async ({ page }) => {
    await load(page, 'theme=' + theme)
    await create(page, 'Portfolio')
    await expect(page.getByText(/相簿里还没有照片|No photos in this album yet/)).toBeVisible()
    await picture(page, 'album-empty-' + theme)
    await click(page, 'library.all')
    await cells(page).nth(0).click()
    await cells(page).nth(1).click({ modifiers: ['Shift'] })
    await carry(page, cells(page).nth(1), albums(page).first())
    await expect(feature(page, 'album.drop')).toHaveText(/Portfolio/)
    await expect(page.locator('.dragged b')).toHaveText('2')
    await picture(page, 'album-drop-' + theme)
    await page.mouse.up()
    await expect(page.locator('.dragged')).toHaveCount(0)
    await expect(albums(page).first()).toHaveText('Portfolio2')
    await expect(feature(page, 'library.all')).toHaveAttribute('aria-pressed', 'true')
    await page.keyboard.press('Control+z')
    await expect(albums(page).first()).toHaveText('Portfolio0')
  })

test('the album is arranged by dragging and by keyboard, and only in its own order', async ({ page }) => {
  await filled(page)
  const [a, b, c] = await order(page)
  await cells(page).nth(0).click()
  await carry(page, cells(page).nth(0), cells(page).nth(2), 0.9)
  await expect(cells(page).nth(2).locator('xpath=ancestor-or-self::*[@data-takes]')).toHaveAttribute('data-lands', 'after')
  await picture(page, 'album-arrange')
  await page.mouse.up()
  await expect.poll(() => order(page)).toEqual([b, c, a])
  await page.keyboard.press('Control+Alt+ArrowLeft')
  await expect.poll(() => order(page)).toEqual([b, a, c])
  await page.keyboard.press('Control+Alt+ArrowRight')
  await expect.poll(() => order(page)).toEqual([b, c, a])
  // Escape puts everything back, and the click after it is none.
  await carry(page, cells(page).nth(2), cells(page).nth(0), 0.1)
  await page.keyboard.press('Escape')
  await expect(page.locator('.dragged')).toHaveCount(0)
  await page.mouse.up()
  await expect.poll(() => order(page)).toEqual([b, c, a])

  await click(page, 'contact.sort')
  await expect(feature(page, 'album.order')).toHaveAttribute('aria-pressed', 'true')
  await picture(page, 'album-sort')
  await page.getByRole('button', { name: /^(文件名|Name)/ }).first().click()
  await expect.poll(() => order(page)).toEqual([a, b, c])
  await cells(page).nth(0).click({ button: 'right' })
  await submenu(page, 'photoAlbums').click()
  await expect(feature(page, 'album.first')).toBeDisabled()
  await picture(page, 'album-menu')
})

test('photos leave an album, albums are renamed and deleted, and no photo is lost', async ({ page }) => {
  await filled(page)
  await cells(page).nth(0).click()
  await cells(page).nth(0).click({ button: 'right' })
  await submenu(page, 'photoAlbums').click()
  await expect(feature(page, 'album.toggle')).toHaveAttribute('aria-checked', 'true')
  await click(page, 'album.remove')
  await expect(cells(page)).toHaveCount(2)
  await albums(page).first().click({ button: 'right' })
  await click(page, 'album.rename')
  await page.getByRole('dialog').locator('input').fill('Prints')
  await page.getByRole('dialog').locator('input').press('Enter')
  await expect(albums(page).first()).toContainText('Prints')
  await click(page, 'library.all')
  const all = await cells(page).count()
  await albums(page).first().click({ button: 'right' })
  await click(page, 'album.delete')
  await page.getByRole('dialog').locator('button.primary').click()
  await expect(albums(page)).toHaveCount(0)
  await expect(cells(page)).toHaveCount(all)
  await page.keyboard.press('Control+z')
  await expect(albums(page).first()).toHaveText('Prints2')
})

test('a photo dropped on a roll moves there', async ({ page }) => {
  await load(page)
  const target = rolls(page).nth(1)
  await rolls(page).first().click()
  const before = await cells(page).count()
  await carry(page, cells(page).nth(0), target)
  await expect(feature(page, 'library.drop')).toBeVisible()
  await picture(page, 'roll-drop')
  await page.mouse.up()
  // Another film asks first.
  await expect(async () => {
    const dialog = page.getByRole('dialog')
    if (await dialog.count()) await dialog.locator('button.primary').click()
    expect(await cells(page).count()).toBe(before - 1)
  }).toPass()
})
