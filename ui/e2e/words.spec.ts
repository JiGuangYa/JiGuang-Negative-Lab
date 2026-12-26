import { expect, test } from '@playwright/test'
import { feature, load, tab } from './helpers'

test('photo title caption and keywords are editable in info', async ({ page }) => {
  await load(page)
  await tab(page, 'info')
  const words = feature(page, 'inspector.info.words')
  await words.scrollIntoViewIfNeeded()
  await words.locator('input[aria-label="标题与关键词"]').fill('京都春日')
  await words.locator('input[aria-label="标题与关键词"]').blur()
  await words.locator('[aria-label="说明"]').fill('鸭川边')
  await words.locator('[aria-label="说明"]').blur()
  await words.locator('[aria-label="关键词"]').fill('地点/京都, 春天')
  await words.locator('[aria-label="关键词"]').blur()
  await expect(words.locator('input[aria-label="标题与关键词"]')).toHaveValue('京都春日')
  await expect(words.locator('[aria-label="说明"]')).toHaveValue('鸭川边')
  await expect(words.locator('[aria-label="关键词"]')).toHaveValue('地点/京都, 春天')
})
