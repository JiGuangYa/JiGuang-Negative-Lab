import { expect, test } from '@playwright/test'
import { existsSync, readdirSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { confirm, convert, negative, run, sandbox } from './host'

test('one unreadable original names the file and the next selection still renders', async () => {
  const root = sandbox()
  const broken = join(root, 'unreadable.tif')
  writeFileSync(broken, '')
  await run(root, [[broken], [negative(root)]], async (page) => {
    await page.keyboard.press('Control+i')
    await expect(feature(page, 'workspace.alert')).toContainText('unreadable.tif')
    await confirm(page)
    await page.keyboard.press('Control+i')
    await expect(feature(page, 'preview.status')).toContainText('01-negative')
    await expect(page.locator('main canvas').first()).toHaveJSProperty('width', 1200)
    await expect(feature(page, 'workspace.alert')).toHaveCount(0)
  })
})

test('a disconnected destination keeps the export settings ready for retry', async () => {
  const root = sandbox()
  const output = join(root, 'exports')
  const detached = join(root, 'detached')
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    await expect(feature(page, 'export.enqueue')).toBeEnabled()
    renameSync(output, detached)
    await click(page, 'export.enqueue')
    const alert = feature(page, 'workspace.alert')
    await expect(alert).toContainText(/folder|文件夹|資料夾|フォルダ/i)
    expect(existsSync(output)).toBe(false)
    expect(readdirSync(detached)).toEqual([])
    await alert.getByRole('button').last().click()
    await expect(feature(page, 'export.enqueue')).toBeEnabled()
    renameSync(detached, output)
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(page.locator('[data-feature="queue.reveal"]')).toHaveCount(1)
    await page.keyboard.press('Escape')
  })
  expect(readdirSync(output)).toHaveLength(1)
})
