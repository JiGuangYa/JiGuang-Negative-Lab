import { expect, test } from '@playwright/test'
import { copyFileSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { convert, negative, run, sandbox } from './host'
import { feature, tab } from '../e2e/helpers'
import type { FilmRoll } from '../src/bridge/generated/studio'

test('a borderless negative loses its roll reference when a second contributor goes to trash', async () => {
  const root = sandbox()
  const files = [negative(root), join(root, '02-negative.bmp'), join(root, '03-negative.bmp')]
  for (const file of files.slice(1)) copyFileSync(files[0], file)
  await run(root, [files], convert)
  const path = join(root, 'library.json')
  const library: FilmRoll[] = JSON.parse(readFileSync(path, 'utf8'))
  const assets = library[0].assets
  const reference = { red: 0.92, green: 0.46, blue: 0.25 }
  for (const [i, asset] of assets.entries()) {
    asset.isConverted = true
    asset.adjustments = structuredClone(assets[0].adjustments)
    asset.filmAnalysis = structuredClone(assets[0].filmAnalysis)
    const d = asset.filmAnalysis!.densityStatistics!
    d.maximumDensityBaseLinear = reference
    d.filmBaseSource = i === 2 ? 'frameHighlight' : 'filmBorder'
    d.filmBaseSampleCount = i === 2 ? 0 : 400
    d.filmBaseLinear = i === 2 ? { red: 0.38, green: 0.14, blue: 0.08 } : reference
    if (i === 2) d.apertureHighlightLinear = d.filmBaseLinear
  }
  writeFileSync(path, JSON.stringify(library))
  let changed = ''
  await run(root, [], async (page) => {
    const tile = page.locator('canvas[aria-label="03-negative.bmp"][data-ready=true]').first()
    const pixels = () => tile.evaluate((canvas: HTMLCanvasElement) => canvas.toDataURL())
    const before = await pixels()
    await page.keyboard.press('Delete')
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(2)
    await expect.poll(async () => (await pixels()) !== before).toBe(true)
    changed = await pixels()
  })
  // Compare the existing canvas with a cold render from the persisted library.
  await run(root, [], async (page) => {
    const tile = page.locator('canvas[aria-label="03-negative.bmp"][data-ready=true]').first()
    expect(await tile.evaluate((canvas: HTMLCanvasElement) => canvas.toDataURL()) === changed).toBe(true)
  })
})

test('a scan without bare film says that its base is only an estimate', async () => {
  const root = sandbox()
  await run(root, [[negative(root, 1200, 800, 1, 0)]], async (page) => {
    await convert(page)
    await tab(page, 'develop')
    await expect(feature(page, 'inspector.develop.estimate')).toBeVisible()
  })
})

test('scrolling with shared buffers disabled leaves room for a new preview', async () => {
  const root = sandbox()
  const first = negative(root, 480, 320)
  const files = Array.from({ length: 90 }, (_, i) => {
    const file = join(root, String(i).padStart(3, '0') + '.bmp')
    copyFileSync(first, file)
    return file
  })
  await run(root, [files], async (page) => {
    await page.keyboard.press('Control+i')
    const grid = page.locator('[data-feature="contact.grid"]').first()
    await expect(grid.locator('canvas[data-ready=true]').first()).toBeVisible()
    for (let i = 0; i < 10; i++) {
      await grid.evaluate((el, i) => { el.scrollTop = el.scrollHeight * (i + 1) / 10 }, i)
      await page.waitForTimeout(90)
    }
    const last = grid.locator('canvas[aria-label="089.bmp"]')
    await expect(last).toHaveAttribute('data-ready', 'true')
    await last.click()
    await expect(page.locator('[data-feature="preview.status"]')).toContainText('089')
    await expect(page.locator('[data-feature="preview.loading"]')).toHaveCount(0)
    await expect(grid.locator('[role=img]')).toHaveCount(0)
  }, [], 'pixelURL')
})

test('the browser remains ready during a slow first decode', async () => {
  const root = sandbox()
  await run(root, [[negative(root)]], convert)
  await run(root, [], async (page) => {
    await expect(page.locator('[data-feature="preview.status"]')).toContainText('01-negative')
    await expect(page.locator('[data-feature="preview.loading"]')).toHaveCount(0)
  }, [], 'slowDecode')
})

test('mixed selection uses Studio for labels, export validation and the clicked copy target', async () => {
  const root = sandbox()
  const first = negative(root)
  const second = join(root, '02-negative.bmp')
  copyFileSync(first, second)
  await run(root, [[first, second]], async (page) => {
    await convert(page)
    await page.keyboard.press('6')
    await page.keyboard.press('Control+a')
    const cells = page.locator('[data-feature="contact.select"]')
    await expect(cells.and(page.locator('[aria-pressed=true]'))).toHaveCount(2)
    await page.keyboard.press('6')
    await page.keyboard.press('Control+Shift+e')
    await expect(page.locator('[data-feature="export.skipped"]')).toContainText(/1 not converted|1 张未去色罩/)
    await page.keyboard.press('Escape')
    await expect(page.locator('dialog[data-feature="export.setup"]')).toHaveCount(0)
    const target = cells.and(page.locator('[data-focus=false]'))
    const filename = await target.getAttribute('aria-label')
    expect(filename).toBeTruthy()
    await target.click({ button: 'right' })
    await page.locator('[data-feature="contact.menu"] [data-feature="edit.copy"]').click()
    await expect(cells.and(page.locator('[aria-pressed=true]'))).toHaveCount(1)
    await expect(cells.and(page.locator('[data-focus=true]'))).toHaveAttribute('aria-label', filename!)
  })
  const [roll]: FilmRoll[] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
  expect(roll.assets.map((asset) => asset.colorLabel)).toEqual([1, 1])
})
