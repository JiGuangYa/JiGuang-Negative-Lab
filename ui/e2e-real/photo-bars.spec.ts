import { expect, test } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { convert, negative, project, run, sandbox, windows } from './host'

const scale = process.env.JNL_REVIEW_SCALE
test.skip(!windows || !['100', '125', '150'].includes(scale ?? ''), 'Packaged Windows window review')

test('crop and comparison on a real scan at two contact widths', async () => {
  const root = sandbox()
  const theme = process.env.JNL_REVIEW_THEME ?? 'dark'
  const language = process.env.JNL_REVIEW_LANGUAGE ?? 'system'
  const dir = join(process.env.JNL_TEST_ROOT ?? root, 'windows', [scale, theme, language].join('-'))
  mkdirSync(dir, { recursive: true })
  await run(root, [[negative(root)]], async (page, pid) => {
    const capture = async (name: string) => {
      await page.evaluate(async () => {
        await document.fonts.ready
        await Promise.all(document.getAnimations().filter((a) => a.effect?.getComputedTiming().iterations !== Infinity)
          .map((a) => a.finished.catch(() => {})))
        await new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
      })
      execFileSync(join(project, '.build/windows/capture.exe'), [String(pid), join(dir, name + '.png')], { windowsHide: true })
    }
    expect(page.url()).not.toContain('mock')
    expect(await page.evaluate(() => devicePixelRatio)).toBe(Number(scale) / 100)
    await page.keyboard.press('Control+,')
    await feature(page, 'settings.appearance').selectOption(theme)
    await feature(page, 'settings.text-size').selectOption('larger')
    await page.keyboard.press('Escape')
    await expect(page.locator('html')).toHaveAttribute('data-theme', theme)
    await convert(page)
    for (const width of ['normal', 'compact']) {
      if (width === 'compact') {
        const contact = page.locator('[data-feature="workspace.resize"]').nth(1)
        for (let i = 0; i < 32; ++i) await contact.press('ArrowRight')
      }
      await page.keyboard.press('r')
      const cancel = feature(page, 'canvas.cancel')
      await expect(cancel).toBeVisible()
      await capture('crop-' + width)
      const done = page.locator('main .floating.wrap button.primary')
      expect.soft((await cancel.boundingBox())!.y).toBe((await done.boundingBox())!.y)
      await cancel.click()
      await page.keyboard.press('y')
      await feature(page, 'compare.layout').selectOption('sideBySide')
      await page.keyboard.press('Control+Shift+c')
      const notice = page.locator('main .acrylic[role=status]')
      await expect(notice).toContainText('01-negative.bmp')
      await capture('compare-' + width)
      const status = (await notice.boundingBox())!, bar = (await page.locator('main .commandbar').boundingBox())!
      const labels = page.locator('main .floating[data-end]')
      await expect(labels).toHaveCount(2)
      for (const label of await labels.all()) {
        const b = (await label.boundingBox())!
        expect.soft(b.y - status.y - status.height).toBeGreaterThanOrEqual(8)
        expect.soft(bar.y - b.y - b.height).toBeGreaterThanOrEqual(8)
      }
      await click(page, 'compare.end')
    }
  })
})
