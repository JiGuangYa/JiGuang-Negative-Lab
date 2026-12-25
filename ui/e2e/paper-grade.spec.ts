import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, tab } from './helpers'

const bytes = (page: Page) =>
  page.evaluate(() => {
    const canvas = document.querySelector('[data-feature="preview.clipping"]')!.previousElementSibling as HTMLCanvasElement
    return [...canvas.getContext('2d')!.getImageData(0, canvas.height >> 1, canvas.width, 1).data].join()
  })
const slider = (page: Page, id: string) => feature(page, 'inspector.color.' + id).locator('input[type=range]')

test('a grade changes the print, grade 2 is the print without one', async ({ page }) => {
  await load(page)
  await tab(page, 'color')
  await expect(feature(page, 'inspector.color.grade')).toHaveCount(0)
  const colour = await bytes(page)
  await click(page, 'inspector.color.mono')
  await expect.poll(() => bytes(page)).not.toBe(colour)
  const plain = await bytes(page),
    grade = slider(page, 'grade')
  await expect(grade).toHaveAttribute('aria-valuetext', '2')
  await grade.press('ArrowRight')
  await expect(grade).toHaveAttribute('aria-valuetext', '2½')
  await expect.poll(() => bytes(page)).not.toBe(plain)
  await grade.press('ArrowLeft')
  await expect.poll(() => bytes(page)).toBe(plain)
  await grade.fill('0')
  await expect(feature(page, 'inspector.color.grade')).toContainText('00')
  await feature(page, 'inspector.color.grade').getByText('相纸号数').dblclick()
  await expect(grade).toHaveAttribute('aria-valuetext', '2')
})

test('light and dark tones take their own grade, one undo each', async ({ page }) => {
  await load(page)
  await tab(page, 'color')
  await click(page, 'inspector.color.mono')
  await slider(page, 'grade').fill('9')
  await click(page, 'inspector.color.split-grade')
  await expect(feature(page, 'inspector.color.grade')).toHaveCount(0)
  await expect(slider(page, 'shadow-grade')).toHaveAttribute('aria-valuetext', '4')
  await expect(slider(page, 'highlight-grade')).toHaveAttribute('aria-valuetext', '4')
  await slider(page, 'highlight-grade').fill('2')
  await expect(slider(page, 'highlight-grade')).toHaveAttribute('aria-valuetext', '½')
  await page.keyboard.press('Control+z')
  await expect(slider(page, 'highlight-grade')).toHaveAttribute('aria-valuetext', '4')
  await page.keyboard.press('Control+z')
  await expect(slider(page, 'grade')).toHaveAttribute('aria-valuetext', '4')
})

test('black-and-white film gets a filter to begin with, colour film does not', async ({ page }) => {
  await load(page)
  await tab(page, 'color')
  await click(page, 'inspector.color.mono')
  await expect(feature(page, 'inspector.color.grade-advice')).toHaveCount(0)
  await page.getByText('银盐日记').first().click()
  if (!(await feature(page, 'inspector.color.filter').count())) await click(page, 'inspector.color.mono')
  await expect(feature(page, 'inspector.color.grade-advice')).toContainText('1 号滤镜')
  await expect(slider(page, 'grade')).toHaveAttribute('aria-valuetext', '2')
})
