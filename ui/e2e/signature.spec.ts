import { expect, test } from '@playwright/test'
import { feature, load, shot } from './helpers'

test('author and copyright are kept in the export settings', async ({ page }) => {
  await load(page, 'lang=en')
  const open = async () => {
    await page.keyboard.press('Control+,')
    await page.getByRole('tab', { name: 'Export' }).click()
  }
  await open()
  const author = feature(page, 'settings.author'),
    copyright = feature(page, 'settings.copyright')
  await expect(author).toHaveValue('')
  await expect(copyright).toHaveAttribute('placeholder', '© {year} Your name')
  await author.fill('Li Ming')
  await copyright.fill('© {year} Li Ming')
  await copyright.scrollIntoViewIfNeeded()
  await shot(page, 'settings-signature')
  await page.keyboard.press('Escape')
  await open()
  await expect(author).toHaveValue('Li Ming')
  await expect(copyright).toHaveValue('© {year} Li Ming')
})
