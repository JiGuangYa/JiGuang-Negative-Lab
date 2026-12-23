import { test, expect, type Page } from '@playwright/test'
import { click, feature, load, tab } from './helpers'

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

test('black and white filters, toning and paper change the picture and undo step by step', async ({ page }) => {
  await load(page)
  const colour = () =>
    page.locator('main canvas').first().evaluate((el) => {
      const c = el as HTMLCanvasElement,
        data = c.getContext('2d')!.getImageData(c.width >> 1, c.height >> 1, 40, 40).data
      let spread = 0
      for (let i = 0; i < data.length; i += 4)
        spread = Math.max(spread, Math.max(data[i], data[i + 1], data[i + 2]) - Math.min(data[i], data[i + 1], data[i + 2]))
      return spread
    })
  await tab(page, 'color')
  await expect.poll(colour).toBeGreaterThan(8)
  await expect(feature(page, 'inspector.color.filter')).toHaveCount(0)
  await feature(page, 'inspector.color.mono').click()
  await expect.poll(colour).toBeLessThanOrEqual(1)
  await expect(feature(page, 'inspector.color.filter-strength')).toHaveCount(0)
  await feature(page, 'inspector.color.filter').selectOption('red')
  const strength = feature(page, 'inspector.color.filter-strength').locator('input[type=number]')
  await strength.fill('0.5')
  await strength.press('Enter')
  await expect(strength).toHaveValue(/0\.5/)
  await expect.poll(colour).toBeLessThanOrEqual(1)
  await feature(page, 'inspector.color.toning').selectOption('sepia')
  await expect.poll(colour).toBeGreaterThan(8)
  const paper = feature(page, 'inspector.color.paper').locator('input[type=number]')
  await paper.fill('-0.4')
  await paper.press('Enter')
  await page.keyboard.press('Control+z')
  await expect(paper).toHaveValue(/^0(\.0+)?$/)
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'inspector.color.toning')).toHaveValue('none')
  await expect(feature(page, 'inspector.color.toning-strength')).toHaveCount(0)
  await feature(page, 'inspector.color.mono').click()
  await expect.poll(colour).toBeGreaterThan(8)
})

test('the export sheet previews a gallery margin and queues it', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+Shift+e')
  const canvas = feature(page, 'export.frame.preview').locator('canvas'),
    ratio = () => canvas.evaluate((el: HTMLCanvasElement) => el.width / el.height),
    corner = () =>
      canvas.evaluate((el: HTMLCanvasElement) => [...el.getContext('2d')!.getImageData(1, 1, 1, 1).data].join())
  await expect(canvas).toHaveCount(0)
  await feature(page, 'export.frame').click()
  await expect.poll(corner).toBe('255,255,255,255')
  await feature(page, 'export.frame.shape').selectOption('square')
  await expect.poll(ratio).toBe(1)
  await feature(page, 'export.frame.shape').selectOption('portrait')
  await expect.poll(ratio).toBeCloseTo(0.8, 2)
  await feature(page, 'export.frame.matte').getByRole('radio').last().click()
  await expect.poll(corner).toBe('28,28,30,255')
  const margin = feature(page, 'export.frame.margin').locator('input[type=number]')
  await margin.fill('0.2')
  await margin.press('Tab')
  await feature(page, 'frameCaption.camera').click()
  await expect(feature(page, 'export.summary')).toContainText('4:5')
  await feature(page, 'export.frame').click()
  await expect(canvas).toHaveCount(0)
  await feature(page, 'export.frame').click()
  await expect(margin).toHaveValue(/0\.2/)
  await click(page, 'export.enqueue')
  await expect(feature(page, 'queue.show')).toBeVisible()
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+Shift+e')
  await expect(feature(page, 'export.frame.shape')).toHaveValue('portrait')
})

test('a contact sheet follows its settings, prints and shows the file', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+p')
  const panel = feature(page, 'print.sheet'),
    canvas = feature(page, 'print.preview').locator('canvas'),
    size = () => canvas.evaluate((el: HTMLCanvasElement) => el.width / el.height),
    corner = () =>
      canvas.evaluate((el: HTMLCanvasElement) => [...el.getContext('2d')!.getImageData(2, 2, 1, 1).data].join())
  await expect.poll(corner).toBe('15,15,16,255')
  await expect.poll(size).toBeCloseTo(210 / 297, 2)
  await feature(page, 'print.size').selectOption('eightByTen')
  await expect.poll(size).toBeCloseTo(0.8, 2)
  await feature(page, 'print.paper').getByRole('radio').last().click()
  await expect.poll(corner).toBe('255,255,255,255')
  // 24 photos on 120 film, twelve to a page.
  const pages = feature(page, 'print.page')
  await expect(pages).toContainText('1 / 1')
  await feature(page, 'print.layout').selectOption('medium')
  await expect(pages).toContainText('1 / 2')
  await pages.getByRole('button').last().click()
  await expect(pages).toContainText('2 / 2')
  await feature(page, 'print.film').click()
  await feature(page, 'contactText.filename').click()
  await feature(page, 'print.format').selectOption('jpeg')
  await feature(page, 'print.resolution').selectOption('600')
  await click(page, 'print.save')
  await expect(feature(page, 'print.layout')).toBeDisabled()
  await click(page, 'print.cancel')
  await expect(feature(page, 'print.save')).toBeVisible()
  await click(page, 'print.save')
  await expect(feature(page, 'print.reveal')).toBeVisible()
  await expect(panel).toContainText('.jpg')
  await page.keyboard.press('Escape')
  await expect(panel).toHaveCount(0)
  // The settings and a single roll from its menu.
  await feature(page, 'library.roll').click({ button: 'right' })
  await click(page, 'library.contact-sheet')
  await expect(feature(page, 'print.layout')).toHaveValue('medium')
  await expect(feature(page, 'print.format')).toHaveValue('jpeg')
})
