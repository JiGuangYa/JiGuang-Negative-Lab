import { expect, test } from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
import { load, feature, click } from './helpers'

test('caption commands clear the reserved native buttons and each other', async ({ page }) => {
  for (const lang of ['en', 'zh']) {
    await load(page, 'lang=' + lang)
    for (const [width, caption] of [
      [960, 148],
      [1080, 148],
      [1128, 148],
      [1280, 148],
      [1424, 185],
      [1440, 148],
      [1920, 148],
    ]) {
      await page.setViewportSize({ width, height: 800 })
      const result = await page.locator('[data-jnl-titlebar]').evaluate((bar, caption) => {
        document.documentElement.dataset.host = 'true'
        bar.style.paddingRight = caption + 'px'
        const controls = [...bar.querySelectorAll('button,input')].map((el) => el.getBoundingClientRect())
        return {
          overlap: controls.some((b, i) => i > 0 && b.left < controls[i - 1].right - 0.01),
          end: controls.at(-1)!.right,
          height: bar.clientHeight,
        }
      }, caption)
      expect(result.overlap, lang + ' ' + width).toBe(false)
      expect(result.height).toBe(48)
      expect(result.end, lang + ' ' + width).toBeLessThanOrEqual(width - caption)
    }
  }
})

test('ComboBox picker, NumberBox, connected tabs and adaptive glass', async ({ page }) => {
  await load(page, 'lang=en')
  const combo = feature(page, 'inspector.develop.method')
  await expect(combo).toHaveCSS('appearance', 'base-select')
  await combo.focus()
  await page.keyboard.press('Alt+ArrowDown')
  await expect(page.locator('select:open')).toHaveCount(1)
  await expect
    .poll(() => combo.evaluate((el) => getComputedStyle(el, '::picker(select)').backdropFilter))
    .toContain('blur')
  await page.keyboard.press('Escape')
  await expect(page.locator('select:open')).toHaveCount(0)
  const field = feature(page, 'inspector.develop.exposure')
  const value = field.getByRole('spinbutton')
  const prior = await value.inputValue()
  await value.focus()
  await field.getByRole('button').first().click()
  await expect(value).not.toHaveValue(prior)
  await click(page, 'inspector.develop')
  await page.keyboard.press('ArrowRight')
  await expect(feature(page, 'inspector.color')).toBeFocused()
  await page.keyboard.press('z')
  await expect.poll(() => page.locator('main [data-luma]:not([data-luma=stage])').count()).toBeGreaterThan(0)
})

test('light and dark accessibility in onboarding, export and update', async ({ page }) => {
  for (const q of [
    'theme=light',
    'strip',
    'zoom',
    'color',
    'crop',
    'mask',
    'split',
    'queue',
    'palette',
    'empty&theme=light',
    'export',
    'update&theme=light',
    'settings&theme=light',
  ]) {
    await load(page, 'lang=en&' + q)
    const report = await new AxeBuilder({ page }).analyze()
    expect(
      report.violations.map((v) => [v.id, v.nodes.map((n) => [n.target, n.failureSummary])]),
      q,
    ).toEqual([])
  }
})

test('filmstrip counter stays on one line and reduced motion covers the HUD and controls', async ({
  page,
}) => {
  await page.emulateMedia({ reducedMotion: 'reduce' })
  await page.setViewportSize({ width: 1024, height: 640 })
  await load(page, 'strip&large')
  const counter = page.locator('section > .floating > output')
  await expect(counter).toHaveText('1 / 5000')
  await expect(counter).toHaveCSS('height', '16px')
  await expect(feature(page, 'preview.status')).toHaveCSS('animation-name', 'none')
  await expect(feature(page, 'inspector.develop')).toHaveCSS('transition-duration', '0s')
  await expect(feature(page, 'preview.hud.rating')).toBeInViewport()
})

test('keyboard users can page through the read-only shortcuts dialog', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+/')
  const dialog = page.getByRole('dialog')
  const viewport = dialog.locator('[tabindex="0"]')
  await expect(viewport).toBeVisible()
  await page.keyboard.press('Tab')
  await expect(viewport).toBeFocused()
  await page.keyboard.press('PageDown')
  await expect.poll(() => viewport.evaluate((element) => element.scrollTop)).toBeGreaterThan(0)
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
})

test('command hints, menu toggles and keyboard context actions stay inside the window', async ({ page }) => {
  await load(page, 'lang=en')
  const tip = page.getByRole('tooltip')
  const queue = feature(page, 'queue.show')
  await queue.hover()
  await expect(tip).toContainText('Ctrl+Shift+J')
  await expect(tip).toBeInViewport({ ratio: 1 })
  await page.keyboard.press('Escape')
  await expect(tip).toHaveCount(0)
  const menu = page.locator('nav button').first()
  await menu.click()
  await expect(menu).toHaveAttribute('aria-expanded', 'true')
  await menu.click()
  await expect(menu).toHaveAttribute('aria-expanded', 'false')
  await click(page, 'inspector.develop')
  await page.keyboard.press('End')
  await expect(feature(page, 'inspector.info')).toBeFocused()
  await page.keyboard.press('Home')
  await expect(feature(page, 'inspector.develop')).toBeFocused()
  const cell = feature(page, 'contact.select')
  await cell.press('Shift+F10')
  await expect(page.locator('.acrylic[role=group]')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(cell).toBeFocused()
  await page.keyboard.press('Control+k')
  await page.getByRole('dialog').getByRole('searchbox').fill('xxxxx-no-command')
  await expect(page.getByRole('status').filter({ hasText: 'No matching commands' })).toBeVisible()
})
