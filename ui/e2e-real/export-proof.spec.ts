import { expect, test } from '@playwright/test'
import { readdirSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { convert, negative, run, sandbox, windows } from './host'

test('Studio shows a JPEG tile at device resolution and only exports on confirmation', async () => {
  const root = sandbox(), folder = join(root, 'exports')
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    const proof = feature(page, 'export.proof'), toggle = proof.getByRole('button').first()
    const image = proof.getByRole('img'), quality = feature(page, 'export.quality').getByRole('slider')
    await expect(proof.locator('canvas')).toHaveCount(0)
    await toggle.press('Space')
    await expect(image).toBeVisible()
    await expect(proof).toContainText('rounded up')
    await expect(proof).not.toContainText('Browser demo')
    const geometry = await image.evaluate((el: HTMLCanvasElement) => ({
      width: el.width, height: el.height, deviceWidth: Math.round(el.getBoundingClientRect().width * devicePixelRatio),
      deviceHeight: Math.round(el.getBoundingClientRect().height * devicePixelRatio),
      range: new Set(el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data).size,
    }))
    expect(geometry.width).toBe(320)
    expect(geometry.height).toBe(192)
    expect(geometry.deviceWidth).toBe(geometry.width)
    expect(geometry.deviceHeight).toBe(geometry.height)
    expect(geometry.range).toBeGreaterThan(8)
    await proof.getByRole('slider').first().press('Home')
    await proof.getByRole('slider').first().press('Enter')
    await expect(image).toHaveAccessibleName(/\(0, /)
    const sample = proof.locator('strong').first()
    const original = await sample.innerText()
    await quality.press('Home')
    await expect(sample).toBeVisible()
    await expect(sample).not.toHaveText(original)
    await quality.press('End')
    await feature(page, 'export.sharpening').selectOption('matte')
    await feature(page, 'export.sharpening.strength').selectOption('high')
    await expect(image).toBeVisible()
    const size = Number((await sample.innerText()).match(/([\d,]+) bytes/)![1].replaceAll(',', ''))
    const plan = feature(page, 'export.plan.select').locator('input')
    await plan.click()
    await expect(plan).toBeChecked()
    await expect(proof).toContainText('2 files')
    await expect(proof).toContainText('rough estimates')
    await plan.click()
    await expect(plan).not.toBeChecked()
    await expect(proof).toContainText('one file')
    expect(readdirSync(folder)).toEqual([])
    await toggle.press('Space')
    await expect(image).toHaveCount(0)
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    expect(readdirSync(folder)).toHaveLength(1)
    expect(statSync(join(folder, readdirSync(folder)[0])).size).toBe(size)
    await page.keyboard.press('Escape')
  })
})

for (const [language, label] of [
  ['zh-Hans', '以 100% 预览 JPEG'],
  ['zh-Hant', '以 100% 預覽 JPEG'],
  ['ja', 'JPEG を 100% でプレビュー'],
]) {
  test('Studio JPEG proof can be moved and cancelled in ' + language, async () => {
    test.skip(windows, 'The loopback Studio host can switch page language at navigation.')
    const root = sandbox()
    await run(root, [[negative(root)]], async (page) => {
      const url = new URL(page.url())
      url.searchParams.set('lang', language)
      await page.goto(url.href)
      await expect(feature(page, 'workspace.search')).toBeVisible()
      await expect(page.locator('html')).toHaveAttribute('data-mode', /.+/)
      await convert(page)
      await page.keyboard.press('Control+Shift+e')
      await click(page, 'export.share')
      const proof = feature(page, 'export.proof'), image = proof.getByRole('img')
      await proof.getByRole('button', { name: label }).press('Space')
      await expect(image).toBeVisible()
      await proof.getByRole('slider').first().press('Home')
      await proof.getByRole('slider').last().press('Home')
      await expect(image).toHaveAccessibleName(/\(0, 0\)/)
      await expect(proof).toContainText('kB')
      await feature(page, 'export.quality').getByRole('slider').press('Home')
      await proof.getByRole('button').first().press('Space')
      await expect(image).toHaveCount(0)
      await page.keyboard.press('Escape')
      await expect(page.locator('dialog[data-feature="export.setup"]')).toHaveCount(0)
      expect(readdirSync(join(root, 'exports'))).toEqual([])
    })
  })
}
