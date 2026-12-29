import { expect, test } from '@playwright/test'
import { copyFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { click, feature } from '../e2e/helpers'
import { negative, run, sandbox } from './host'

test('a reopened Studio rechecks the renamed original before publishing exactly once', async () => {
  const root = sandbox()
  const source = negative(root), renamed = join(root, 'Renamed.bmp'), newPhoto = join(root, 'Next.bmp')
  const request = join(root, 'library.json.import'), library = join(root, 'library.json')
  const rolls = () => JSON.parse(readFileSync(library, 'utf8'))
  copyFileSync(source, renamed)
  const different = readFileSync(source)
  different[65536] ^= 1
  writeFileSync(newPhoto, different)
  let interrupted: Buffer | undefined
  // The duplicate dialog holds the real worker before publication. Capture
  // exactly its on-disk request, leave through the usual close harness, then
  // reopen with those bytes. Neither session uses a synthetic bridge event.
  await run(root, [[renamed]], async (page) => {
    await expect(feature(page, 'preview.status')).toContainText('01-negative.bmp')
    await click(page, 'shell.import')
    const review = feature(page, 'shell.import-review')
    await expect(review).toContainText('Renamed.bmp')
    await expect(review).toContainText('01-negative.bmp')
    interrupted = readFileSync(request)
    await click(page, 'shell.duplicates')
    await expect.poll(() => existsSync(request)).toBe(false)
    expect(rolls()).toHaveLength(1)
  }, [source])
  writeFileSync(request, interrupted!)
  await run(root, [[newPhoto]], async (page) => {
    const review = feature(page, 'shell.import-review')
    await expect(review).toContainText('Renamed.bmp')
    expect(rolls()).toHaveLength(1)
    await review.getByRole('button').first().press('Enter')
    await expect(page.getByRole('dialog').getByRole('list')).toContainText('01-negative.bmp')
    await page.getByRole('dialog').locator('footer button').nth(1).press('Space')
    await expect(feature(page, 'preview.status')).toContainText('Renamed.bmp')
    expect(rolls()).toHaveLength(2)
    expect(existsSync(request)).toBe(false)
    await click(page, 'shell.import')
    await expect(feature(page, 'preview.status')).toContainText('Next.bmp')
    expect(rolls()).toHaveLength(3)
  })
  await run(root, [], async (page) => {
    await expect(feature(page, 'shell.import-review')).toHaveCount(0)
    expect(rolls()).toHaveLength(3)
    expect(readFileSync(source).equals(readFileSync(renamed))).toBe(true)
  })
})
