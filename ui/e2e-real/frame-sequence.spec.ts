import { expect, test } from '@playwright/test'
import { copyFileSync, readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { convert, negative, run, sandbox } from './host'
import { translate, type Language } from '../src/i18n'

test('Studio queues the combined picture with the preview dimensions', async () => {
  const root = sandbox(), first = negative(root, 480, 320), second = join(root, '02-negative.bmp')
  copyFileSync(first, second)
  await run(root, [[first, second]], async (page) => {
    const lang = await page.locator('html').getAttribute('lang') as Language
    await convert(page)
    const photos = page.locator('[data-feature="contact.select"]')
    await photos.nth(1).click()
    const status = feature(page, 'preview.status')
    await expect(status).toContainText('02-negative.bmp')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    const before = await status.innerText()
    await page.keyboard.press('Control+n')
    await expect(status).not.toHaveText(before)
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await photos.first().click({ modifiers: ['Shift'] })
    await page.keyboard.press('Control+Alt+p')
    const dialog = page.getByRole('dialog')
    await click(dialog, 'sequence.compose')
    await expect(dialog.locator('canvas')).toBeVisible()
    const later = dialog.getByRole('listitem').first().getByRole('button').last()
    await expect(later).toBeEnabled({ timeout: 30000 })
    await later.press('Space')
    await expect(dialog.getByRole('listitem').first()).toContainText('02-negative.bmp')
    const format = dialog.getByLabel(translate(lang, 'export.format'), { exact: true })
    try {
      await expect(format).toBeEnabled({ timeout: 30000 })
    } catch (error) {
      const diagnostic = {
        dialogText: await dialog.innerText().catch(() => ''),
        failures: await dialog.locator('[data-sequence-failure]').evaluateAll((nodes) =>
          nodes.map((node) => ({ key: node.getAttribute('data-sequence-failure'), text: node.textContent })),
        ).catch(() => []),
      }
      console.error('frame-sequence diagnostic ' + JSON.stringify(diagnostic))
      throw error
    }
    await format.selectOption('tiff')
    await expect(format).toHaveValue('tiff')
    const save = dialog.getByRole('button', { name: translate(lang, 'sequence.export') })
    await expect(save).toBeEnabled()
    const size = (await dialog.getByRole('status').innerText()).match(/(\d+) × (\d+)/)!
    const preview = await dialog.locator('canvas').evaluate((c: HTMLCanvasElement) => [c.width, c.height])
    expect(await dialog.locator('canvas').evaluate((c: HTMLCanvasElement) =>
      c.getContext('2d')!.getContextAttributes().colorSpace)).toBe('srgb')
    expect(Math.abs(preview[0] - preview[1] * Number(size[1]) / Number(size[2]))).toBeLessThan(3)
    await save.click()
    await expect(dialog).toHaveCount(0)
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible({ timeout: 30000 })
    const folder = join(root, 'exports')
    expect(readdirSync(folder)).toEqual(['JNL-Sequence.tif'])
    const file = readFileSync(join(folder, 'JNL-Sequence.tif'))
    const ifd = file.readUInt32LE(4), tags = new Map<number, number>()
    for (let i = 0; i < file.readUInt16LE(ifd); i++) {
      const entry = ifd + 2 + 12 * i
      tags.set(file.readUInt16LE(entry), file.readUInt32LE(entry + 8))
    }
    expect([tags.get(256), tags.get(257)]).toEqual([Number(size[1]), Number(size[2])])
    expect(tags.has(34675)).toBe(true)
    expect(tags.has(700)).toBe(false)
    await page.keyboard.press('Escape')
  })
})
