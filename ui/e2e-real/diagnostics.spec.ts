import { test, expect } from '@playwright/test'
import { join } from 'node:path'
import {
  readFileSync,
  readdirSync,
  writeFileSync,
  copyFileSync,
  mkdirSync,
  rmdirSync,
  utimesSync,
  existsSync,
  unlinkSync,
} from 'node:fs'
import { convert, negative, project, run, sandbox, windows } from './host'
import { click, feature } from '../e2e/helpers'

test('fit the ColorChecker on a simulated 24-patch negative and sync to the roll', async () => {
  const root = sandbox()
  const file = negative(root)
  const image = readFileSync(file)
  // Match the reference patches in JNLCore and the dye model used by
  // syntheticChartSamples in JNLStoreDiagnostics.
  const target = readFileSync(join(project, 'Sources/JNLCore/ColorCheckerCalibration.swift'), 'utf8')
  const table = Array.from(target.matchAll(/RGBValue\(red: (\d+), green: (\d+), blue: (\d+)\)/g), (m) =>
    m.slice(1).map(Number),
  )
  expect(table).toHaveLength(24)
  const base = [0.8, 0.6, 0.4]
  const linear = (x: number) =>
    x / 255 <= 0.04045 ? x / 255 / 12.92 : ((x / 255 + 0.055) / 1.055) ** 2.4
  const code = (x: number) => Math.round(255 * (1.055 * x ** (1 / 2.4) - 0.055))
  const dens = table.map((rgb) => {
    const [r, g, b] = rgb.map(
      (v, i) => [0.58, 0.64, 0.7][i] * Math.max(0, Math.log10(linear(v) / 0.18) + 1.5),
    )
    return [r + 0.1 * g + 0.03 * b, 0.08 * r + g + 0.14 * b, 0.02 * r + 0.12 * g + b]
  })
  const scale = (0.9 * Math.log10(25)) / Math.max(...dens[18])
  const patches = dens.map((d) => d.map((v, i) => code(base[i] * 10 ** (-scale * v))))
  // BMP is bottom-up. Centre the targets on the four initial chart handles.
  for (let y = 0; y < 800; ++y)
    for (let x = 0; x < 1200; ++x) {
      const u = (x / 1200 - 0.19) / 0.12,
        v = (0.71 - y / 800) / (0.44 / 3)
      const patch = patches[Math.round(v) * 6 + Math.round(u)]
      const color =
        u > -0.45 && u < 5.45 && v > -0.45 && v < 3.45
          ? patch
          : base.map((b) => code(b * (x < 30 || y < 30 || x > 1170 || y > 770 ? 1 : 0.11)))
      const p = 54 + 3 * (y * 1200 + x)
      image[p] = color[2]
      image[p + 1] = color[1]
      image[p + 2] = color[0]
    }
  writeFileSync(file, image)
  const other = join(root, '02-negative.bmp')
  copyFileSync(file, other)
  await run(root, [[file, other]], async (page) => {
    await convert(page)
  })
  const path = join(root, 'library.json')
  const data = JSON.parse(readFileSync(path, 'utf8'))
  const ref = (strength: number) => ({
    linearRGB: { red: 0.8 * strength, green: 0.6 * strength, blue: 0.4 * strength },
    sampledAt: 780000000,
  })
  data[0].assets[0].adjustments.densityCalibration = { filmBase: ref(1), maximumDensity: ref(0.04) }
  writeFileSync(path, JSON.stringify(data))
  await run(root, [], async (page) => {
    await expect(feature(page, 'preview.status')).toBeVisible()
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await click(page, 'inspector.develop.chart')
    await click(page, 'inspector.develop.calibrate')
    await expect(feature(page, 'inspector.develop.delta')).toBeVisible()
    const fit = await feature(page, 'inspector.develop.delta').innerText()
    const [before, after] = fit.match(/[0-9]+(?:\.[0-9]+)?/g)!.map(Number)
    expect(after).toBeLessThan(before)
    const strength = feature(page, 'inspector.develop.strength').locator('input[type=number]')
    await strength.fill('67')
    await strength.press('Enter')
    await strength.blur()
    await expect(strength).toHaveValue('67')
    await click(page, 'inspector.develop.apply')
    await click(page, 'inspector.develop.clear')
    await expect(feature(page, 'inspector.develop.delta')).toHaveCount(0)
  })
  const final = JSON.parse(readFileSync(path, 'utf8'))
  expect(final[0].assets[1].adjustments.densityCalibration.crosstalkStrength).toBeCloseTo(0.67)
  expect(final[0].assets[0].adjustments.densityCalibration.colorChart).toBeUndefined()
})

test('resume after an unwritable queue, dismiss a failed backup and inspect the read-only queue', async () => {
  // Force filesystem failures in this isolated library by putting an empty
  // directory at each file path. No system-wide access changes are needed.
  const root = sandbox()
  const file = negative(root)
  const backup = join(root, 'library.backup.json')
  mkdirSync(backup)
  utimesSync(backup, 1, 1)
  const queue = join(root, 'queue.json')
  await run(root, [[file]], async (page) => {
    await convert(page)
    await expect(feature(page, 'protection.warning')).toBeVisible()
    rmdirSync(backup)
    await feature(page, 'protection.warning').getByRole('button').click()
    await expect(feature(page, 'protection.warning')).toHaveCount(0)
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    if (existsSync(queue)) unlinkSync(queue)
    mkdirSync(queue)
    await click(page, 'export.enqueue')
    await expect(feature(page, 'workspace.alert')).toBeVisible()
    await feature(page, 'workspace.alert').getByRole('button').last().click()
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.paused')).toBeVisible()
    await expect(feature(page, 'protection.readonly')).toBeVisible()
    expect(readdirSync(join(root, 'exports'))).toHaveLength(0)
    rmdirSync(queue)
    await click(page, 'queue.resume')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(feature(page, 'protection.readonly')).toHaveCount(0)
    // Windows forwards a second launch to this window. Its isolated
    // access-denied case is exercised separately in the window review.
    if (windows) return
    await run(root, [], async (other) => {
      await expect(feature(other, 'protection.readonly')).toBeVisible()
      await click(other, 'queue.show')
      await expect(feature(other, 'queue.snapshot')).toBeVisible()
      await expect(feature(other, 'queue.clear')).toBeDisabled()
      await other.keyboard.press('Escape')
    })
  })
  expect(readdirSync(join(root, 'exports'))).toHaveLength(1)
})

test('invalid and stale density references trigger distinct warnings', async () => {
  const root = sandbox(),
    file = negative(root)
  const other = join(root, '02-negative.bmp')
  copyFileSync(file, other)
  await run(root, [[file, other]], async (page) => {
    await convert(page)
  })
  const path = join(root, 'library.json')
  const data = JSON.parse(readFileSync(path, 'utf8'))
  const sample = { linearRGB: { red: 0.8, green: 0.6, blue: 0.4 }, sampledAt: 780000000 }
  const photos = data[0].assets
  photos[0].adjustments.densityCalibration = { filmBase: sample, maximumDensity: sample }
  photos[1].isConverted = true
  photos[1].adjustments = {
    ...photos[0].adjustments,
    densityCalibration: { filmBase: { ...sample, sourceFlatFieldRevision: crypto.randomUUID() } },
  }
  writeFileSync(path, JSON.stringify(data))
  await run(root, [], async (page) => {
    await expect(feature(page, 'preview.status')).toBeVisible()
    await expect(feature(page, 'inspector.develop.fallback')).toBeVisible()
    await click(page, 'inspector.develop.auto')
    await expect(feature(page, 'inspector.develop.fallback')).toHaveCount(0)
    await page.keyboard.press('ArrowRight')
    await expect(feature(page, 'preview.status')).toContainText('02-negative')
    await expect(feature(page, 'inspector.develop.stale')).toBeVisible()
    await click(page, 'inspector.develop.auto')
    await expect(feature(page, 'inspector.develop.stale')).toHaveCount(0)
  })
})
