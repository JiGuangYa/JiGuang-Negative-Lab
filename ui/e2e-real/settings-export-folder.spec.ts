import { expect, test } from '@playwright/test'
import { mkdirSync, readdirSync, renameSync, rmdirSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { type Language, translate } from '../src/i18n'
import { convert, negative, run, sandbox } from './host'

test('Save in Export settings refuses a replacement and keeps the recipe for retry', async () => {
  const root = sandbox(), folder = join(root, 'exports'), detached = join(root, 'detached')
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+,')
    await page.locator('[role=tab][data-feature="settings.export"]').click()
    const settings = page.getByRole('dialog')
    const language = await page.locator('html').getAttribute('lang') as Language
    const save = settings.getByRole('button', { name: translate(language, 'save'), exact: true })
    await click(page, 'export.archive')
    await click(page, 'export.folder')
    await expect(feature(page, 'export.folder')).toBeEnabled()
    renameSync(folder, detached)
    mkdirSync(folder)
    await save.click()
    const alert = feature(page, 'workspace.alert')
    await expect(alert).toContainText(/folder|文件夹|資料夾|フォルダ/i)
    await alert.getByRole('button').last().click()
    await expect(feature(page, 'export.format')).toHaveValue('tiff')
    await expect(save).toBeEnabled()
    expect(readdirSync(folder)).toEqual([])
    rmdirSync(folder)
    renameSync(detached, folder)
    await save.click()
    await expect(settings).toHaveCount(0)
    await page.keyboard.press('Control+Shift+e')
    await expect(feature(page, 'export.format')).toHaveValue('tiff')
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
  })
  expect(readdirSync(folder)).toEqual(['01-negative-JNL.tif'])
})
