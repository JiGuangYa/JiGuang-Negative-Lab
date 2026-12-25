import { expect, test } from '@playwright/test'
import { click, feature, load, preview, shot, tab } from './helpers'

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

test('two greys set the channel curves in one step', async ({ page }) => {
  await load(page)
  await tab(page, 'local')
  const photos = page.locator('[data-feature="contact.select"]'),
    picture = preview(page),
    summary = feature(page, 'canvas.grey-summary'),
    markers = page.locator('[data-feature="canvas.grey-pair"]')
  await photos.nth(1).click()
  await photos.nth(0).click({ modifiers: ['Control'] })
  await click(page, 'inspector.local.grey-pair')
  await expect(summary).toHaveText('点选一处暗的和一处亮的灰色')
  const box = (await picture.boundingBox())!,
    at = (x: number, y: number) => [box.x + box.width * x, box.y + box.height * y] as const
  await page.mouse.click(...at(0.3, 0.45))
  await expect(summary).toHaveText('再点选另一处明暗不同的灰色')
  // Too close, then dragged to a lighter place.
  await page.mouse.click(...at(0.38, 0.55))
  await expect(summary).toContainText('太接近')
  await page.mouse.move(...at(0.38, 0.55))
  await page.mouse.down()
  await page.mouse.move(...at(0.55, 0.5), { steps: 4 })
  await page.mouse.move(...at(0.7, 0.5), { steps: 4 })
  await page.mouse.up()
  await expect(markers).toHaveCount(2)
  await expect(summary).toHaveText('暗部偏绿 6 → 0，亮部偏洋红 4 → 0')
  // The arrow keys move the point instead of leaving the photo.
  const marker = () => markers.nth(1).getAttribute('transform')
  const before = await marker()
  await page.keyboard.press('Shift+ArrowLeft')
  await expect.poll(marker).not.toBe(before)
  await expect(markers).toHaveCount(2)
  await shot(page, 'grey-pair')
  await page.keyboard.press('Enter')
  await expect(markers).toHaveCount(0)
  // One step, whatever was dragged. Asked for again, the curves are replaced.
  await click(page, 'inspector.local.grey-pair')
  const dialog = page.getByRole('dialog')
  await expect(dialog).toContainText('替换红、绿、蓝曲线？')
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await tab(page, 'develop')
  await click(page, 'inspector.curve.grey-pair')
  await expect(summary).toBeVisible()
  await expect(dialog).toHaveCount(0)
  await page.mouse.click(...at(0.3, 0.45))
  await page.mouse.click(...at(0.7, 0.45))
  await expect(summary).toContainText('→')
  await page.keyboard.press('Escape')
  await expect(markers).toHaveCount(0)
  await expect(feature(page, 'inspector.curve.reset')).toBeDisabled()
  await click(page, 'inspector.curve.grey-pair')
  await page.mouse.click(...at(0.3, 0.45))
  await page.mouse.click(...at(0.7, 0.45))
  await click(page, 'canvas.grey-apply')
  await expect(markers).toHaveCount(0)
  await photos.nth(1).click()
  await expect(feature(page, 'inspector.curve.reset')).toBeEnabled()
})

test('photos take the look of the one in front, in one step', async ({ page }) => {
  await load(page)
  await tab(page, 'develop')
  const photos = page.locator('[data-feature="contact.select"]'),
    exposure = feature(page, 'inspector.develop.exposure').locator('input[type=range]')
  await photos.nth(3).click()
  const before = await exposure.inputValue()
  // The last one clicked is in front, and so the reference.
  await photos.nth(6).click()
  await photos.nth(0).click({ modifiers: ['Shift'] })
  await photos.nth(0).click({ button: 'right' })
  await click(page, 'match.show')
  const sheet = page.getByRole('dialog'),
    cards = feature(page, 'match.frame').getByRole('img')
  await expect(sheet).toBeVisible()
  await expect(feature(page, 'match.progress')).toHaveCount(0)
  expect(await cards.count()).toBe(4)
  await expect(sheet.locator('canvas[data-ready]').nth(4)).toBeVisible()
  await shot(page, 'match')

  // Pointing at a photo shows it as it is.
  const card = cards.first(),
    after = card.locator('canvas').nth(1).locator('..')
  await page.mouse.move(5, 5)
  await expect(after).toHaveCSS('opacity', '1')
  await card.hover()
  await expect(after).toHaveCSS('opacity', '0')
  await page.mouse.move(5, 5)
  await feature(page, 'match.strength').locator('input[type=number]').fill('40')
  await feature(page, 'match.strength').locator('input[type=number]').press('Enter')
  await expect(sheet).toBeVisible()
  await expect(after).toHaveCSS('opacity', '0.4')

  await expect(card).toHaveAttribute('aria-label', /色温/)
  await feature(page, 'match.colour').click()
  await expect(card).not.toHaveAttribute('aria-label', /色温/)
  await feature(page, 'match.brightness').click()
  await expect(feature(page, 'match.apply')).toBeDisabled()
  await feature(page, 'match.brightness').click()
  await click(page, 'match.apply')
  await expect(sheet).toHaveCount(0)
  await photos.nth(3).click()
  await expect(exposure).not.toHaveValue(before)
  await page.keyboard.press('Control+z')
  await expect(exposure).toHaveValue(before)
})

test('the outliers of a roll are matched to a normal frame', async ({ page }) => {
  await load(page, 'theme=light')
  await page.keyboard.press('Control+Shift+K')
  const frames = page.locator('[data-feature="consistency.frame"]'),
    match = feature(page, 'consistency.match')
  await frames.nth(3).click()
  await expect(match).toBeDisabled()
  await frames.nth(0).click()
  await expect(match).toBeEnabled()
  await shot(page, 'consistency-match')
  await match.click()
  await expect(feature(page, 'match.frame').getByRole('img')).toHaveCount(3)
  await expect(feature(page, 'match.progress')).toHaveCount(0)
  await shot(page, 'match-light')
  await page.keyboard.press('Escape')
  await expect(page.getByRole('dialog')).toHaveCount(0)
})
