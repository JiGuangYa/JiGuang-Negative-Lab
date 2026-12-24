import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

test('completes fields and combines text, values and exclusions', async ({ page }) => {
  await load(page)
  const search = feature(page, 'workspace.search')
  const cells = page.locator('[data-feature="contact.select"]')
  await search.fill('rat')
  await feature(page, 'workspace.search-fields').getByText('rating:').click()
  await expect(search).toHaveValue('rating:')
  await search.fill('rating:>3 label:red is:favorite -stock:xyz "KAM_001"')
  await expect(cells).toHaveCount(1)
  await search.fill('评分:5 色标:红')
  await expect(cells).toHaveCount(0)
  await search.fill('评分:5 -fil')
  await search.press('ArrowDown')
  await search.press('Enter')
  await expect(search).toHaveValue('评分:5 -filename:')
  await search.fill('评分:5 -filename:004')
  await expect(cells.first()).toBeVisible()
})
