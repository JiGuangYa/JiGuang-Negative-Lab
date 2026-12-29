import { expect, test, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmdirSync, unlinkSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { executable, negative, run, sandbox, windows } from './host'

async function requestClose(page: Page, pid: number) {
  if (windows) {
    // WM_CLOSE to this isolated child only. No desktop input or focus change.
    const command = [
      "$ErrorActionPreference = 'Stop'",
      '$app = [Diagnostics.Process]::GetProcessById(' + pid + ')',
      "if ($app.MainModule.FileName -ne $env:JNL_TEST_EXE) { throw 'Unexpected test process' }",
      "if (!$app.CloseMainWindow()) { throw 'WM_CLOSE failed' }",
    ].join('; ')
    execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', command], {
      env: { ...process.env, JNL_TEST_EXE: executable },
      timeout: 10000,
      windowsHide: true,
    })
  } else {
    await feature(page, 'shell.menu').getByRole('button').first().click()
    await click(page, 'shell.quit')
  }
}

test('veto quit, keep tethering, then save the paused queue on quit and resume on reopen', async () => {
  const root = sandbox(), capture = join(root, 'capture'), exports = join(root, 'exports')
  mkdirSync(capture)
  const source = negative(capture, 480, 320)
  const original = readFileSync(source)
  const queue = join(root, 'queue.json'), library = join(root, 'library.json')
  const jobs = () => JSON.parse(readFileSync(queue, 'utf8')).jobs
  const assets = () => JSON.parse(readFileSync(library, 'utf8'))[0].assets
  await run(root, [], async (page, pid) => {
    await page.keyboard.press('Control+t')
    await feature(page, 'tether.folder').getByRole('button').click()
    await feature(page, 'tether.existing').getByRole('switch').click()
    await feature(page, 'tether.sound').getByRole('switch').click()
    await click(page, 'tether.start')
    await expect(feature(page, 'tether.status')).toContainText('1')
    await expect(feature(page, 'preview.status')).toContainText('01-negative.bmp')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)

    // A directory at the queue path keeps the job from starting until
    // saving works again. Do not click Resume in this process.
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    if (existsSync(queue)) unlinkSync(queue)
    mkdirSync(queue)
    await click(page, 'export.enqueue')
    await feature(page, 'workspace.alert').getByRole('button').last().click()
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.paused')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.locator('dialog[open]')).toHaveCount(0)
    await requestClose(page, pid)
    await expect(page.locator('dialog[open]')).toHaveCount(1)
    await expect(page.getByRole('dialog').getByRole('alert')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.locator('dialog[open]')).toHaveCount(0)
    await expect(feature(page, 'tether.status')).toContainText('1')
    expect(readdirSync(exports)).toEqual([])
    rmdirSync(queue)
    // run() now requests shell.quit with the watch active and the queue
    // still paused. The edit must survive independently of its job snapshot.
    await page.keyboard.press('4')
    await expect(feature(page, 'contact.select')).toHaveAttribute('aria-label', /, [^,]*4[ ,]/)
  })
  expect(assets()).toMatchObject([{ id: expect.any(String), filename: '01-negative.bmp', rating: 4 }])
  const id = assets()[0].id
  expect(jobs()).toMatchObject([{ id: expect.any(String), status: 'queued', asset: { id, rating: 0 } }])
  const job = jobs()[0].id
  expect(readdirSync(exports)).toEqual([])
  expect(existsSync(join(root, 'library.journal'))).toBe(false)

  await run(root, [], async (page) => {
    await expect(feature(page, 'protection.readonly')).toHaveCount(0)
    await expect(feature(page, 'tether.status')).toHaveCount(0)
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible({ timeout: 30000 })
    await page.keyboard.press('Escape')
    await expect(page.locator('dialog[open]')).toHaveCount(0)
    await page.keyboard.press('Control+t')
    await expect(feature(page, 'tether.sound').getByRole('switch')).not.toBeChecked()
    await page.keyboard.press('Escape')
    await expect(feature(page, 'tether.setup')).toHaveCount(0)
    await page.keyboard.press('5')
    await expect(feature(page, 'contact.select')).toHaveAttribute('aria-label', /, [^,]*5[ ,]/)
  })
  expect(assets()).toMatchObject([{ id, rating: 5 }])
  expect(jobs()).toMatchObject([{ id: job, status: 'completed', asset: { id, rating: 0 } }])
  const outputs = readdirSync(exports)
  expect(outputs).toHaveLength(1)
  expect(readFileSync(join(exports, outputs[0])).subarray(0, 2)).toEqual(Buffer.from([0xff, 0xd8]))
  expect(readFileSync(source).equals(original)).toBe(true)
})
