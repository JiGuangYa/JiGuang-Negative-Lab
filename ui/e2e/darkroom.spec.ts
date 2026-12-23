import { test, expect, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

test('J toggles the clipping warning and the histogram reports the share', async ({ page }) => {
  await load(page)
  const overlay = page.locator('[data-feature="preview.clipping"]').first()
  await expect(overlay).toBeHidden()
  await page.keyboard.press('j')
  await expect(overlay).toBeVisible()
  const painted = () =>
    overlay.locator('canvas').evaluate((el: HTMLCanvasElement) => {
      const data = el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data
      return data.some((v, i) => i % 4 === 3 && v > 0)
    })
  const slider = feature(page, 'inspector.develop.exposure').locator('input[type=number]')
  await slider.fill('2')
  await slider.press('Enter')
  await expect.poll(painted).toBe(true)
  const share = feature(page, 'inspector.clipping').getByRole('button').last()
  await expect(share).toHaveAttribute('data-clipped', 'true')
  await share.click()
  await expect(overlay).toBeHidden()
})

const pixel = (page: Page, side: string) =>
  page.locator('[data-compare="' + side + '"]').evaluate((el: HTMLCanvasElement) => {
    const color = el.getContext('2d')!.getImageData(el.width >> 1, el.height >> 1, 1, 1).data
    return color[3] ? color.join() : ''
  })

test('named snapshots save, compare, restore, rename, update and delete', async ({ page }) => {
  await load(page)
  const list = feature(page, 'snapshot.list'),
    exposure = feature(page, 'inspector.develop.exposure').locator('input[type=number]')
  await click(page, 'snapshot.save')
  await page.getByRole('dialog').locator('input').fill('色卡校准后')
  await page.keyboard.press('Enter')
  await expect(list.locator('.row')).toHaveAttribute('data-active', 'true')
  const before = await exposure.inputValue()
  await exposure.fill('1.5')
  await exposure.press('Enter')
  await expect(list.locator('.row')).toHaveAttribute('data-active', 'false')
  await click(page, 'snapshot.compare')
  await expect(feature(page, 'compare.stage')).toHaveAttribute('data-layout', 'wipe')
  await expect(feature(page, 'compare.reference')).toHaveValue(/^snapshot:/)
  await expect.poll(() => pixel(page, 'reference')).not.toBe('')
  await expect.poll(async () => (await pixel(page, 'reference')) !== (await pixel(page, 'current'))).toBe(true)
  await page.keyboard.press('Escape')
  await expect(feature(page, 'compare.stage')).toHaveCount(0)
  await click(page, 'snapshot.apply')
  await expect(exposure).toHaveValue(before)
  await page.keyboard.press('Control+z')
  await expect(exposure).toHaveValue(/1\.5/)
  const more = list.getByRole('button').last()
  await more.click()
  await click(page, 'snapshot.update')
  await expect(list.locator('.row')).toHaveAttribute('data-active', 'true')
  await more.click()
  await click(page, 'snapshot.rename')
  await page.getByRole('dialog').locator('input').fill('终版')
  await page.keyboard.press('Enter')
  await expect(list).toContainText('终版')
  await more.click()
  await click(page, 'snapshot.delete')
  await expect(list.locator('.row')).toHaveCount(0)
})

test('compares by wipe, side by side and A/B with linked zoom', async ({ page }) => {
  await load(page)
  await page.keyboard.press('y')
  const stage = feature(page, 'compare.stage'),
    divider = feature(page, 'compare.divider')
  await expect(stage).toHaveAttribute('data-layout', 'wipe')
  await expect.poll(() => pixel(page, 'reference')).not.toBe('')
  await expect.poll(() => pixel(page, 'current')).not.toBe('')
  expect(await pixel(page, 'reference')).not.toBe(await pixel(page, 'current'))
  const box = (await divider.boundingBox())!
  await page.mouse.move(box.x + box.width / 2, box.y + 60)
  await page.mouse.down()
  await page.mouse.move(box.x - 120, box.y + 60, { steps: 4 })
  await page.mouse.up()
  expect(Number(await divider.getAttribute('aria-valuenow'))).toBeLessThan(45)
  await divider.press('ArrowRight')
  await feature(page, 'compare.layout').selectOption('flip')
  const visible = () => stage.locator('[data-hidden="false"] [data-compare]').getAttribute('data-compare')
  expect(await visible()).toBe('current')
  await click(page, 'compare.swap')
  expect(await visible()).toBe('reference')
  await page.keyboard.press('c')
  await expect(stage).toHaveAttribute('data-layout', 'sideBySide')
  await expect(page.locator('[data-feature="compare.pan"]')).toHaveCount(2)
  const scale = (side: string) =>
    page.locator('[data-compare="' + side + '"]').evaluate((el) => el.getBoundingClientRect().width / el.parentElement!.offsetWidth)
  const wheel = async (n: number) => {
    const pane = (await page.locator('[data-side="current"]').boundingBox())!
    await page.mouse.move(pane.x + pane.width / 2, pane.y + pane.height / 2)
    await page.mouse.wheel(0, n)
  }
  await wheel(-300)
  await expect.poll(() => scale('current')).toBeGreaterThan(1.5)
  expect(await scale('reference')).toBeCloseTo(await scale('current'), 2)
  await click(page, 'compare.link')
  await wheel(-200)
  await expect.poll(async () => (await scale('current')) - (await scale('reference'))).toBeGreaterThan(0.3)
  await click(page, 'compare.link')
  await expect.poll(async () => (await scale('current')) - (await scale('reference'))).toBeLessThan(0.01)
  const photos = feature(page, 'compare.reference').locator('option[value^="photo:"]')
  await feature(page, 'compare.reference').selectOption((await photos.first().getAttribute('value'))!)
  await expect(feature(page, 'compare.layout').locator('option')).toHaveCount(2)
  const chosen = await page.locator('[data-feature="contact.select"][data-focus="true"]').getAttribute('aria-label')
  const other = (await page.locator('[data-side="reference"]').boundingBox())!
  await page.mouse.click(other.x + other.width / 2, other.y + other.height / 2)
  await expect
    .poll(() => page.locator('[data-feature="contact.select"][data-focus="true"]').getAttribute('aria-label'))
    .not.toBe(chosen)
  await click(page, 'compare.end')
  await expect(stage).toHaveCount(0)
})

test('virtual copies share the frame, develop on their own and compare as versions', async ({ page }) => {
  await load(page)
  const versions = feature(page, 'version.list').locator('.row'),
    exposure = feature(page, 'inspector.develop.exposure').locator('input[type=number]'),
    cells = page.locator('[data-feature="contact.select"]')
  const before = await exposure.inputValue(),
    name = await cells.first().getAttribute('aria-label')
  await page.keyboard.press("Control+'")
  await expect(versions).toHaveCount(2)
  await expect(cells.nth(1)).toHaveAttribute('data-focus', 'true')
  expect(await cells.nth(1).getAttribute('aria-label')).toBe(name!.replace('.', '-副本1.'))
  await expect(cells.nth(1).locator('[data-feature="version.badge"]')).toHaveText('1')
  await exposure.fill('1.5')
  await exposure.press('Enter')
  await page.keyboard.press('Control+]')
  const portrait = () => versions.locator('canvas').evaluateAll((all) =>
    all.every((el) => (el as HTMLCanvasElement).height > (el as HTMLCanvasElement).width))
  await expect.poll(portrait).toBe(true)
  await versions.first().getByRole('button').first().click()
  await expect(exposure).toHaveValue(before)
  await expect.poll(portrait).toBe(true)
  await versions.last().locator('[data-feature="version.compare"]').click()
  await expect(feature(page, 'compare.stage')).toHaveAttribute('data-layout', 'wipe')
  await expect(feature(page, 'compare.reference')).toHaveValue(/^photo:/)
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+z')
  await page.keyboard.press('Control+z')
  await page.keyboard.press('Control+z')
  await expect(versions).toHaveCount(0)
})
