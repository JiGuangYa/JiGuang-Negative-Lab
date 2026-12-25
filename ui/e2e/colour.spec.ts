import { expect, test } from '@playwright/test'
import { click, feature, load, shot, tab } from './helpers'

test('automatic white balance is shown, weakened, removed and set again', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  await click(page, 'inspector.develop.auto-balance')
  const strength = feature(page, 'inspector.develop.balance-strength')
  await strength.scrollIntoViewIfNeeded()
  await expect(strength.locator('input[type=range]')).toHaveValue('0.75')
  await shot(page, 'auto-balance')
  await strength.locator('input[type=range]').press('ArrowLeft')
  await expect(strength.locator('input[type=range]')).not.toHaveValue('0.75')
  // It is not a grey someone picked: the local tab stays empty.
  await tab(page, 'local')
  await expect(feature(page, 'inspector.local.wb')).toHaveCount(0)
  await tab(page, 'develop')
  await click(page, 'inspector.develop.remove-balance')
  await expect(strength).toHaveCount(0)
  await expect(feature(page, 'inspector.develop.auto-balance')).toBeEnabled()
  await page.keyboard.press('Control+z')
  await expect(strength).toBeVisible()
})

test('headroom is a slider with a value from the roll', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  const headroom = feature(page, 'inspector.develop.headroom'),
    number = headroom.locator('input[type=range]')
  await headroom.scrollIntoViewIfNeeded()
  await expect(number).toHaveValue('1')
  await click(page, 'inspector.develop.roll-headroom')
  await expect(number).toHaveValue('1.2')
  await shot(page, 'headroom')
  await headroom.dblclick({ position: { x: 5, y: 5 } })
  await expect(number).toHaveValue('1')
})

test('what developing chooses can be switched off', async ({ page }) => {
  await load(page)
  await click(page, 'shell.settings')
  for (const id of ['settings.auto-balance', 'settings.auto-headroom']) {
    const box = feature(page, id).getByRole('switch').or(feature(page, id).getByRole('checkbox')).first()
    await expect(box).toBeChecked()
    await feature(page, id).click()
    await expect(box).not.toBeChecked()
  }
  await shot(page, 'balance-settings')
})
