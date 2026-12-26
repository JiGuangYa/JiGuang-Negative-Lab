import AxeBuilder from '@axe-core/playwright'
import { test, expect } from '@playwright/test'
import { load, tab, click, feature, preview, drag, shot } from './helpers'
for (const [width, height] of [
  [1440, 900],
  [1920, 1080],
])
  for (const theme of ['dark', 'light']) {
    test('@screenshots ' + width + ' ' + theme, async ({ page }) => {
      test.setTimeout(120000)
      await page.setViewportSize({ width, height })
      const q = 'theme=' + theme,
        save = async (key: string) => {
          await shot(page, width + '-' + theme + '-' + key)
          const { violations } = await new AxeBuilder({ page }).analyze()
          expect
            .soft(
              violations.map((v) => [v.id, v.nodes.map((n) => n.target)]),
              key,
            )
            .toEqual([])
        }
      await load(page, q + '&empty')
      await save('empty')
      await load(page, q)
      await save('develop')
      await page.keyboard.press('Control+Alt+f')
      await save('filmstrip')
      await page.keyboard.press('Control+Alt+f')
      await page.keyboard.press('Control+Alt+i')
      await drag(page, page.locator('[data-feature="workspace.resize"]').nth(1), 308, 0)
      await expect
        .poll(() => feature(page, 'contact.grid').evaluate((el) => el.clientWidth))
        .toBeGreaterThan(500)
      await expect(page.locator('[data-feature="contact.grid"] canvas:not([width])')).toHaveCount(0)
      await save('contact')
      // The window remembers its panes, after a moment.
      await page.keyboard.press('Control+Alt+i')
      await page.waitForTimeout(600)
      await load(page, q)
      await page.keyboard.press('z')
      await save('hud')
      await page.keyboard.press('z')
      for (const name of ['color', 'local', 'frame', 'info']) {
        await tab(page, name)
        await save(name)
      }
      await page.keyboard.press('r')
      await feature(page, 'inspector.frame.ratio').selectOption('ratio16x9')
      await save('crop')
      await page.keyboard.press('q')
      await drag(page, preview(page), 48, 18, 0.44, 0.54)
      await save('heal')
      await click(page, 'inspector.local.add')
      await save('mask')
      await page.keyboard.press('Escape')
      await page
        .locator('[data-feature="contact.select"]')
        .nth(3)
        .click({ modifiers: ['Shift'] })
      await page.keyboard.press('Control+Shift+e')
      await save('export')
      await click(page, 'export.enqueue')
      await click(page, 'queue.show')
      await feature(page, 'queue.reveal').waitFor()
      await save('queue')
      await page.keyboard.press('Escape')
      await page.locator('[data-feature="contact.select"]').nth(6).click()
      await tab(page, 'frame')
      await click(page, 'inspector.frame.split')
      await save('split')
      await page.keyboard.press('Escape')
      await page.keyboard.press('Control+,')
      await save('settings')
      await page.keyboard.press('Escape')
      await page.keyboard.press('Control+/')
      await save('shortcuts')
      await load(page, q + '&update')
      await save('update')
    })
  }
