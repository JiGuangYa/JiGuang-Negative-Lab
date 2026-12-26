import { test, expect } from '@playwright/test'
const states = ['empty', '', 'large', 'locked', 'missingLUT', 'strip', 'zoom', 'color', 'crop', 'mask', 'updated', 'update', 'updating', 'warning', 'damaged', 'unsaved', 'fullDisk', 'fail', 'sharing=5', 'slow=20', 'tilt=10']
test('revui state crawler', async ({ page }) => {
  const errors: string[] = []
  await page.addInitScript(() => {
    const out: string[] = []
    Object.assign(window, { __crawlErrors: out })
    addEventListener('error', e => out.push('error:' + (e.error?.stack || e.message)))
    addEventListener('unhandledrejection', e => out.push('rejection:' + String(e.reason)))
  })
  page.on('pageerror', e => errors.push('pageerror:' + e.message))
  page.on('console', m => { if (m.type() === 'error') errors.push('console:' + m.text()) })
  const findings: { state: string; issue: string }[] = []
  for (const state of states) {
    await page.goto('/?mock=1&lang=en&' + state)
    await expect(page.locator('[data-feature="workspace.search"]')).toBeVisible()
    await page.waitForTimeout(120)
    // Some startup states intentionally open a sheet, such as release notes.
    // The crawler closes that sheet before walking the command bar.
    if (await page.locator('dialog[open]').count()) {
      await page.keyboard.press('Escape')
      await expect(page.locator('dialog[open]')).toHaveCount(0)
    }
    const result = await page.evaluate(() => {
      const out: any[] = []
      const visible = (el: Element) => { const r = (el as HTMLElement).getBoundingClientRect(), s = getComputedStyle(el as HTMLElement); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none' }
      for (const el of [...document.querySelectorAll('button,[role="button"],input,select,[role="tab"],a')]) {
        if (!visible(el)) continue
        const r = (el as HTMLElement).getBoundingClientRect()
        const name = (el as HTMLElement).getAttribute('aria-label') || (el.textContent || '').trim()
        if (!name && el.tagName !== 'INPUT') out.push({ type: 'unnamed', tag: el.tagName, feature: el.getAttribute('data-feature') })
        if (r.width < 24 || r.height < 24) out.push({ type: 'small', feature: el.getAttribute('data-feature'), tag: el.tagName, w: r.width, h: r.height })
        if (r.right > innerWidth + 1 || r.bottom > innerHeight + 1 || r.left < -1 || r.top < -1) out.push({ type: 'offscreen', feature: el.getAttribute('data-feature'), tag: el.tagName, rect: [r.x,r.y,r.width,r.height] })
      }
      return { out, focus: document.activeElement?.tagName + ':' + (document.activeElement as HTMLElement)?.getAttribute('data-feature') }
    })
    for (const x of result.out) findings.push({ state, issue: JSON.stringify(x) })
    await page.locator('nav button').first().click()
    for (let i = 0; i < 7; i++) {
      await page.locator('nav button').nth(i).hover()
      const menu = page.locator('.acrylic[role="menu"]:not([data-submenu])')
      await expect(menu).toBeVisible()
      const enabled = await menu.locator('button:enabled').evaluateAll(xs => xs.map(x => ({ feature: x.getAttribute('data-feature'), name: x.getAttribute('aria-label') || x.textContent?.trim() })))
      for (const x of enabled) if (!x.name) findings.push({ state, issue: 'enabled menu control without name ' + JSON.stringify(x) })
    }
  }
  const injected = await page.evaluate(() => (window as any).__crawlErrors || [])
  console.log('crawler findings', findings.slice(0, 100), 'count', findings.length)
  expect([...errors, ...injected], JSON.stringify({ errors, injected, findings: findings.slice(0, 80) })).toEqual([])
})
