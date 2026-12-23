import { chromium, expect, test, type Locator, type Page } from '@playwright/test'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { convert, negative, run, sandbox } from './host'
import { click, feature, preview, tab } from '../e2e/helpers'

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
    // A drag on the curve and a style change what the renderer shows.
    const points = feature(page, 'inspector.curve.point').locator('button')
    await feature(page, 'inspector.curve').scrollIntoViewIfNeeded()
    await feature(page, 'inspector.curve.channel').getByRole('radio').nth(3).click()
    const plot = (await feature(page, 'inspector.curve.point').boundingBox())!
    await page.mouse.move(plot.x + plot.width / 2, plot.y + plot.height / 2)
    await page.mouse.down()
    await page.mouse.move(plot.x + plot.width / 2, plot.y + plot.height * 0.3, { steps: 6 })
    await page.mouse.up()
    await expect(points).toHaveCount(3)
    await expect(feature(page, 'inspector.curve.value')).toContainText(/12[78] → .*179/)
    await click(page, 'inspector.curve.reset')
    await expect(points).toHaveCount(2)
    await click(page, 'inspector.curve.style')
    await page.getByRole('button', { name: 'Faded print' }).click()
    await expect(points).toHaveCount(4)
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
    await expect(feature(page, 'paste.curve')).toBeVisible()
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
  expect(copy.adjustments.toneCurve.master[0]).toEqual({ x: 0, y: 0.075 })
  expect(JSON.stringify(assets[0].adjustments)).not.toContain('selenium')
})

test('the densitometer reads the negative, not the exposure slider', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1])], async (page) => {
    await convert(page)
    await click(page, 'preview.densitometer')
    const panel = feature(page, 'inspector.densitometer'),
      spots = feature(page, 'preview.densitometer.spot')
    await expect(panel).toBeVisible()
    const picture = (await preview(page).boundingBox())!
    await page.mouse.move(picture.x + picture.width * 0.4, picture.y + picture.height * 0.4)
    await expect(panel.locator('tbody tr').first().locator('td').nth(6)).toHaveText(/^-?\d\.\d\d$/)
    await page.mouse.down()
    await page.mouse.up()
    await expect(spots).toHaveCount(1)
    const cells = panel.locator('tbody tr').nth(1).locator('td')
    await expect(cells.nth(6)).toHaveText(/^-?\d\.\d\d$/)
    const [tone, density] = [await cells.nth(3).innerText(), await cells.nth(6).innerText()]
    await set(number(page, 'inspector.develop.exposure'), '1')
    await expect(cells.nth(3)).not.toHaveText(tone)
    await expect(cells.nth(6)).toHaveText(density)

    const zones = feature(page, 'inspector.densitometer.zones').getByRole('button')
    await expect(zones).toHaveCount(11)
    await zones.nth(5).click()
    await expect(zones.nth(5)).toHaveAttribute('aria-pressed', 'true')
    await click(page, 'inspector.densitometer.clear')
    await expect(spots).toHaveCount(0)
    await page.keyboard.press('d')
    await expect(panel).toHaveCount(0)
  })
  expect(library(root).assets[0].adjustments.exposure).toBe(1)
})

test('a tilted scan is found and straightened with its roll', async () => {
  const root = sandbox(),
    width = 900,
    height = 600
  // A horizon that drops by two degrees to the right, in a level frame.
  const image = readFileSync(negative(root, width, height))
  for (let row = 0; row < height; ++row)
    for (let x = 0; x < width; ++x) {
      const at = 54 + (row * width + x) * 3,
        y = height - 1 - row
      if (Math.min(x / width, 1 - x / width, y / height, 1 - y / height) < 0.05) continue
      const below = y + 0.5 - (height / 2 + Math.tan((2 * Math.PI) / 180) * (x + 0.5 - width / 2)),
        light = 0.12 + 0.5 * Math.min(1, Math.max(0, below + 0.5))
      for (const [c, base] of [100, 160, 242].entries()) image[at + c] = base * light
    }
  const tilted = join(root, '02-tilted.bmp')
  writeFileSync(tilted, image)
  await run(root, [[join(root, '01-negative.bmp'), tilted]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+l')
    const frames = feature(page, 'level.frame').getByRole('button'),
      apply = feature(page, 'level.apply')
    await expect(frames).toHaveCount(2)
    await expect(feature(page, 'level.progress')).toHaveCount(0)
    await expect(frames.nth(0)).toHaveAttribute('data-status', 'level')
    await expect(frames.nth(1)).toHaveAttribute('data-status', 'tilted')
    await expect(frames.nth(1)).toContainText('−2.0°')
    await expect(frames.nth(1).locator('line').first()).toBeAttached()
    await feature(page, 'level.reference').selectOption('frame')
    await expect(frames.nth(1)).toHaveAttribute('data-status', 'level')
    await feature(page, 'level.reference').selectOption('automatic')
    await expect(apply).toHaveText(/1/)
    await click(page, 'level.all')
    await expect(apply).toBeDisabled()
    await click(page, 'level.all')
    await click(page, 'level.apply')
    await expect(feature(page, 'level.show')).toHaveCount(0)

    // The same look at a single photo has nothing left to do.
    await page.keyboard.press('End')
    await tab(page, 'frame')
    await expect(number(page, 'inspector.frame.straighten')).toHaveValue(/^-2(\.0+)?$/)
    await click(page, 'inspector.frame.level')
    await expect(page.getByRole('status').filter({ hasText: 'already level' })).toBeVisible()
    // Undo goes back to the photo that was in view as well.
    await page.keyboard.press('Control+z')
    await expect(status(page)).toContainText('01-negative')
    await page.keyboard.press('End')
    await expect(status(page)).toContainText('02-tilted')
    await expect(number(page, 'inspector.frame.straighten')).toHaveValue(/^0(\.0+)?$/)
    await page.keyboard.press('Control+l')
    await expect(number(page, 'inspector.frame.straighten')).toHaveValue(/^-2(\.0+)?$/)

    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.level')
    await expect(frames.nth(1)).toHaveAttribute('data-status', 'level')
    await page.keyboard.press('Escape')
  })
  expect(library(root).assets.map((a: { adjustments: { straightenDegrees?: number } }) => a.adjustments.straightenDegrees)).toEqual([
    undefined,
    -2,
  ])
})

test('photos saved by camera software come in developed like the one before', async () => {
  const root = sandbox(),
    capture = join(root, 'capture'),
    first = negative(root, 900, 600)
  mkdirSync(join(capture, '2026-12-23'), { recursive: true })
  writeFileSync(join(capture, 'old.bmp'), readFileSync(first))
  const shoot = (name: string) => writeFileSync(join(capture, '2026-12-23', name), readFileSync(first))
  await run(root, [[first]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+t')
    await feature(page, 'tether.folder').getByRole('button').click()
    await expect(feature(page, 'tether.existing')).toContainText('1')
    await feature(page, 'tether.existing').getByRole('switch').click()
    await expect(feature(page, 'tether.target')).toHaveValue('new')
    await expect(feature(page, 'tether.name')).toHaveValue('capture')
    await feature(page, 'tether.name').fill('Gold 200')
    await expect(feature(page, 'tether.start')).toBeEnabled()
    await click(page, 'tether.start')
    await expect(feature(page, 'tether.setup')).toHaveCount(0)

    // The photo that was there opens the new roll.
    await expect(status(page)).toContainText('old')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await tab(page, 'develop')
    await number(page, 'inspector.develop.contrast').fill('0.3')
    await number(page, 'inspector.develop.contrast').press('Enter')
    // Arrivals leave an edit alone that was made just now.
    await page.waitForTimeout(2600)
    writeFileSync(join(capture, 'broken.bmp'), 'not a picture')
    shoot('DSC_0001.bmp')
    await expect(status(page)).toContainText('DSC_0001')
    await expect(number(page, 'inspector.develop.contrast')).toHaveValue(/^0\.3/)

    await click(page, 'tether.options')
    await feature(page, 'tether.follow').getByRole('switch').click()
    await expect(feature(page, 'tether.follow').getByRole('switch')).not.toBeChecked()
    await expect(feature(page, 'tether.convert')).toBeVisible()
    await expect(feature(page, 'tether.carry')).toBeVisible()
    await expect(feature(page, 'tether.sound')).toBeVisible()
    await page.keyboard.press('Escape')
    shoot('DSC_0002.bmp')
    await expect(feature(page, 'tether.newest')).toHaveText(/1/)
    await expect(status(page)).toContainText('DSC_0001')
    await click(page, 'tether.newest')
    await expect(status(page)).toContainText('DSC_0002')
    await expect(feature(page, 'tether.status')).toContainText('3')
    await expect(feature(page, 'tether.failures')).toHaveText(/1/, { timeout: 20000 })

    await click(page, 'tether.stop')
    await expect(feature(page, 'tether.status')).toHaveCount(0)
    await feature(page, 'library.roll').last().click({ button: 'right' })
    await click(page, 'library.tether')
    await expect(feature(page, 'tether.target')).toHaveValue('roll')
    await page.keyboard.press('Escape')
  })
  const { assets } = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8')).find((r: { name: string }) => r.name === 'Gold 200')
  expect(assets.map((a: { filename: string }) => a.filename)).toEqual(['old.bmp', 'DSC_0001.bmp', 'DSC_0002.bmp'])
  expect(assets.every((a: { isConverted: boolean; filmAnalysis?: object }) => a.isConverted && a.filmAnalysis)).toBe(true)
  expect(assets.map((a: { adjustments: { contrast: number } }) => a.adjustments.contrast)).toEqual([0.3, 0.3, 0.3])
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

    // The notes add up in the yearbook.
    await feature(page, 'shell.menu').getByRole('button').first().click()
    await click(page, 'yearbook.show')
    await expect(feature(page, 'yearbook.summary')).toContainText('October')
    await expect(feature(page, 'yearbook.timeline').getByRole('listitem')).toHaveCount(12)
    await expect(feature(page, 'yearbook.sections')).toContainText('f/8')
    await feature(page, 'yearbook.year').selectOption('2026')
    await click(page, 'yearbook.table')
    await expect(page.getByRole('row', { name: '1/250' })).toContainText('1')
    await click(page, 'yearbook.close')
    await expect(feature(page, 'yearbook.summary')).toHaveCount(0)

    await page.keyboard.press('Control+Shift+e')
    await feature(page, 'export.template').fill('{frame}-{shot}')
    // Two versions at once: the settings of the panel and a plan made of them.
    await feature(page, 'export.size').selectOption('1080')
    await feature(page, 'export.sharpening').selectOption('screen')
    await feature(page, 'export.sharpening.strength').selectOption('high')
    await click(page, 'export.plan.save')
    const answer = page.locator('dialog:not([data-feature="export.setup"])').getByRole('textbox')
    await expect(answer).toHaveValue('JPEG 1080 px')
    await answer.fill('Phone')
    await page.keyboard.press('Enter')
    await expect(feature(page, 'export.plans')).toContainText('Phone')
    await page.locator('[data-feature="export.plan.select"] input').last().click()
    await expect(page.locator('[data-feature="export.plan.select"] input').last()).toBeChecked()
    await expect(feature(page, 'export.plan.subfolders').locator('input')).toBeChecked()
    await feature(page, 'export.size').selectOption('0')
    await click(page, 'export.enqueue')
    await expect.poll(() => readdirSync(join(root, 'exports')).filter((f) => /\.(tif|jpg)$/.test(f))).toHaveLength(1)
    await expect.poll(() => readdirSync(join(root, 'exports', 'Phone')).filter((f) => /\.jpg$/.test(f))).toHaveLength(1)
    await expect(page.locator('[data-feature="queue.reveal"]')).toHaveCount(2)
    await page.keyboard.press('Escape')
  })
  const [name] = readdirSync(join(root, 'exports')).filter((f) => /\.(tif|jpg)$/.test(f))
  expect(name).toMatch(/^24-20261003/)
  const file = readFileSync(join(root, 'exports', name)).toString('latin1')
  expect(file).toContain('photoshop:DateCreated="2026-10-03"')
  expect(file).toContain('Iptc4xmpCore:Location="Kyoto"')
  expect(library(root).assets.map((a: { record: { number: string } }) => a.record.number)).toEqual(['24', '25', '26'])
})

test('a web album opens in any browser without the network', async () => {
  const root = sandbox()
  await run(root, [roll(root, [1, 0.8, 0.9])], async (page) => {
    await convert(page)
    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.batch')
    await expect(page.locator('[data-feature="contact.negative"]')).toHaveCount(0, { timeout: 30_000 })
    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.web-album')
    await expect(feature(page, 'webalbum.preview').locator('canvas[data-ready]')).toHaveCount(3)
    await feature(page, 'webalbum.title').fill('Rain & <light>')
    await feature(page, 'webalbum.note').fill('First line\nSecond line')
    await feature(page, 'webalbum.size').selectOption('1600')
    await click(page, 'webalbum.save')
    await expect(feature(page, 'webalbum.reveal')).toBeVisible({ timeout: 30_000 })
    await feature(page, 'webalbum.packaging').selectOption('file')
    await feature(page, 'webalbum.style').selectOption('light')
    await click(page, 'webalbum.save')
    await expect(page.getByRole('dialog')).toContainText('album.html', { timeout: 30_000 })

    // Windows brings Edge along, the runner no other browser.
    const visitor = await chromium.launch(process.platform === 'win32' ? { channel: 'msedge' } : {})
    try {
      for (const file of [join(root, 'exports', 'Rain & light', 'index.html'), join(root, 'album.html')]) {
        const visit = await visitor.newPage({ viewport: { width: 1280, height: 860 } })
        const requests: string[] = [], errors: string[] = []
        visit.on('request', (r) => requests.push(r.url()))
        visit.on('pageerror', (e) => errors.push(e.message))
        await visit.goto(pathToFileURL(file).href)
        await expect(visit.locator('h1')).toHaveText('Rain & <light>')
        const photos = visit.locator('main a'), box = visit.locator('dialog')
        await expect(photos).toHaveCount(3)
        await visit.evaluate(() => Promise.all([...document.images].slice(0, 3).map((image) => image.decode())))
        await visit.screenshot({ path: 'output/screenshots/album-' + (file.endsWith('index.html') ? 'folder' : 'file') + '.png' })
        await photos.nth(1).click()
        await expect(box).toBeVisible()
        await expect(box.locator('.count')).toHaveText('2 / 3')
        await expect.poll(() => box.locator('img').evaluate((i: HTMLImageElement) => i.naturalWidth)).toBeGreaterThan(600)
        await visit.keyboard.press('ArrowRight')
        await visit.keyboard.press('ArrowRight')
        await expect(box.locator('.count')).toHaveText('1 / 3')
        expect(visit.url()).toMatch(/#1$/)
        await visit.screenshot({ path: 'output/screenshots/album-' + (file.endsWith('index.html') ? 'folder' : 'file') + '-open.png' })
        // Space runs the slides, Escape and the back button leave them.
        await visit.keyboard.press('Space')
        await expect(box.locator('.play')).toHaveAttribute('aria-pressed', 'true')
        await visit.keyboard.press('Escape')
        await expect(box).toBeHidden()
        expect(visit.url()).not.toContain('#')
        await photos.first().click()
        await visit.goBack()
        await expect(box).toBeHidden()
        // A link to one photo opens it.
        await visit.goto('about:blank')
        await visit.goto(pathToFileURL(file).href + '#3')
        await expect(box.locator('.count')).toHaveText('3 / 3')
        await visit.keyboard.press('Escape')
        await expect(box).toBeHidden()
        expect(requests.filter((url) => !/^(file|data|about):/.test(url))).toEqual([])
        expect(errors).toEqual([])
        await visit.close()
      }
    } finally {
      await visitor.close()
    }
    await page.keyboard.press('Escape')
  })
})

test('a smart album follows the library and survives a restart', async () => {
  const root = sandbox()
  const films = [roll(root, [1, 0.8, 0.9])]
  await run(root, films, async (page) => {
    await convert(page)
    await click(page, 'album.new')
    const rule = (row: number) => feature(page, 'album.rules').getByRole('listitem').nth(row)
    await rule(0).locator('select').first().selectOption('filename')
    await rule(0).locator('input').fill('nothing like it')
    await expect(feature(page, 'album.count')).toContainText('0')
    await click(page, 'album.add')
    await rule(1).locator('select').first().selectOption('roll')
    await feature(page, 'album.suggest').selectOption({ index: 1 })
    await feature(page, 'album.match').selectOption('any')
    await expect(feature(page, 'album.count')).toContainText('3')
    await feature(page, 'album.name').fill('One roll')
    await click(page, 'album.save')
    await expect(feature(page, 'album.open')).toHaveText('One roll3')
    await feature(page, 'album.open').click({ button: 'right' })
    await click(page, 'album.edit')
    await feature(page, 'album.match').selectOption('all')
    await click(page, 'album.save')
    await expect(feature(page, 'album.open')).toHaveText('One roll0')
    await expect(feature(page, 'contact.empty')).toBeVisible()
  })
  expect(JSON.parse(readFileSync(join(root, 'albums.json'), 'utf8')).albums[0]).toMatchObject({ name: 'One roll', matchesAll: true })
  await run(root, [], async (page) => {
    // Deleting the open album returns to all photos.
    await click(page, 'album.open')
    await feature(page, 'album.open').click({ button: 'right' })
    await click(page, 'album.delete')
    await page.getByRole('dialog').locator('button.primary').click()
    await expect(feature(page, 'album.open')).toHaveCount(0)
    await expect(feature(page, 'library.all')).toHaveAttribute('aria-pressed', 'true')
  })
  expect(library(root).assets).toHaveLength(3)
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
