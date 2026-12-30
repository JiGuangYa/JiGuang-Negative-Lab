import { mkdirSync } from 'node:fs'
import { expect, test, type Page } from '@playwright/test'
import { defaults } from '../src/bridge/generated/spec'
import { click, feature, load } from './helpers'

// A letter held down with the wheel, a drag or the arrows.
const field = (page: Page, id: string) => feature(page, 'inspector.develop.' + id).locator('input[type=number]')
const read = async (page: Page, id: string) => +(await field(page, id).inputValue())
const readout = (page: Page) => feature(page, 'edit.speed-edit')
const cells = (page: Page) => page.locator('[data-feature="contact.select"]')
async function middle(page: Page) {
  const box = (await page.locator('main').boundingBox())!
  const at = { x: box.x + box.width / 2, y: box.y + box.height / 2 }
  await page.mouse.move(at.x, at.y)
  return at
}
/** Two taps in one go, so that a busy machine cannot come between them. */
const tapTwice = (page: Page, key: string) =>
  page.evaluate((key) => {
    for (const type of ['keydown', 'keyup', 'keydown', 'keyup'])
      document.body.dispatchEvent(new KeyboardEvent(type, { key, code: 'Key' + key.toUpperCase(), bubbles: true, cancelable: true }))
  }, key)

test('arrows, wheel and drag change the value, and one hold is one undo step', async ({ page }) => {
  await load(page)
  const start = await read(page, 'exposure'), zoom = await feature(page, 'preview.status').textContent()
  const at = await middle(page)
  await page.keyboard.down('e')
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowUp')
  await page.keyboard.press('ArrowLeft')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.05, 2)
  await page.mouse.wheel(0, -200)
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.15, 2)
  // 80 points are ten steps, however many events they come in.
  await page.mouse.down()
  await page.mouse.move(at.x + 80, at.y, { steps: 37 })
  await page.mouse.up()
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.65, 2)
  await page.keyboard.down('Shift')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  await page.keyboard.up('Shift')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.6, 2)
  await expect(readout(page)).toContainText('曝光')
  await expect(readout(page).locator('output')).toHaveText((start + 0.6 > 0 ? '+' : '') + (start + 0.6).toFixed(2))
  await page.keyboard.up('e')
  await expect(readout(page)).toHaveCount(0)
  // Neither the photo nor the selection moved.
  expect(await feature(page, 'preview.status').textContent()).toBe(zoom)
  await page.keyboard.press('Control+z')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start, 2)
})

test('every selected photo keeps its distance to the others', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+a')
  const values = async () => {
    const all: number[] = []
    for (let i = 0; i < 3; i++) {
      await cells(page).nth(i).click()
      all.push(await read(page, 'tint'))
    }
    return all
  }
  const before = await values()
  await page.keyboard.press('Control+a')
  await page.keyboard.down('n')
  for (let i = 0; i < 3; i++) await page.keyboard.press('ArrowRight')
  await expect(readout(page).locator('small')).toBeVisible()
  await page.keyboard.up('n')
  expect(await values()).toEqual(before.map((x) => x + 6))
})

test('two taps and a double click while held go back to the default', async ({ page }) => {
  await load(page, '', 'paused')
  await field(page, 'exposure').fill('0.8')
  await field(page, 'exposure').press('Enter')
  await page.keyboard.press('e')
  await expect(field(page, 'exposure')).toHaveValue(/^0\.8/)
  // The single tap must not be the first half of the pair.
  await page.clock.runFor(400)
  await tapTwice(page, 'e')
  await page.clock.resume()
  await expect.poll(() => read(page, 'exposure')).toBe(defaults.exposure)
  await page.keyboard.press('Control+z')
  await expect.poll(() => read(page, 'exposure')).toBe(0.8)
  const at = await middle(page), style = page.locator('main [data-feature="preview.pan"] > div').first()
  const layer = await style.getAttribute('style')
  await page.keyboard.down('e')
  await page.mouse.dblclick(at.x, at.y)
  await page.keyboard.up('e')
  await expect.poll(() => read(page, 'exposure')).toBe(defaults.exposure)
  expect(await style.getAttribute('style'), 'the photo is not zoomed').toBe(layer)
})

test('a letter shared with a command still does it on a tap', async ({ page }) => {
  await load(page, '', 'paused')
  await page.keyboard.press('Control+/')
  const dialog = page.locator('dialog[open]')
  await expect(dialog.getByRole('heading', { name: '按键调整' })).toBeVisible()
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+,')
  const key = page.locator('[data-slot="speedEdit.contrast"]')
  if (!(await key.count())) await dialog.getByRole('tab', { name: /快捷键/ }).click()
  await expect(key).toHaveText('X')
  await key.click()
  await page.keyboard.press('e')
  await expect(dialog.getByRole('alert')).toContainText('曝光')
  await key.click()
  await page.keyboard.press('j')
  await expect(key).toHaveText('J')
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  const contrast = await read(page, 'contrast')
  const warning = page.locator('[data-feature="preview.clipping"]').first()
  await expect(warning).toBeHidden()
  await page.keyboard.press('j')
  await page.clock.resume()
  await expect(warning).toBeVisible()
  await page.keyboard.down('j')
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => read(page, 'contrast')).toBeCloseTo(contrast + 0.02, 3)
  await page.keyboard.up('j')
  await expect(readout(page)).toHaveCount(0)
  await expect(warning).toBeVisible()
})

test('stays out of text and tools, works with a Chinese input method and lets go with the window', async ({ page }) => {
  await load(page)
  const start = await read(page, 'exposure')
  await feature(page, 'workspace.search').click()
  await page.keyboard.type('e')
  await page.keyboard.press('ArrowLeft')
  await page.keyboard.press('Delete')
  await page.keyboard.press('Escape')
  await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur())
  await click(page, 'inspector.frame').catch(() => {})
  await page.keyboard.press('r')
  await page.keyboard.down('e')
  await page.keyboard.press('ArrowRight')
  await expect(readout(page)).toHaveCount(0)
  await page.keyboard.up('e')
  await page.keyboard.press('Escape')
  await click(page, 'inspector.develop')
  await expect.poll(() => read(page, 'exposure')).toBe(start)
  const send = (type: string, key: string, code: string) =>
    page.evaluate(([type, key, code]) => document.body.dispatchEvent(new KeyboardEvent(type, { key, code, bubbles: true, cancelable: true })), [type, key, code])
  await send('keydown', 'Process', 'KeyE')
  await send('keydown', 'ArrowRight', 'ArrowRight')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.05, 2)
  await page.evaluate(() => window.dispatchEvent(new Event('blur')))
  await expect(readout(page)).toHaveCount(0)
  // The tabs of the inspector have arrow keys of their own.
  await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur())
  const photo = await feature(page, 'preview.status').textContent()
  await page.keyboard.press('ArrowRight')
  await expect(feature(page, 'preview.status')).not.toHaveText(photo!)
})

for (const scheme of ['light', 'dark'] as const)
  test('@screenshots speed edit ' + scheme, async ({ page }) => {
    const folder = process.env.JNL_SHOTS ?? 'output/screenshots'
    mkdirSync(folder, { recursive: true })
    await load(page, 'theme=' + scheme)
    await page.keyboard.press('Control+a')
    await page.keyboard.down('e')
    for (let i = 0; i < 5; i++) await page.keyboard.press('ArrowRight')
    await expect(readout(page)).toBeVisible()
    await page.waitForTimeout(400)
    await page.screenshot({ path: `${folder}/speed-edit-${scheme}.png` })
    await page.keyboard.up('e')
    await page.keyboard.press('Control+/')
    await page.getByRole('heading', { name: '按键调整' }).scrollIntoViewIfNeeded()
    await page.waitForTimeout(400)
    await page.screenshot({ path: `${folder}/speed-edit-help-${scheme}.png` })
  })

test('a command with Ctrl ends the hold, and the message about skipped photos stays readable', async ({ page }) => {
  await load(page, '', 'paused')
  const start = await read(page, 'exposure')
  await middle(page)
  await page.keyboard.down('e')
  await page.keyboard.press('ArrowRight')
  await page.clock.runFor(16)
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start + 0.05, 2)
  await page.keyboard.press('Control+z')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start, 2)
  await expect(readout(page)).toHaveCount(0)
  await page.mouse.wheel(0, -200)
  await page.keyboard.up('e')
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start, 2)

  // The whole roll holds photos that are still negatives.
  await cells(page).first().focus()
  await page.keyboard.press('Control+a')
  await page.keyboard.down('e')
  await page.keyboard.press('ArrowRight')
  await page.clock.runFor(16) // Flush this frame's edit without expiring the message.
  const message = page.locator('main [role=status].acrylic')
  await expect(message).toBeVisible()
  await expect.poll(async () => {
    const value = (await readout(page).boundingBox())!
    return value.y + value.height <= (await message.boundingBox())!.y
  }).toBe(true)
  await page.keyboard.up('e')
})
