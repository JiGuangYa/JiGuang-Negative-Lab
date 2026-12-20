import { expect, test } from '@playwright/test'
import { copyFileSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { convert, negative, run, sandbox } from './host'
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
