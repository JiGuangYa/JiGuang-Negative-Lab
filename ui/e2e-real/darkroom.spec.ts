import { expect, test, type Locator, type Page } from '@playwright/test'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { convert, negative, run, sandbox } from './host'
import { click, feature, tab } from '../e2e/helpers'

/** A roll of one scene. Gains change the density of single frames, not of the film base. */
function roll(root: string, gains: number[]) {
  const first = negative(root, 900, 600),
    scan = readFileSync(first)
  return gains.map((gain, n) => {
    const image = Buffer.from(scan)
    for (let i = 54; i < image.length; i += 3)
      if (image[i] !== 100) for (let c = 0; c < 3; ++c) image[i + c] *= gain
    const file = join(root, String(n + 1).padStart(2, '0') + '-negative.bmp')
    writeFileSync(file, image)
    return file
  })
}
const library = (root: string) => JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))[0]
const number = (page: Page, id: string) => feature(page, id).locator('input[type=number]')
const status = (page: Page) => feature(page, 'preview.status')
async function set(input: Locator, value: string) {
  await input.fill(value)
  await input.press('Enter')
  await input.blur()
}
const painted = (canvas: Locator) =>
  canvas.evaluate((el: HTMLCanvasElement) => {
    const { data } = el.getContext('2d')!.getImageData(0, 0, el.width, el.height)
    return new Set(data.filter((_, i) => i % 4 === 0)).size
  })
/** The width and height of a baseline or progressive JPEG. */
function jpegSize(file: string) {
  const data = readFileSync(file)
  for (let i = 2; i < data.length; i += 2 + data.readUInt16BE(i + 2))
    if ([0xc0, 0xc1, 0xc2].includes(data[i + 1])) return [data.readUInt16BE(i + 7), data.readUInt16BE(i + 5)]
  throw Error('No JPEG frame')
}

test('clipping, comparisons, snapshots and virtual copies of a real negative', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1, 0.9])], async (page) => {
    await convert(page)
    const exposure = number(page, 'inspector.develop.exposure')
    await page.keyboard.press('j')
    await expect(feature(page, 'preview.clipping')).toBeVisible()
    await set(exposure, '2')
    await expect(feature(page, 'inspector.clipping').getByRole('button').last()).toHaveAttribute('data-clipped', 'true')
    await expect
      .poll(() =>
        feature(page, 'preview.clipping').locator('canvas').evaluate((el: HTMLCanvasElement) =>
          el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data.some((v, i) => i % 4 === 3 && v > 0)),
      )
      .toBe(true)
    await page.keyboard.press('j')
    await set(exposure, '0.5')

    await click(page, 'snapshot.save')
    await page.getByRole('dialog').getByRole('textbox').fill('Proof')
    await page.keyboard.press('Enter')
    const row = feature(page, 'snapshot.list').locator('.row')
    await expect(row).toHaveAttribute('data-active', 'true')
    await set(exposure, '1.5')
    await expect(row).toHaveAttribute('data-active', 'false')
    await click(page, 'snapshot.compare')
    const pixel = (side: string) =>
      page.locator('[data-compare="' + side + '"]').evaluate((el: HTMLCanvasElement) =>
        [...el.getContext('2d')!.getImageData(el.width >> 1, el.height >> 1, 1, 1).data].join())
    await expect(feature(page, 'compare.divider')).toBeVisible()
    await expect(feature(page, 'compare.reference')).toHaveValue(/^snapshot:/)
    await expect.poll(async () => (await pixel('reference')).endsWith(',255') && (await pixel('current')).endsWith(',255')).toBe(true)
    await expect.poll(async () => (await pixel('reference')) !== (await pixel('current'))).toBe(true)
    await feature(page, 'compare.layout').selectOption('flip')
    await expect(feature(page, 'compare.swap')).toBeVisible()
    await click(page, 'compare.end')
    await click(page, 'snapshot.apply')
    await expect(exposure).toHaveValue(/^0\.50?$/)
    await feature(page, 'snapshot.list').getByRole('button').last().click()
    for (const id of ['snapshot.update', 'snapshot.rename', 'snapshot.delete']) await expect(feature(page, id)).toBeVisible()
    await page.keyboard.press('Escape')

    // Two photos side by side, zoomed together.
    await click(page, 'compare.side')
    await expect(page.locator('[data-feature="compare.pan"]')).toHaveCount(2)
    await expect(feature(page, 'compare.link')).toBeVisible()
    const photo = feature(page, 'compare.reference').locator('option[value^="photo:"]').first()
    await feature(page, 'compare.reference').selectOption((await photo.getAttribute('value'))!)
    await expect.poll(async () => (await pixel('reference')) !== (await pixel('current'))).toBe(true)
    await page.keyboard.press('Escape')
    await expect(feature(page, 'compare.stage')).toHaveCount(0)

    await click(page, 'version.create')
    await expect(feature(page, 'version.list').locator('.row')).toHaveCount(2)
    await expect(feature(page, 'version.badge')).toBeVisible()
    await tab(page, 'color')
    await click(page, 'inspector.color.mono')
    await feature(page, 'inspector.color.filter').selectOption('red')
    await expect(feature(page, 'inspector.color.filter-strength')).toBeVisible()
    await feature(page, 'inspector.color.toning').selectOption('selenium')
    await set(number(page, 'inspector.color.toning-strength'), '0.8')
    await set(number(page, 'inspector.color.paper'), '-0.3')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    // Three quick edits of one structure keep each other.
    await expect(number(page, 'inspector.color.toning-strength')).toHaveValue(/^0\.80?$/)
    await page.keyboard.press('Control+Shift+c')
    await expect(page.getByText(/Copied|已拷贝/)).toBeVisible()
    await page.keyboard.press('Control+Alt+Shift+v')
    await expect(feature(page, 'paste.mono')).toBeVisible()
    await page.keyboard.press('Escape')
    await tab(page, 'develop')
    await expect(feature(page, 'version.compare')).toBeVisible()
    await feature(page, 'version.select').click()
  })
  const { assets } = library(root)
  expect(assets).toHaveLength(3)
  expect(assets[0].snapshots.map((s: { name: string }) => s.name)).toEqual(['Proof'])
  expect(assets[0].adjustments.exposure).toBeCloseTo(0.5)
  const copy = assets.find((a: { id: string; url: string }) => a.id !== assets[0].id && a.url === assets[0].url)
  expect(JSON.stringify(copy.adjustments)).toContain('selenium')
  expect(JSON.stringify(assets[0].adjustments)).not.toContain('selenium')
})

test('gallery margins, contact sheets and recipe cards are real files', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1, 0.8, 0.9])], async (page) => {
    await convert(page)
    await set(number(page, 'inspector.develop.exposure'), '0.75')
    await feature(page, 'inspector.develop.stock').selectOption({ index: 1 })
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    await click(page, 'export.frame')
    const preview = feature(page, 'export.frame.preview').locator('canvas')
    await feature(page, 'export.frame.shape').selectOption('square')
    await expect.poll(() => preview.evaluate((el: HTMLCanvasElement) => el.width / el.height)).toBe(1)
    await expect(feature(page, 'export.frame.matte')).toBeVisible()
    await expect(feature(page, 'export.frame.margin')).toBeVisible()
    await expect(feature(page, 'export.frame.caption')).toBeVisible()
    await click(page, 'export.enqueue')
    await expect(feature(page, 'queue.reveal')).toBeVisible({ timeout: 30000 })
    await page.keyboard.press('Escape')

    await page.keyboard.press('Control+p')
    await expect.poll(() => painted(feature(page, 'print.preview').locator('canvas'))).toBeGreaterThan(8)
    for (const id of ['page', 'layout', 'size', 'paper', 'film', 'texts', 'format', 'resolution'])
      await expect(feature(page, 'print.' + id)).toBeVisible()
    await click(page, 'print.save')
    await expect(feature(page, 'print.reveal')).toBeVisible({ timeout: 60000 })
    await page.keyboard.press('Escape')
    await feature(page, 'library.roll').click({ button: 'right' })
    await expect(feature(page, 'library.contact-sheet')).toBeVisible()
    await page.keyboard.press('Escape')

    await click(page, 'recipe.share')
    await expect.poll(() => painted(feature(page, 'recipe.card').locator('canvas'))).toBeGreaterThan(8)
    await feature(page, 'recipe.name').fill('Morning')
    for (const id of ['note', 'film', 'values', 'copy']) await expect(feature(page, 'recipe.' + id)).toBeVisible()
    await click(page, 'recipe.save')
    await expect(feature(page, 'recipe.reveal')).toBeVisible()
    await page.keyboard.press('Escape')

    // The card that was saved is read back on another photo.
    await page.keyboard.press('ArrowRight')
    await expect(status(page)).toContainText('02-negative')
    await click(page, 'recipe.open')
    await expect(feature(page, 'recipe.link')).toBeVisible()
    await click(page, 'recipe.file')
    await expect(page.getByRole('dialog')).toContainText('Morning')
    await expect.poll(() => painted(feature(page, 'recipe.preview').locator('canvas').last())).toBeGreaterThan(8)
    await click(page, 'recipe.preset')
    await click(page, 'recipe.apply')
    await expect(page.getByRole('dialog')).toHaveCount(0)
    await expect(number(page, 'inspector.develop.exposure')).toHaveValue(/^0\.75/)
  })
  const [width, height] = jpegSize(join(root, 'exports', readdirSync(join(root, 'exports')).find((f) => f.endsWith('.jpg'))!))
  expect(width).toBe(height)
  const sheet = readFileSync(join(root, 'sheet.pdf'))
  expect(sheet.subarray(0, 5).toString()).toBe('%PDF-')
  expect(sheet.subarray(-8).toString()).toContain('%%EOF')
  expect(jpegSize(join(root, 'recipe.jpg'))[0]).toBeGreaterThan(600)
  expect(library(root).assets[1].adjustments.exposure).toBeCloseTo(0.75)
  expect(readFileSync(join(root, 'presets.json'), 'utf8')).toContain('Morning')
})

test('exposure notes are read, filled, written to a table and exported', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1, 0.8, 0.9])], async (page) => {
    await convert(page)
    await tab(page, 'info')
    const iso = feature(page, 'inspector.info.roll-archive').locator('[name=ratedISO]')
    await iso.fill('400')
    await iso.press('Enter')
    const note = (field: string) => feature(page, 'record.photo').locator(`[name="record.${field}"]`)
    for (const [field, text] of Object.entries({ aperture: '8', shutter: '250', place: 'Kyoto' })) {
      await note(field).fill(text)
      await note(field).press('Enter')
    }
    await expect(note('shutter')).toHaveValue('1/250')
    await expect(feature(page, 'record.ev')).toHaveText('EV 12')

    await click(page, 'record.open')
    const cell = (row: number, field: string) => page.locator('[role=row]').nth(row).locator(`[name="record.${field}"]`)
    await feature(page, 'record.numbering').locator('input[type=number]').fill('24')
    await expect(cell(3, 'number')).toHaveValue('26')
    await cell(1, 'date').fill('2026/10/3')
    await page.keyboard.press('Control+d')
    await expect(cell(3, 'date')).toHaveValue('2026-10-03')
    await cell(1, 'aperture').click()
    await click(page, 'record.fill')
    await expect(cell(3, 'aperture')).toHaveValue('f/8')
    await click(page, 'record.export')
    await expect(feature(page, 'record.notice')).toContainText('log.csv')
    const table = readFileSync(join(root, 'log.csv'), 'utf8')
    expect(table.split('\r\n')[2]).toContain('25,2026-10-03,f/8')

    // Another table changes only what it knows.
    writeFileSync(join(root, 'log.csv'), 'Frame;Shutter speed;Notes\n26;2";tripod\n99;1/8;lost\n')
    await click(page, 'record.import')
    await expect(cell(3, 'shutter')).toHaveValue('2 s')
    await expect(cell(3, 'note')).toHaveValue('tripod')
    await expect(cell(3, 'aperture')).toHaveValue('f/8')
    await page.keyboard.press('Escape')
    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.records')
    await expect(feature(page, 'record.table')).toBeVisible()
    await page.keyboard.press('Escape')

    await page.keyboard.press('Control+Shift+e')
    await feature(page, 'export.template').fill('{frame}-{shot}')
    await click(page, 'export.enqueue')
    await expect.poll(() => readdirSync(join(root, 'exports')).filter((f) => /\.(tif|jpg)$/.test(f))).toHaveLength(1)
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
  })
  const [name] = readdirSync(join(root, 'exports')).filter((f) => /\.(tif|jpg)$/.test(f))
  expect(name).toMatch(/^24-20261003/)
  const file = readFileSync(join(root, 'exports', name)).toString('latin1')
  expect(file).toContain('photoshop:DateCreated="2026-10-03"')
  expect(file).toContain('Iptc4xmpCore:Location="Kyoto"')
  expect(library(root).assets.map((a: { record: { number: string } }) => a.record.number)).toEqual(['24', '25', '26'])
})

test('the frame that differs from its roll is found, marked and played in the lightbox', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1, 1, 1, 0.35, 1, 1])], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+k')
    await expect(page.locator('[data-feature="consistency.frame"]')).toHaveCount(6)
    await expect(feature(page, 'consistency.summary')).toContainText('1', { timeout: 30000 })
    await click(page, 'consistency.issue')
    await expect(status(page)).toContainText('04-negative')
    await click(page, 'consistency.table')
    await expect(page.locator('section tbody tr')).toHaveCount(6)
    await click(page, 'consistency.outliers')
    await click(page, 'consistency.close')
    await feature(page, 'library.roll').click({ button: 'right' })
    await expect(feature(page, 'library.consistency')).toBeVisible()
    await page.keyboard.press('Escape')

    await click(page, 'lightbox.open')
    const photo = feature(page, 'lightbox.photo'),
      page_ = page.locator('canvas[data-lightbox]:visible').first()
    await expect(photo).toBeVisible()
    await expect.poll(() => painted(page_)).toBeGreaterThan(8)
    await page.keyboard.press('Home')
    await expect(photo).toHaveAttribute('aria-label', /^01-negative/)
    await page.mouse.move(500, 300)
    await click(page, 'lightbox.options')
    for (const id of ['interval', 'loop', 'advance', 'zoom']) await expect(feature(page, 'lightbox.' + id)).toBeVisible()
    const advance = feature(page, 'lightbox.advance').locator('input')
    if (!(await advance.isChecked())) await feature(page, 'lightbox.advance').click()
    await feature(page, 'lightbox.interval').selectOption('2')
    await page.keyboard.press('Escape')
    await page.keyboard.press('5')
    await expect(feature(page, 'lightbox.marked')).toContainText('01-negative')
    await expect(photo).toHaveAttribute('aria-label', /^02-negative/)
    const box = (await photo.boundingBox())!
    await page.mouse.move(box.width * 0.45, box.height * 0.5)
    await page.mouse.down()
    const loupe = feature(page, 'lightbox.loupe').locator('canvas')
    await expect.poll(() => painted(loupe)).toBeGreaterThan(8)
    await page.mouse.up()
    await expect(loupe).toHaveCount(0)
    for (const id of ['previous', 'next', 'mark', 'backdrop', 'details']) await expect(feature(page, 'lightbox.' + id)).toBeVisible()
    await click(page, 'lightbox.play')
    await expect(photo).toHaveAttribute('aria-label', /^03-negative/)
    await page.mouse.move(520, 320)
    await click(page, 'lightbox.play')
    await click(page, 'lightbox.close')
    await expect(photo).toHaveCount(0)
  })
  expect(library(root).assets.map((a: { rating: number }) => a.rating)).toEqual([5, 0, 0, 0, 0, 0])
})
