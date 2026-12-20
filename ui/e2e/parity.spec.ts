import { test, expect } from '@playwright/test'
import { readFileSync } from 'node:fs'
import { feature, click, load, tab, preview, drag } from './helpers'

// Observe live elements, including transient progress and drawing states. A source
// marker that never makes it to the DOM must not count towards coverage.
test('every inventoried feature reaches the DOM in a user-facing workflow', async ({ page }) => {
  test.setTimeout(120000)
  const inventory: { id: string }[] = JSON.parse(readFileSync('../parity/features.json', 'utf8'))
  const seen = new Set<string>(),
    errors: string[] = []
  page.on('pageerror', (e) => errors.push(e.message))
  await page.addInitScript(() => {
    const ids = new Set<string>()
    const collect = (node: Node) => {
      if (!(node instanceof Element)) return
      if (node.hasAttribute('data-feature')) ids.add(node.getAttribute('data-feature')!)
      node.querySelectorAll('[data-feature]').forEach((el) => ids.add(el.getAttribute('data-feature')!))
    }
    new MutationObserver((records) =>
      records.forEach((r) => {
        if (r.type === 'attributes') collect(r.target)
        else r.addedNodes.forEach(collect)
      }),
    ).observe(document, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ['data-feature'],
    })
    Object.assign(window, { observed: ids })
  })
  const collect = async () => {
    for (const id of await page.evaluate(() =>
      Array.from((window as unknown as Window & { observed: Set<string> }).observed),
    ))
      seen.add(id)
  }
  const key = (v: string) => page.keyboard.press(v)
  const esc = () => key('Escape'),
    use = (id: string) => click(page, id)
  const cells = page.locator('[data-feature="contact.select"]')
  const next = async (q: string) => {
    await collect()
    await load(page, q)
  }
  await load(page, 'missingLUT&warning&update&fail&paused')
  for (const btn of await page.locator('nav button').all()) {
    await btn.click()
    await esc()
  }
  await feature(page, 'library.roll').click({ button: 'right' })
  await esc()
  await use('contact.filter')
  await esc()
  await cells.first().click({ button: 'right' })
  await esc()
  await key('Control+Shift+s')
  await page.getByRole('dialog').locator('input').fill('QA')
  await key('Enter')
  await use('inspector.develop.dmin')
  await preview(page).click({ position: { x: 5, y: 20 } })
  await use('inspector.develop.chart')
  await use('inspector.develop.rotate')
  await use('inspector.develop.calibrate')
  await tab(page, 'color')
  await tab(page, 'frame')
  await use('inspector.frame.flat')
  await tab(page, 'develop')
  await expect(feature(page, 'inspector.develop.stale')).toBeVisible()
  await cells.nth(2).click()
  await expect(feature(page, 'inspector.develop.estimate')).toBeVisible()
  await cells.nth(7).click()
  await expect(feature(page, 'inspector.develop.fallback')).toBeVisible()
  await cells.first().click()
  await tab(page, 'local')
  await use('inspector.local.sample')
  await use('inspector.local.center')
  await use('inspector.local.add')
  await use('heal.detect')
  await preview(page).click()
  await esc()
  await key('ArrowRight')
  await tab(page, 'local')
  await use('heal.infrared')
  await esc()
  await tab(page, 'frame')
  await use('inspector.frame.manual')
  await esc()
  await key('r')
  await esc()
  await key('Control+Alt+l')
  await drag(page, preview(page), 50, 12)
  await key('Control+Shift+c')
  await key('Control+Alt+Shift+v')
  await esc()
  await key('Control+,')
  await page.getByRole('tab').nth(-2).click()
  await page.getByRole('tab').last().click()
  await esc()
  await key('Control+Shift+e')
  await use('export.enqueue')
  await use('queue.resume')
  await expect(feature(page, 'queue.retry')).toBeVisible()
  await use('queue.retry')
  await expect(feature(page, 'queue.reveal')).toBeVisible()
  await use('queue.clear')
  await esc()
  await key('Control+Shift+n')
  await key('Control+.')
  await expect(feature(page, 'batch.progress')).toHaveCount(0)
  await key('Delete')
  await use('library.trash')
  await cells.first().click()
  await cells.first().click({ button: 'right' })
  await use('contact.restore')
  await use('library.missing')
  await expect(feature(page, 'preview.offline')).toBeVisible()
  await feature(page, 'library.roll').click()
  await page.getByRole('button', { name: 'KAM_010.tif', exact: true }).click()
  await cells.nth(6).click()
  await cells.nth(5).click({ modifiers: ['Control'] })
  await use('inspector.frame.split')
  await use('split.create')
  await tab(page, 'info')
  await expect(feature(page, 'inspector.info.virtual')).toBeVisible()
  await feature(page, 'library.roll').click()
  await page.getByRole('button', { name: 'KAM_007.tif', exact: true }).click()
  await tab(page, 'frame')
  await use('inspector.frame.split')
  await esc()
  await next('empty')
  await next('damaged')
  await use('protection.later')
  await next('locked')
  await key('Control+Shift+j')
  await next('invalid&pickerError')
  await key('Control+i')
  await esc()
  await page.locator('nav button').last().click()
  await use('update.check')
  await expect(feature(page, 'update.failed')).toBeVisible()
  await next('current')
  await page.locator('nav button').last().click()
  await use('update.check')
  await expect(feature(page, 'update.current')).toBeVisible()
  await collect()
  expect(errors).toEqual([])
  expect(inventory.map((f) => f.id).filter((id) => !seen.has(id))).toEqual([])
})
