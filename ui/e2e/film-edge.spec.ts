import { test, expect } from '@playwright/test'
import { feature, load, tab } from './helpers'

const states = [
  ['none', 'none'],
  ['measuring', 'measuring'],
  ['source', 'source'],
  ['insufficientResolution', 'insufficientResolution'],
  ['slide', 'slide'],
  ['not35mmFullFrame', 'not35mmFullFrame'],
  ['outsideRoll', 'outsideRoll'],
  ['noWholeHolesOnBothSides', 'noWholeHolesOnBothSides'],
  ['noBelievableAperture', 'noBelievableAperture'],
] as const

test.describe('roll film edge', () => {
  for (const [query, id] of states) {
    test(`shows ${id}`, async ({ page }) => {
      await load(page, 'filmEdge=' + query)
      await tab(page, 'frame')
      await expect(feature(page, 'frame.roll-edge')).toBeVisible()
      await feature(page, 'frame.roll-edge').scrollIntoViewIfNeeded()
      await page.locator('[data-edge-state=\"edge-choice\"] select').selectOption('roll')
      await expect(page.locator('[data-edge-state=\"edge-source\"]')).toBeVisible()
      if (query === 'measuring') await expect(page.locator('[data-edge-state=\"edge-measuring\"]')).toBeVisible()
      if (query === 'source') await expect(page.locator('[data-edge-state=\"edge-source-current\"]')).toBeVisible()
      if (!['none', 'measuring', 'source'].includes(query)) await expect(page.locator('[data-edge-state=\"edge-source\"]')).toContainText(/不能|请选择|没有|需要|Choose|Slides|Whole|saved|not/i)
      await page.screenshot({ path: `/tmp/film-cmp/edge7/ui/${id}.png`, animations: 'disabled' })
    })
  }

  test('keeps the source action in the photo context menu', async ({ page }) => {
    await load(page, 'filmEdge=none')
    await feature(page, 'contact.select').first().click({ button: 'right' })
    await expect(page.locator('[data-edge-state=\"use-photo\"]')).toBeVisible()
  })
})
