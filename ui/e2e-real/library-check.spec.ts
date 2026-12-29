import { expect, test } from '@playwright/test'
import { copyFileSync, readFileSync, statSync, utimesSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { feature } from '../e2e/helpers'
import { negative, run, sandbox } from './host'

test('Studio records a reviewed baseline and detects a same-size replacement after reopen', async () => {
  const root = sandbox(), source = negative(root, 400, 280)
  const library = join(root, 'library.json')
  const rolls = () => JSON.parse(readFileSync(library, 'utf8'))
  const date = new Date('2025-11-10T10:00:00Z')
  utimesSync(source, date, date)
  await run(root, [], async (page) => {
    await expect(feature(page, 'preview.status')).toContainText('01-negative.bmp')
  }, [source])
  const before = readFileSync(source)
  copyFileSync(source, join(root, 'Extra.bmp'))
  await run(root, [], async (page) => {
    await page.keyboard.press('Control+,')
    const check = feature(page, 'settings.library-check')
    await check.getByRole('combobox').first().selectOption({ index: 1 })
    await check.getByRole('switch').press('Space')
    await check.getByRole('button').first().press('Space')
    await expect(check.getByRole('list')).toContainText('Extra.bmp')
    await expect(check.getByRole('list')).toContainText('Contents unverified')
    await check.getByRole('button', { name: /Record checksums/ }).press('Space')
    expect(rolls()[0].assets[0].sourceSHA256).toBeUndefined()
    await check.getByRole('button', { name: 'Back up and apply' }).press('Space')
    await expect(check).toContainText('Before-check-')
    expect(rolls()[0].assets[0].sourceSHA256).toMatch(/^[0-9a-f]{64}$/)
    expect(readFileSync(source).equals(before)).toBe(true)
    await check.getByRole('button', { name: 'Check again' }).press('Space')
    await expect(check.getByRole('list')).toContainText('Matches recorded SHA-256')
    await page.keyboard.press('Escape')
    await expect(check).toHaveCount(0)
  })
  const altered = Buffer.from(before)
  altered[65001] ^= 1
  writeFileSync(source, altered)
  utimesSync(source, date, date)
  expect(statSync(source).mtime.getTime()).toBe(date.getTime())
  await run(root, [], async (page) => {
    await page.keyboard.press('Control+,')
    const check = feature(page, 'settings.library-check')
    await check.getByRole('switch').press('Space')
    await check.getByRole('button').first().press('Space')
    await expect(check.getByRole('list')).toContainText('SHA-256 mismatch')
    await expect(check.getByRole('button', { name: /Record checksums/ })).toHaveCount(0)
    await page.keyboard.press('Escape')
    await expect(check).toHaveCount(0)
  })
})
