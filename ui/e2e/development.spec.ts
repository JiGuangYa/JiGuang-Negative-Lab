import { expect, test } from '@playwright/test'
import { feature, load, tab } from './helpers'

test('section switches are reversible and independent', async ({ page }) => {
  await load(page)
  for (const [panel, keys] of Object.entries({
    develop: ['tone', 'whiteBalance', 'curve'], color: ['mixer', 'grading', 'lut', 'monochrome'], local: ['local', 'dust'],
  })) {
    await tab(page, panel)
    for (const key of keys) {
      const eye = page.locator(`[data-feature="inspector.pause"][data-section="${key}"]`)
      await eye.click()
      await expect(eye).toHaveAttribute('aria-pressed', 'true')
      await page.keyboard.press('Control+z')
      await expect(eye).toHaveAttribute('aria-pressed', 'false')
    }
  }
})

test('history travels in both directions and truncates a branch', async ({ page }) => {
  await load(page)
  const eyes = page.locator('[data-feature="inspector.pause"]')
  for (const eye of await eyes.all()) await eye.click()
  const steps = feature(page, 'inspector.history').locator('button')
  await expect(steps).toHaveCount(3)
  await steps.last().click()
  await expect(steps.first()).toHaveAttribute('data-future', 'true')
  await expect(eyes.last()).toHaveAttribute('aria-pressed', 'false')
  await steps.first().click()
  await expect(eyes.last()).toHaveAttribute('aria-pressed', 'true')
  await steps.last().click()
  await eyes.first().click()
  await expect(steps).toHaveCount(2)
  await expect(steps.first()).toHaveAttribute('aria-current', 'true')
})

test('preset amount can overshoot, undo and close on another edit', async ({ page }) => {
  await load(page)
  await feature(page, 'preset.choose').selectOption({ index: 2 })
  const amount = feature(page, 'inspector.preset-amount').locator('[type=number]')
  await expect(amount).toHaveValue('100')
  await amount.fill('180')
  await amount.press('Enter')
  await expect(amount).toHaveValue('180')
  await amount.blur()
  await page.keyboard.press('Control+z')
  await expect(amount).toHaveValue('100')
  await feature(page, 'inspector.pause').click()
  await expect(amount).toHaveCount(0)
})

test('linking the selection edits the other photo and undoes together', async ({ page }) => {
  await load(page)
  const cells = page.locator('[data-feature="contact.select"]')
  await cells.first().click()
  await cells.nth(1).click({ modifiers: ['Control'] })
  await feature(page, 'inspector.link-development').click()
  const exposure = feature(page, 'inspector.develop.exposure').locator('[type=number]')
  await exposure.fill('1.72')
  await exposure.press('Enter')
  await cells.first().click()
  await expect(exposure).toHaveValue('1.72')
  await page.keyboard.press('Control+z')
  await expect(exposure).not.toHaveValue('1.72')
})

test('dragging a tone on the photo bends the chosen channel in one step', async ({ page }) => {
  await load(page)
  await feature(page, 'inspector.curve.channel').getByRole('radio').nth(1).click()
  await feature(page, 'inspector.curve.target').click()
  const view = feature(page, 'preview.pan')
  const box = (await view.boundingBox())!
  const x = box.x + box.width / 2, y = box.y + box.height / 2
  await page.mouse.move(x, y)
  await page.mouse.down()
  await page.mouse.move(x, y - 55, { steps: 5 })
  await expect(view.locator('output')).toContainText('→')
  await page.mouse.up()
  const reset = feature(page, 'inspector.curve.reset')
  await expect(reset).toBeEnabled()
  await page.keyboard.press('Control+z')
  await expect(reset).toBeDisabled()
})

test('mixer keeps independent settings for eight colors', async ({ page }) => {
  await load(page)
  await tab(page, 'color')
  const mixer = feature(page, 'inspector.mixer')
  const swatches = mixer.locator('button:has(i)')
  await expect(swatches).toHaveCount(8)
  const numbers = mixer.locator('[type=number]')
  await expect(numbers).toHaveCount(3)
  await numbers.first().fill('0.5')
  await numbers.first().press('Enter')
  await swatches.last().click()
  await expect(numbers.first()).toHaveValue('0')
  await swatches.first().click()
  await expect(numbers.first()).toHaveValue('0.5')
})

test('highlight and shadow roll-off start off and adjust independently', async ({ page }) => {
  await load(page)
  const shoulder = feature(page, 'inspector.highlight-roll-off').locator('[type=number]')
  const toe = feature(page, 'inspector.shadow-roll-off').locator('[type=number]')
  await expect(shoulder).toHaveValue('0')
  await expect(toe).toHaveValue('0')
  await shoulder.fill('0.64')
  await shoulder.press('Enter')
  await toe.fill('0.35')
  await toe.press('Enter')
  await toe.blur()
  await page.keyboard.press('Control+z')
  await expect(shoulder).toHaveValue('0.64')
  await expect(toe).toHaveValue('0')
})
