import { test, expect, type Page } from '@playwright/test'
import { load, feature, click } from './helpers'

const cells = (page: Page) => page.locator('[data-feature="contact.select"]')
const notice = (page: Page) => page.locator('main [role=status].acrylic')
/** Out over the left edge of the window. */
const leave = (page: Page) => page.mouse.move(-20, 300, { steps: 3 })
async function pull(page: Page, index: number, by = 40) {
  const box = (await cells(page).nth(index).boundingBox())!
  await page.mouse.move(box.x + 30, box.y + 30)
  await page.mouse.down()
  await page.mouse.move(box.x + 30 + by, box.y + 30, { steps: 4 })
}

test('dragging a thumbnail takes the photo, or the selection it belongs to', async ({ page }) => {
  await load(page)
  // A click with a trembling hand stays a click.
  await pull(page, 2, 3)
  await page.mouse.up()
  await expect(cells(page).nth(2)).toHaveAttribute('aria-pressed', 'true')
  await expect(notice(page)).toHaveCount(0)

  await pull(page, 0)
  await expect(page.locator('.dragged')).toBeVisible()
  await expect(notice(page)).toHaveCount(0)
  await leave(page)
  await expect(notice(page)).toContainText(/已拖出 1 张|dragged out: 1/)
  await page.mouse.move(700, 500)
  await page.mouse.up()
  // The selection is as it was, and coming back is no click either.
  await expect(cells(page).nth(2)).toHaveAttribute('aria-pressed', 'true')
  await pull(page, 0)
  await page.mouse.move((await cells(page).nth(0).boundingBox())!.x + 32, (await cells(page).nth(0).boundingBox())!.y + 30)
  await page.mouse.up()
  await expect(cells(page).nth(0)).toHaveAttribute('aria-pressed', 'false')
  // The next click counts again.
  await cells(page).nth(0).click()
  await expect(cells(page).nth(0)).toHaveAttribute('aria-pressed', 'true')

  await cells(page).nth(1).click({ modifiers: ['Control'] })
  await pull(page, 1)
  await leave(page)
  await expect(notice(page)).toContainText(/已拖出 2 张|dragged out: 2/)
  await page.mouse.up()
})

test('letting go too early keeps the files, and the settings choose what they are', async ({ page }) => {
  await load(page, 'sharing=700', 'paused')
  await pull(page, 0)
  await leave(page)
  await expect(feature(page, 'share.progress')).toBeVisible()
  // Back inside, nothing is made for another program.
  await page.mouse.move(600, 400)
  await expect(feature(page, 'share.progress')).toHaveCount(0)
  await leave(page)
  await expect(feature(page, 'share.progress')).toBeVisible()
  await page.mouse.up()
  await page.clock.resume()
  await expect(notice(page)).toContainText(/再拖一次|Drag once more/)

  await click(page, 'shell.settings')
  await page.getByRole('tab', { name: /导出|Export/ }).click()
  const choice = feature(page, 'settings.drag-out')
  await expect(choice).toHaveValue('share')
  await choice.selectOption('recipe')
  await expect(choice).toHaveValue('recipe')
})
