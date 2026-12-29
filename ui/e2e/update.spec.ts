import { expect, test } from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
import { load, feature } from './helpers'

test('a slow download says how far it is, survives a break and can be put out of sight', async ({ page }) => {
  await load(page, 'lang=en', 'paused')
  const check = async () => {
    await page.locator('nav button').last().click()
    await feature(page, 'update.check').click()
  }
  await check()
  await expect(page.getByRole('progressbar', { name: 'Checking for updates…' })).toBeVisible()
  const bar = feature(page, 'update.progress')
  // The mock downloads one twelfth every tick and breaks after the sixth.
  const tick = 150
  await page.clock.runFor(tick)
  await expect(bar).toHaveAccessibleName('Downloading 0.25.0')
  await expect(page.getByText(/^\d+\.\d of 45\.1 MB · about \d minutes left$/)).toBeVisible()
  await page.clock.runFor(6 * tick)
  await expect(page.getByText('The connection broke. Picking up where it stopped…')).toBeVisible()
  // Hidden, it goes on. Asking again brings back the same download, further on.
  const before = Number(await bar.getAttribute('value'))
  await feature(page, 'update.hide').click()
  await expect(bar).toHaveCount(0)
  await check()
  await page.clock.runFor(tick)
  await expect(bar).toBeVisible()
  expect(Number(await bar.getAttribute('value'))).toBeGreaterThanOrEqual(before)
  await page.clock.resume()
  await expect(feature(page, 'update.ready')).toHaveText('JiGuang Negative Lab 0.25.0 is ready')
  await expect(bar).toHaveCount(0)
})

test('the download notice reads well in every state and in a small window', async ({ page }) => {
  for (const [phase, theme, text] of [
    ['downloading', 'dark', '12.3 / 45.1 MB · 剩余约 5 分钟'],
    ['interrupted', 'light', '连接中断，正在从断开的地方接着下载…'],
    ['verifying', 'dark', '45.1 / 45.1 MB'],
  ]) {
    await page.setViewportSize({ width: 960, height: 640 })
    await load(page, `updating=${phase}&theme=${theme}`)
    await expect(page.getByText(text, { exact: true })).toBeVisible()
    const notice = page.getByRole('status').filter({ has: feature(page, 'update.progress') })
    expect((await notice.boundingBox())!.height).toBeLessThan(60)
    const result = await new AxeBuilder({ page }).include('[role=status]').analyze()
    expect(result.violations).toEqual([])
  }
})
