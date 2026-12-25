import AxeBuilder from '@axe-core/playwright'
import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, submenu } from './helpers'

const stage = (page: Page) => page.getByRole('group', { name: '试条' })
const cell = (page: Page, index: number) => stage(page).locator('button[tabindex]').nth(index)
const value = (page: Page, id: string) => feature(page, 'inspector.develop.' + id).locator('input[type=number]')
const read = async (page: Page, id: string) => +(await value(page, id).inputValue())
const ready = (page: Page) => expect(stage(page).locator('button[data-ready]')).toHaveCount(9)

test('a picked cell moves to the middle and only the finished strip changes the photo', async ({ page }) => {
  await load(page)
  const start = await read(page, 'temperature'), tint = await read(page, 'tint')
  await page.keyboard.press('t')
  await expect(stage(page)).toBeVisible()
  await ready(page)
  const { violations } = await new AxeBuilder({ page }).analyze()
  expect(violations.map((v) => [v.id, v.nodes.map((n) => n.target)])).toEqual([])
  // Every cell shows another picture.
  const pictures = await stage(page).locator('canvas').evaluateAll((all) =>
    all.map((c) => (c as HTMLCanvasElement).toDataURL()))
  expect(new Set(pictures).size).toBe(9)
  await cell(page, 5).click()
  await expect(cell(page, 4)).toHaveAccessibleName(new RegExp(' [+−]?' + Math.abs(start + 250) + ','))
  await expect(value(page, 'temperature')).toBeDisabled()
  expect(await read(page, 'temperature')).toBe(start)
  await cell(page, 7).click()
  await ready(page)
  await stage(page).getByRole('button', { name: '完成' }).click()
  await expect(stage(page)).toHaveCount(0)
  await expect.poll(() => read(page, 'temperature')).toBe(start + 250)
  await expect.poll(() => read(page, 'tint')).toBe(tint + 8)
  await page.keyboard.press('Control+z')
  await expect.poll(() => read(page, 'temperature')).toBe(start)
  expect(await read(page, 'tint')).toBe(tint)
})

test('warmer to the right is warmer in the picture, for the slider and the strip', async ({ page }) => {
  await load(page)
  const warmth = (canvas: ReturnType<Page['locator']>) => canvas.evaluate((c: HTMLCanvasElement) => {
    const copy = document.createElement('canvas')
    copy.width = c.width
    copy.height = c.height
    const context = copy.getContext('2d')!
    context.drawImage(c, 0, 0)
    const { data } = context.getImageData(c.width / 4, c.height / 4, c.width / 2, c.height / 2)
    let red = 0, blue = 0
    for (let i = 0; i < data.length; i += 4) (red += data[i]), (blue += data[i + 2])
    return red / blue
  })
  await page.keyboard.press('t')
  await ready(page)
  const row = await Promise.all([3, 4, 5].map((i) => warmth(cell(page, i).locator('canvas').first())))
  expect(row[0]).toBeLessThan(row[1])
  expect(row[1]).toBeLessThan(row[2])
})

test('the strip works from the keyboard and Escape restores everything', async ({ page }) => {
  await load(page)
  const start = await read(page, 'exposure')
  await page.keyboard.press('t')
  await stage(page).getByRole('radio', { name: '明暗' }).click()
  await stage(page).getByRole('radio', { name: '大' }).click()
  await expect(cell(page, 4)).toBeFocused()
  await page.keyboard.press('ArrowRight')
  await expect(cell(page, 5)).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(cell(page, 4)).toBeFocused()
  await expect(cell(page, 4)).toHaveAccessibleName(new RegExp('\\+' + (start + 0.5).toFixed(2)))
  // Nothing behind the strip hears a key.
  await page.keyboard.press('r')
  await page.keyboard.press('5')
  await expect(stage(page)).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(stage(page)).toHaveCount(0)
  expect(await read(page, 'exposure')).toBe(start)
  // It opens as it was left; Return on the middle one finishes.
  await page.keyboard.press('t')
  await expect(stage(page).getByRole('radio', { name: '明暗' })).toHaveAttribute('aria-checked', 'true')
  await page.keyboard.press('ArrowLeft')
  await page.keyboard.press('Enter')
  await expect(cell(page, 4)).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(stage(page)).toHaveCount(0)
  await expect.poll(() => read(page, 'exposure')).toBeCloseTo(start - 0.5, 2)
})

test('other commands put the strip away, and undo only takes back its picks', async ({ page }) => {
  await load(page)
  const start = await read(page, 'temperature')
  await page.locator('nav button').nth(5).click()
  await submenu(page, 'fineTune').click()
  await page.getByRole('menuitemcheckbox', { name: /试条/ }).or(page.getByRole('menuitem', { name: /试条/ })).click()
  await cell(page, 3).click()
  await page.keyboard.press('Control+z')
  await expect(stage(page)).toHaveCount(0)
  expect(await read(page, 'temperature')).toBe(start)
  await page.keyboard.press('t')
  await cell(page, 3).click()
  await page.locator('[data-feature="contact.select"]').nth(2).click()
  await expect(stage(page)).toHaveCount(0)
})

test('a black-and-white photo only offers light', async ({ page }) => {
  await load(page)
  await click(page, 'inspector.color')
  await click(page, 'inspector.color.mono')
  await page.keyboard.press('t')
  await expect(stage(page).getByRole('radio', { name: '颜色' })).toBeDisabled()
  await expect(stage(page).getByRole('radio', { name: '明暗' })).toHaveAttribute('aria-checked', 'true')
})
