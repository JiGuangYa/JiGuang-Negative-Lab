import { expect, test, type Locator, type Page } from '@playwright/test'
import { feature, load, submenu } from './helpers'

// Follow the real Tab order, including inside native modal dialogs.
async function tabTo(page: Page, target: Locator) {
  await expect(target).toBeVisible()
  for (let i = 0; i < 80; i++) {
    if (await target.evaluate((el) => el === document.activeElement)) return
    await page.keyboard.press('Tab')
  }
  await expect(target).toBeFocused()
}

test('Escape leaves a disabled submenu before its parent', async ({ page }) => {
  await load(page, 'empty&lang=en')
  const roll = page.locator('nav button').nth(3)
  await tabTo(page, roll)
  await page.keyboard.press('ArrowDown')
  const choices = submenu(page, 'orientation')
  await tabTo(page, choices)
  await page.keyboard.press('ArrowRight')
  await expect(page.locator('[data-submenu] button:disabled')).toHaveCount(2)
  await page.keyboard.press('Escape')
  await expect(choices).toBeFocused()
  await expect(choices).toHaveAttribute('aria-expanded', 'false')
  await page.keyboard.press('Escape')
  await expect(roll).toBeFocused()
})

test('a nested prompt yields focus to the split sheet, then the invoking button', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('r')
  await page.keyboard.press('Escape')
  const split = feature(page, 'inspector.frame.split')
  await feature(page, 'inspector.frame').focus()
  await tabTo(page, split)
  await page.keyboard.press('Space')
  const save = feature(page, 'split.save')
  await tabTo(page, save)
  await page.keyboard.press('Enter')
  await expect(page.locator('dialog[open]')).toHaveCount(2)
  const input = page.locator('dialog[open]').last().getByRole('textbox')
  await expect(input).toBeFocused()
  await page.keyboard.type('qr123')
  await page.keyboard.press('Control+k')
  await expect(input).toHaveValue('qr123')
  await expect(feature(page, 'shell.palette')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(save).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(split).toBeFocused()
})

test('removing a flyout owner returns focus to the next plan in the sheet', async ({ page }) => {
  await load(page, 'lang=en')
  const opener = feature(page, 'export.setup')
  await tabTo(page, opener)
  await page.keyboard.press('Enter')
  const menu = feature(page, 'export.plan.menu')
  await tabTo(page, menu)
  await page.keyboard.press('Space')
  await expect(feature(page, 'export.plan.apply')).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(menu).toBeFocused()
  await page.keyboard.press('Enter')
  await page.keyboard.press('End')
  await expect(feature(page, 'export.plan.delete')).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(page.locator('[data-feature="export.plan.menu"]')).toHaveCount(1)
  await expect(menu).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(opener).toBeFocused()
})

test('composition does not step a number or select a palette result', async ({ page }) => {
  await load(page, 'lang=ja')
  const exposure = feature(page, 'inspector.develop.exposure')
  const field = exposure.getByRole('spinbutton'), initial = await field.inputValue()
  await field.focus()
  await field.dispatchEvent('keydown', { key: 'ArrowUp', isComposing: true })
  await field.dispatchEvent('keydown', { key: 'Enter', isComposing: true })
  await expect.soft(field).toBeFocused()
  await expect.soft(field).toHaveValue(initial)
  await field.blur()
  await page.keyboard.press('Control+k')
  const query = page.getByRole('dialog').getByRole('searchbox')
  await expect(query).toBeFocused()
  const active = await query.getAttribute('aria-activedescendant')
  await query.dispatchEvent('keydown', { key: 'ArrowDown', isComposing: true })
  await query.dispatchEvent('keydown', { key: 'Enter', isComposing: true })
  await expect(query).toHaveAttribute('aria-activedescendant', active!)
})

test('the focused photo follows selection through virtual rows in both panes', async ({ page }) => {
  await load(page, 'strip&large&lang=en')
  const panes = page.locator('section[data-feature="share.drag-out"]')
  await expect(panes).toHaveCount(2)
  for (const pane of await panes.all()) {
    const chosen = pane.locator('[data-feature="contact.select"][data-focus=true]')
    await chosen.focus()
    await page.keyboard.press('Home')
    await expect(chosen).toHaveAccessibleName(/Photo 1 of 5000/)
    await page.keyboard.press('ArrowRight')
    await expect(chosen).toHaveAccessibleName(/Photo 2 of 5000/)
    await expect(chosen).toBeFocused()
    await page.keyboard.press('End')
    await expect(chosen).toHaveAccessibleName(/Photo 5000 of 5000/)
    await expect(chosen).toBeFocused()
    await page.keyboard.press('Shift+F10')
    await expect(feature(page, 'contact.menu')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(chosen).toBeFocused()
    await page.keyboard.press('Shift+Tab')
    await expect(pane.locator('[data-feature="contact.select"]:focus')).toHaveCount(0)
  }
})

test('forced colors keep a visible keyboard cue in the search field', async ({ page }) => {
  await page.emulateMedia({ forcedColors: 'active' })
  await load(page)
  await page.keyboard.press('Control+f')
  const search = feature(page, 'workspace.search')
  await expect(search).toBeFocused()
  await expect(search).toHaveCSS('outline-style', 'solid')
  await page.keyboard.type('rqh')
  await expect(search).toHaveValue('rqh')
  await expect(feature(page, 'canvas.crop')).toHaveCount(0)
})

test('Enter in a multiline field inserts a line without submitting the sheet', async ({ page }) => {
  await load(page)
  const file = page.locator('nav button').first()
  await tabTo(page, file)
  await page.keyboard.press('ArrowDown')
  await tabTo(page, feature(page, 'webalbum.show'))
  await page.keyboard.press('Enter')
  const note = feature(page, 'webalbum.note')
  await tabTo(page, note)
  await page.keyboard.type('One')
  await page.keyboard.press('Enter')
  await page.keyboard.type('Two')
  await expect(note).toHaveValue('One\nTwo')
  await page.keyboard.press('Escape')
  await expect(file).toBeFocused()
})

test('IME keyCode 229 does not leak a workspace key or its speed-edit hold', async ({ page }) => {
  await load(page)
  const body = page.locator('body')
  await body.dispatchEvent('keydown', { key: 'r', code: 'KeyR', keyCode: 229 })
  await expect(feature(page, 'canvas.crop')).toHaveCount(0)
  await body.dispatchEvent('keydown', { key: 'e', code: 'KeyE', keyCode: 229 })
  await page.keyboard.press('ArrowRight')
  await body.dispatchEvent('keyup', { key: 'e', code: 'KeyE', keyCode: 229 })
  await expect(page.locator('[data-feature="contact.select"]').nth(1)).toHaveAttribute('data-focus', 'true')
})

test('Escape in a changed number field first cancels just that value', async ({ page }) => {
  await load(page, 'lang=en&split')
  const field = feature(page, 'split.leading').getByRole('spinbutton')
  await field.focus()
  const before = await field.inputValue()
  await field.fill('0.1')
  await page.keyboard.press('Escape')
  await expect(field).toBeFocused()
  await expect(field).toHaveValue(before)
  await page.keyboard.press('Escape')
  await expect(page.locator('dialog[open]')).toHaveCount(0)
})

test('the crop confirmation remains legible in forced colors', async ({ page }) => {
  await page.emulateMedia({ forcedColors: 'active' })
  await load(page, 'lang=en')
  await page.keyboard.press('r')
  const done = page.locator('main button.primary')
  await expect(done).toHaveText('Done')
  const colors = await done.evaluate((el) => {
    const { color, backgroundColor } = getComputedStyle(el)
    return { color, backgroundColor }
  })
  expect(colors.color).not.toBe(colors.backgroundColor)
  // Chromium paints a system backplate directly behind the caption.
  await expect(done).toHaveCSS('color', await feature(page, 'canvas.cancel').evaluate((el) => getComputedStyle(el).color))
})

test('a focused lightbox control survives idle time and Space opens its flyout', async ({ page }) => {
  await page.clock.install()
  await load(page, 'lang=en')
  const chosen = page.locator('[data-feature="contact.select"][data-focus=true]').first()
  await chosen.focus()
  await page.keyboard.press('f')
  const menu = feature(page, 'lightbox.options')
  await tabTo(page, menu)
  await page.clock.fastForward(3000)
  await expect(page.locator('[data-hud]')).toHaveCSS('opacity', '1')
  await page.keyboard.press('Space')
  await expect(feature(page, 'lightbox.interval')).toBeFocused()
  await expect(feature(page, 'lightbox.loupe')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(menu).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(chosen).toBeFocused()
})

test('the split sheet remembers its opener across the disabled analysis phase', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('r')
  await page.keyboard.press('Escape')
  const split = feature(page, 'inspector.frame.split')
  // Real Studio disables Split while it measures the strip, before the
  // dialog exists. Reproduce that focus loss even with the immediate mock.
  await split.evaluate((button: HTMLButtonElement) => {
    button.addEventListener('click', () => {
      button.disabled = true
      button.disabled = false
    }, { once: true })
  })
  await split.press('Enter')
  await expect(feature(page, 'split.save')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(split).toBeFocused()
})
