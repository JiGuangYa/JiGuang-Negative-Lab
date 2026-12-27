import { expect, test } from '@playwright/test'
import { copyFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { confirm, convert, negative, run, sandbox, windows } from './host'
import { click, drag, feature, preview, tab } from '../e2e/helpers'

test('gesture undo, film stock, filters, shortcuts, dust, settings and roll removal', async () => {
  const root = sandbox()
  const files = [negative(root), join(root, '02-negative.bmp')]
  copyFileSync(files[0], files[1])
  await run(root, [files], async (page) => {
    await convert(page)
    const esc = () => page.keyboard.press('Escape')
    const key = (k: string) => page.keyboard.press(k)
    const use = (id: string) => click(page, id)
    for (const button of await page.locator('nav button').all()) {
      await button.click()
      await esc()
    }
    await feature(page, 'contact.select').click({ button: 'right' })
    await esc()
    await use('contact.filter')
    await feature(page, 'contact.min').selectOption('5')
    await esc()
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(0)
    await use('contact.filter')
    await feature(page, 'contact.min').selectOption('0')
    await esc()
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(2)
    await feature(page, 'contact.select').click()
    await feature(page, 'inspector.develop.stock').selectOption({ index: 1 })
    await use('inspector.develop.recommend')
    await use('inspector.develop.chart')
    await use('inspector.develop.rotate')
    await esc()
    await key('q')
    // A slow runner can still be committing the rotation. Draw only once
    // the spot overlay exists, or the drag lands before healing starts.
    await expect(feature(page, 'canvas.heal')).toHaveCount(1)
    await drag(page, preview(page), 35, -25, 0.4, 0.5)
    await expect(feature(page, 'canvas.spot')).toBeVisible()
    const opacity = feature(page, 'heal.opacity').locator('input[type=number]')
    await opacity.fill('0.6')
    await opacity.press('Enter')
    await opacity.blur()
    await expect(opacity).toHaveValue('0.6')
    await use('heal.delete')
    await expect(feature(page, 'canvas.spot')).toHaveCount(0)
    await key('Control+z')
    await expect(feature(page, 'canvas.spot')).toBeVisible()
    await key('Control+Shift+z')
    await expect(feature(page, 'canvas.spot')).toHaveCount(0)
    await use('heal.detect')
    await esc()
    await tab(page, 'frame')
    await feature(page, 'inspector.frame.sprockets').selectOption('own')
    await expect(feature(page, 'inspector.frame.sprockets')).toHaveValue('own')
    await use('inspector.frame.manual')
    await esc()
    await key('Control+,')
    await page.getByRole('tab').nth(-2).click()
    await page.getByRole('tab').last().click()
    await esc()
    await key('Control+k')
    await esc()
    await key('Control+/')
    await esc()
    await key('Shift+ArrowRight')
    await expect(feature(page, 'inspector.multi')).toBeVisible()
    await feature(page, 'library.roll').click({ button: 'right' })
    await use('library.remove')
    await confirm(page)
    await expect(page.locator('[data-feature="library.roll"]')).toHaveCount(0)
    await key('Control+z')
    await expect(page.locator('[data-feature="library.roll"]')).toHaveCount(1)
  })
})

test('detect and persist four particles from an infrared plane', async () => {
  test.skip(windows, 'Devhost-only provider')
  const root = sandbox()
  const width = 1200,
    height = 800
  const file = negative(root, width, height)
  const locations = [
    [321, 360],
    [382, 417],
    [647, 270],
    [803, 549],
  ]
  const ir = Buffer.alloc(width * height)
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const dust = locations.some(([cx, cy]) => (x - cx) ** 2 + (y - cy) ** 2 < 14)
      ir[y * width + x] = dust ? 14 : 172 + Math.floor(6 * Math.sin(x / 247) + (4 * y) / height)
    }
  writeFileSync(join(root, 'test.ir'), ir)
  await run(
    root,
    [[file]],
    async (page) => {
      await convert(page)
      await tab(page, 'local')
      await click(page, 'heal.infrared')
      await expect(page.locator('[data-feature="canvas.spot"]')).toHaveCount(locations.length)
    },
    [],
    'infrared',
  )
  const [roll] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
  const spots = roll.assets[0].adjustments.healSpots
  expect(spots).toHaveLength(locations.length)
  for (const spot of spots) expect(spot).toMatchObject({ origin: 'infrared', isEnabled: true })
})

test('show offline feed failures, stage a fixture and confirm restart in Glass', async () => {
  test.skip(windows, 'Devhost-only provider')
  const root = sandbox()
  const file = negative(root, 2400, 1600)
  await run(
    root,
    [[file]],
    async (page) => {
      await convert(page)
      const check = async () => {
        await page.locator('nav button').last().click()
        await click(page, 'update.check')
      }
      await check()
      await expect(feature(page, 'update.failed')).toBeVisible()
      await expect(feature(page, 'update.failed')).not.toContainText('update.invalidManifest')
      await expect(feature(page, 'workspace.alert')).not.toContainText('update.invalidManifest')
      await feature(page, 'workspace.alert').getByRole('button').last().click()
      await click(page, 'update.dismiss')
      await expect(feature(page, 'update.failed')).toHaveCount(0)
      await check()
      await expect(feature(page, 'update.current')).toBeVisible()
      // The connection breaks once on the way. The page follows it to the end.
      await check()
      await expect(feature(page, 'update.progress')).toHaveAttribute('value', '1')
      await expect(feature(page, 'update.progress')).toHaveAttribute('value', '2')
      await expect(feature(page, 'update.ready')).toBeVisible()
      await expect(feature(page, 'workspace.alert')).toHaveCount(0)
      await page.keyboard.press('Control+Shift+e')
      await click(page, 'export.archive')
      await click(page, 'export.enqueue')
      await click(page, 'queue.show')
      await expect(feature(page, 'queue.reveal')).toBeVisible()
      await page.keyboard.press('Escape')
      expect(await page.evaluate(() => window.observedFeatures.has('update.busy'))).toBeTruthy()
      await click(page, 'update.restart')
      await confirm(page)
      await expect(feature(page, 'update.ready')).toHaveCount(0)
      expect(readFileSync(join(root, 'test-install'))).toEqual(Buffer.from([1, 2, 3]))
      expect(readFileSync(join(root, 'test-restart'), 'utf8')).toBe('restart')
    },
    [],
    'updates',
  )
  expect(existsSync(join(root, 'dialog'))).toBe(false)
  expect(existsSync(join(root, 'quit-hook'))).toBe(true)
})
