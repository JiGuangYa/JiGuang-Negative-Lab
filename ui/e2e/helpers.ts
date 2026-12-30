import type AxeBuilder from '@axe-core/playwright'
import { expect, type Page, type Locator } from '@playwright/test'
export const feature = (root: Page | Locator, id: string) =>
  root.locator('[data-feature="' + id + '"]').first()
export const click = (root: Page | Locator, id: string) => feature(root, id).click()
/** The row that opens a submenu. */
export const submenu = (root: Page | Locator, name: string) => root.locator('[data-menu="' + name + '"]')
export async function load(page: Page, query = '', clock?: 'paused') {
  if (clock === 'paused') {
    // Stop before navigation. No running page timer can race the pause.
    const now = Date.now()
    await page.clock.install({ time: now - 60_000 })
    await page.clock.pauseAt(now)
  }
  await page.goto('/?mock=1&' + query)
  await expect(feature(page, 'workspace.search')).toBeVisible()
  if (!query.includes('empty')) {
    await expect(feature(page, 'preview.status')).toBeVisible()
    const ready = expect(feature(page, 'preview.loading')).toHaveCount(0)
    if (clock === 'paused') await runWithFrames(page, ready)
    else await ready
  }
}
/** Advance a paused page while a preview needs its timers. The original
 * check runs once and keeps its own deadline. */
export async function runWithFrames<T>(page: Page, work: Promise<T>) {
  let pending = true
  const done = () => { pending = false }
  void work.then(done, done)
  while (pending) await page.clock.runFor(16)
  return work
}
/** Axe opens and closes a second page to finish the audit. The clock belongs
 * to both pages, so let it run by itself until that page has closed. */
export async function auditWithClock(page: Page, audit: AxeBuilder) {
  await page.clock.resume()
  const result = await audit.analyze()
  const now = await page.evaluate(() => Date.now())
  await page.clock.pauseAt(now + 60_000)
  return result
}
export const tab = (p: Page, name: string) => feature(p, 'inspector.' + name).click()
export async function drag(page: Page, el: Locator, dx: number, dy: number, x = 0.5, y = 0.5) {
  const box = (await el.boundingBox())!
  await page.mouse.move(box.x + box.width * x, box.y + box.height * y)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width * x + dx, box.y + box.height * y + dy, { steps: 6 })
  await page.mouse.up()
}
export const preview = (p: Page) => p.locator('main svg[viewBox="0 0 1 1"]')
/** Counts the presets from one, as they stand in the list. */
export async function choosePreset(page: Page, index: number) {
  await click(page, 'preset.choose')
  await page.locator('[data-preset]').nth(index - 1).click()
}
export async function shot(page: Page, id: string) {
  await page.waitForTimeout(420)
  await page.screenshot({ path: 'output/screenshots/' + id + '.png', animations: 'disabled' })
}
