import { expect, test } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

test('the yearbook counts the library and leads to its photos', async ({ page }) => {
  await load(page)
  await feature(page, 'shell.menu').getByRole('button').first().click()
  await click(page, 'yearbook.show')
  await expect(feature(page, 'yearbook.summary').locator('dt')).toHaveCount(4)
  await shot(page, 'yearbook')

  // A year opens its months.
  const columns = feature(page, 'yearbook.timeline').getByRole('listitem')
  const years = await columns.count()
  await columns.last().getByRole('button').click()
  await expect(columns).toHaveCount(12)
  expect(years).toBeLessThan(12)
  await expect(feature(page, 'yearbook.year')).not.toHaveValue('')
  await shot(page, 'yearbook-year')

  // The same numbers as a table.
  await click(page, 'yearbook.table')
  await expect(page.locator('dialog table, [role=dialog] table').getByRole('row')).not.toHaveCount(0)
  await shot(page, 'yearbook-table')
  await click(page, 'yearbook.table')

  // A bar becomes a smart album.
  const film = feature(page, 'yearbook.sections').getByRole('button').first()
  const [name, photos] = (await film.getAttribute('aria-label'))!.split(', ')
  await film.click()
  await expect(feature(page, 'album.rules').locator('input').first()).toHaveValue(name)
  await expect(feature(page, 'yearbook.summary')).toHaveCount(0)
  expect(photos).toMatch(/^\d/)
})
