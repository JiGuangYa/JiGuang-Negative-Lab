import { expect, test } from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
import { load, feature, click, drag } from './helpers'

test('caption commands clear the reserved native buttons and each other', async ({ page }) => {
  for (const lang of ['en', 'zh']) {
    await load(page, 'lang=' + lang)
    for (const [width, caption] of [
      [960, 148],
      [1031, 148],
      [1080, 148],
      [1128, 148],
      [1181, 148],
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

test('ComboBox picker, NumberBox, connected tabs and one command bar', async ({ page }) => {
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
  // The commands over the photo are one Acrylic bar with Fluent corners.
  const bar = page.locator('main .commandbar')
  await expect(bar).toHaveCount(1)
  await expect(bar).toHaveCSS('border-radius', '8px')
  await expect(bar).toHaveCSS('backdrop-filter', /blur/)
  await expect(feature(page, 'preview.hud.next')).toHaveCSS('border-radius', '4px')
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
  const counter = page.locator('section > div > output')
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
  await expect(page.getByRole('status').filter({ hasText: 'Nothing found' })).toBeVisible()
})

test('empty roll offers an import and only file drags display the drop target', async ({ page }) => {
  await load(page, 'lang=en&empty')
  await expect(feature(page, 'preview.welcome')).toBeVisible()
  await expect(feature(page.locator('main'), 'shell.import')).toBeEnabled()
  await expect(feature(page, 'contact.grid')).toHaveCount(0)
  const text = await page.evaluateHandle(() => {
    const transfer = new DataTransfer()
    transfer.setData('text/plain', 'untrusted text')
    return transfer
  })
  const main = page.locator('main')
  const drop = page.getByRole('status').filter({ hasText: /drop/i })
  await main.dispatchEvent('dragover', { dataTransfer: text })
  await expect(drop).toHaveCount(0)
  const files = await page.evaluateHandle(() => {
    const transfer = new DataTransfer()
    transfer.items.add(new File([''], 'film.tif'))
    return transfer
  })
  await main.dispatchEvent('dragover', { dataTransfer: files })
  await expect(drop).toHaveCount(1)
  await expect(feature(page, 'preview.welcome').getByRole('status')).toHaveText('Drop files or folders')
  await main.dispatchEvent('dragleave', { dataTransfer: files })
  await expect(drop).toHaveCount(0)
  await expect(feature(page, 'preview.welcome')).toHaveText('Import a roll')

  // A solid selection fill can cover a heading that is still in the DOM.
  const overlay = page.locator('[data-drop-overlay]')
  await page.emulateMedia({ forcedColors: 'active' })
  await main.dispatchEvent('dragover', { dataTransfer: files })
  // Forced colors uses the system Canvas RGB with zero alpha.
  const transparent = /^rgba\(\d+, \d+, \d+, 0\)$/
  await expect(overlay).toHaveCSS('background-color', transparent)
  await expect(overlay).toHaveCSS('border-top-style', 'solid')
  await main.dispatchEvent('dragleave', { dataTransfer: files })
  await page.emulateMedia({ forcedColors: 'none' })
  await page.keyboard.press('Control+,')
  await feature(page, 'settings.appearance').selectOption('contrast')
  await page.keyboard.press('Escape')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'contrast')
  await main.dispatchEvent('dragover', { dataTransfer: files })
  await expect(overlay).toHaveCSS('background-color', transparent)
  await expect(overlay).toHaveCSS('border-top-style', 'solid')
})

test('a failed preview stays recoverable after the error dialog closes', async ({ page }) => {
  await page.addInitScript(() => {
    const post = Worker.prototype.postMessage
    let stopped = false
    Worker.prototype.postMessage = function (
      this: Worker,
      message: { request?: { purpose: string }; key: string },
    ) {
      if (stopped || message.request?.purpose !== 'preview') return post.call(this, message, {})
      stopped = true
      queueMicrotask(() =>
        this.dispatchEvent(
          new MessageEvent('message', {
            data: { id: message.key, error: 'Device unavailable' },
          }),
        ),
      )
    }
  })
  await page.goto('/?mock=1&lang=en')
  await expect(feature(page, 'workspace.alert')).toContainText('Device unavailable')
  await page.keyboard.press('Escape')
  const retry = page.getByRole('button', { name: 'Try again' })
  await retry.click()
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  await expect(retry).toHaveCount(0)
  await expect(page.locator('main canvas').first()).toBeVisible()
})

test('a small thumbnail shows its rating beside the star, not under it', async ({ page }) => {
  await load(page)
  await page.keyboard.press('Control+Alt+i')
  await drag(page, page.locator('[data-feature="workspace.resize"]').nth(1), 308, 0)
  const caption = page.locator('[data-feature="contact.select"]').first().locator('span[title]').last()
  const count = caption.locator('span'), star = caption.locator('svg').first()
  await expect(count).toHaveText('4')
  await expect(count).toBeVisible()
  const [number, mark] = [(await count.boundingBox())!, (await star.boundingBox())!]
  expect(number.width).toBeGreaterThan(4)
  expect(number.x + number.width).toBeLessThanOrEqual(mark.x)
})
