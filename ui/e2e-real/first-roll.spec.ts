import { expect, test } from '@playwright/test'
import { copyFileSync, mkdirSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { negative, run, sandbox } from './host'

for (const route of ['photo', 'roll', 'notice']) {
  test('first roll to confirmed JPEGs · ' + route, async () => {
    const root = sandbox(), roll = join(root, 'Roll'), out = join(root, 'exports')
    mkdirSync(roll)
    const first = negative(roll, 480, 320)
    for (const i of [2, 3]) copyFileSync(first, join(roll, '0' + i + '-negative.bmp'))
    const count = route === 'photo' ? 1 : 3
    await run(root, [[roll]], async (page) => {
      const clicks: string[] = []
      const use = async (id: string) => {
        clicks.push(id)
        await click(page, id)
      }
      await expect(feature(page, 'preview.welcome')).toBeVisible()
      await use('shell.import')
      await expect(feature(page, 'preview.mask-hint')).toBeVisible()
      await use(route === 'notice' ? 'shell.convert-import' : 'edit.convert')
      const hint = feature(page, 'preview.first-roll')
      const action = route === 'photo' ? 'photo' : 'roll'
      const button = hint.locator('[data-first-roll="' + action + '"]')
      if (route === 'roll') await expect(button).toContainText(/2\D+3/)
      if (route === 'notice') await expect(button).toContainText(/3/)
      clicks.push(await button.innerText())
      await button.click()
      const review = page.locator('[data-roll-review]')
      await expect(review.locator('strong')).toHaveText(count === 1 ? /1\D+3\D+1\D*$/ : /3\D+3\D+3\D*$/)
      await expect(review).toContainText(/JPEG.*95%/)
      await expect(feature(page, 'export.enqueue')).toHaveAccessibleDescription(/JPEG.*95%.*exports/i)
      await expect(feature(page, 'export.skipped')).toHaveCount(0)
      await expect(page.locator('[data-feature="contact.select"][aria-pressed="true"]')).toHaveCount(count)
      expect(readdirSync(out)).toEqual([])
      console.log(route, await review.innerText().then((text) => text.split('\n').slice(0, 2)))
      await use('export.enqueue')
      await expect(page.getByRole('dialog')).toHaveCount(0)
      console.log(route, clicks.length, clicks.join(' > '))
      await click(page, 'queue.show')
      await expect(page.locator('[data-feature="queue.reveal"]')).toHaveCount(count, { timeout: 30000 })
      const names = readdirSync(out).sort()
      expect(names).toEqual(['01', '02', '03'].slice(0, count).map((n) => n + '-negative-JNL.jpg'))
      for (const name of names) {
        const bytes = readFileSync(join(out, name))
        expect(bytes.subarray(0, 3).toString('hex')).toBe('ffd8ff')
        const size = await page.evaluate(async (data) => {
          const image = await createImageBitmap(new Blob([Uint8Array.from(atob(data), (c) => c.charCodeAt(0))]))
          const dimensions = [image.width, image.height]
          image.close()
          return dimensions
        }, bytes.toString('base64'))
        expect(Math.min(...size)).toBeGreaterThan(100)
        console.log(name, bytes.length, size)
      }
      await page.keyboard.press('Escape')
      await click(page, 'contact.select')
      await expect(hint).toHaveCount(0)
    })
    const queue = JSON.parse(readFileSync(join(root, 'queue.json'), 'utf8'))
    const recipe = { format: 'jpeg', jpegQuality: 0.95, bitDepth: 8, colorSpace: 'sRGB' }
    expect(queue.previous.recipe).toMatchObject(recipe)
    expect(queue.jobs).toHaveLength(count)
    for (const job of queue.jobs) {
      expect(job).toMatchObject({ status: 'completed', recipe })
      expect(job.recipe.maxLongEdge).toBeUndefined()
    }
    if (route === 'roll') await run(root, [], async (page) => {
      await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(3)
      await expect(feature(page, 'preview.first-roll')).toHaveCount(0)
      await click(page, 'queue.show')
      await expect(page.locator('[data-feature="queue.reveal"]')).toHaveCount(3)
      await page.keyboard.press('Escape')
      expect(readdirSync(out)).toHaveLength(3)
    })
  })
}
