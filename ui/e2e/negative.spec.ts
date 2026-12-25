import AxeBuilder from '@axe-core/playwright'
import { expect, test, type Page } from '@playwright/test'
import { click, feature, load } from './helpers'

const photo = (page: Page, index: number) => page.locator('[data-feature="contact.select"]').nth(index - 1).click()

test('one line about the negative opens for the figures and copies them', async ({ page, context }) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write'])
  await load(page)
  const head = feature(page, 'inspector.negative')
  await expect(head).toHaveAttribute('aria-expanded', 'false')
  await expect(head).toContainText('正常')
  await head.press('Enter')
  await expect(head).toHaveAttribute('aria-expanded', 'true')
  await expect(page.getByText('1.32 D')).toBeVisible()
  await click(page, 'inspector.negative.copy')
  await expect(feature(page, 'inspector.negative.copy')).toContainText('已拷贝')
  const text = await page.evaluate(() => navigator.clipboard.readText())
  expect(text.split('\n')).toHaveLength(4)
  expect(text).toContain('范围 1.32 D')
  const { violations } = await new AxeBuilder({ page }).analyze()
  expect(violations.map((v) => [v.id, v.nodes.map((n) => n.target)])).toEqual([])
  await photo(page, 4)
  await expect(head).toContainText('32% 的画面几乎是片基')
  await expect(page.getByText('整卷')).toHaveCount(0)
})

test('without a base it offers to sample one', async ({ page }) => {
  await load(page)
  await click(page, 'inspector.negative')
  await photo(page, 3)
  await expect(feature(page, 'inspector.negative')).toContainText('需要片基')
  await click(page, 'inspector.negative.sample')
  await expect(feature(page, 'inspector.develop.dmin')).toHaveAttribute('aria-pressed', 'true')
})

test('a black-and-white roll gets one note once it is measured', async ({ page }) => {
  await load(page)
  await click(page, 'inspector.negative')
  await page.locator('[data-feature="library.roll"]').nth(2).click()
  await photo(page, 6)
  await expect(feature(page, 'inspector.negative')).toContainText('还没有测量')
  await click(page, 'inspector.negative.measure')
  await expect(feature(page, 'inspector.negative.stop')).toBeVisible()
  await expect(feature(page, 'inspector.negative.measure')).toHaveCount(0)
  await expect(feature(page, 'inspector.negative.copy')).toBeVisible()
  await expect(page.getByText('下次可以延长显影')).toBeVisible()
})
