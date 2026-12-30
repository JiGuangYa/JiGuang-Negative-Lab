import { expect, test } from '@playwright/test'
import { mkdirSync, readdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { convert, negative, run, sandbox } from './host'

test('a substitute at the checked path requires an explicit folder selection', async () => {
  const root = sandbox()
  const folder = join(root, 'exports')
  const offline = join(root, 'detached')
  const name = '01-negative-JNL.jpg'
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    await expect(feature(page, 'export.same-name.effect')).toBeVisible()
    renameSync(folder, offline)
    mkdirSync(folder)
    writeFileSync(join(folder, name), 'keep')
    await click(page, 'export.enqueue')
    const alert = feature(page, 'workspace.alert')
    await expect(alert).toContainText(/folder|文件夹|資料夾|フォルダ/i)
    expect(readdirSync(folder)).toEqual([name])
    expect(readdirSync(offline)).toEqual([])
    await alert.getByRole('button').last().click()
    await click(page, 'export.archive')
    await expect(feature(page, 'export.same-name.effect')).toHaveCount(0)
    await click(page, 'export.share')
    await feature(page, 'export.folder').press('Enter')
    await expect(feature(page, 'export.same-name.effect')).toBeVisible()
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
  })
  expect(readFileSync(join(folder, name), 'utf8')).toBe('keep')
  expect(readdirSync(folder)).toHaveLength(2)
})
