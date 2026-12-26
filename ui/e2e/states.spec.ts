import { test, expect } from '@playwright/test'

// Every state the mock can start in opens without a script error, its menus
// open, and no control is without a name.
const states = ['empty', '', 'large', 'locked', 'missingLUT', 'strip', 'zoom', 'color', 'crop', 'mask', 'updated', 'update',
  'updating', 'warning', 'damaged', 'unsaved', 'fullDisk', 'fail', 'sharing=5', 'slow=20', 'tilt=10']
const parts = 3
for (let part = 0; part < parts; part++)
  test(`every state opens with its menus, part ${part + 1}`, async ({ page }) => {
    const errors: string[] = []
    let state = ''
    page.on('pageerror', (e) => errors.push(`${state}: ${e.message}`))
    page.on('console', (m) => { if (m.type() === 'error') errors.push(`${state}: ${m.text()}`) })
    for (state of states.filter((_, i) => i % parts === part)) {
      await page.goto('/?mock=1&lang=en&' + state)
      await expect(page.locator('[data-feature="workspace.search"]')).toBeVisible()
      // Some states open a sheet by themselves, such as the release notes.
      if (await page.locator('dialog[open]').count()) {
        await page.keyboard.press('Escape')
        await expect(page.locator('dialog[open]')).toHaveCount(0)
      }
      const unnamed = (selector: string) => page.locator(selector).evaluateAll((all) =>
        all.filter((x) => (x as HTMLElement).checkVisibility() && !x.getAttribute('aria-label') && !x.getAttribute('title') && !x.textContent?.trim())
          .map((x) => x.getAttribute('data-feature') ?? x.outerHTML.slice(0, 120)))
      expect(await unnamed('button,[role="button"],[role="tab"],a'), state).toEqual([])
      const menus = page.locator('nav button')
      await menus.first().click()
      for (let i = 0; i < await menus.count() && i < 7; i++) {
        await menus.nth(i).hover()
        await expect(page.locator('.acrylic[role="menu"]:not([data-submenu])')).toBeVisible()
        expect(await unnamed('.acrylic[role="menu"] button'), `${state}, menu ${i}`).toEqual([])
      }
    }
    expect(errors).toEqual([])
  })
