import { test, expect } from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
import { feature, click, load, tab, preview, drag } from './helpers'
test('import, convert, adjust, crop and retry a failed TIFF export', async ({ page }) => {
  await load(page, 'empty&fail')
  await page.keyboard.press('Control+i')
  await page.keyboard.press('Control+n')
  await expect(feature(page, 'preview.status')).toContainText('Scan_001')
  const input = feature(page, 'inspector.develop.exposure').locator('input[type=number]')
  await input.fill('1.25')
  await input.press('Enter')
  await expect(input).toHaveValue('1.25')
  await page.keyboard.press('r')
  await feature(page, 'inspector.frame.ratio').selectOption('ratio3x2')
  const handle = page.locator('[data-edge=rt]')
  await drag(page, handle, -55, 46)
  await page.keyboard.press('Enter')
  await expect(feature(page, 'canvas.crop')).toHaveCount(0)
  await page.keyboard.press('Control+Shift+e')
  const dialog = page.getByRole('dialog')
  await click(dialog, 'export.archive')
  await expect(feature(dialog, 'export.depth')).toHaveValue('16')
  await click(dialog, 'export.enqueue')
  await expect(feature(page, 'queue.failed')).toBeVisible()
  await click(page, 'queue.retry')
  await expect(feature(page, 'queue.reveal')).toBeVisible()
  await expect(dialog).toContainText('.tif')
  await click(page, 'queue.clear')
  await expect(feature(page, 'queue.empty')).toBeVisible()
})
test('batch split, template geometry and virtual frame info', async ({ page }) => {
  await load(page)
  const cells = page.locator('[data-feature="contact.select"]')
  await cells.nth(6).click()
  await cells.nth(4).click({ modifiers: ['Control'] })
  await tab(page, 'frame')
  await click(page, 'inspector.frame.split')
  await feature(page, 'split.count').selectOption('3')
  await drag(page, feature(page, 'split.drag').locator('[data-edge=right]'), -21, 0)
  await click(page, 'split.save')
  const dialog = page.getByRole('dialog').last()
  await dialog.locator('input').fill('35mm')
  await dialog.locator('input').press('Enter')
  await expect(feature(page, 'split.templates')).toContainText('35mm')
  await click(page, 'split.create')
  await tab(page, 'info')
  await expect(feature(page, 'inspector.info.virtual')).toBeVisible()
  await expect(page.getByText('已选择 6 张')).toBeVisible()
})
test('heal brush, drag source and mask handles with undo', async ({ page }) => {
  await load(page)
  await page.keyboard.press('q')
  await drag(page, preview(page), 64, -43, 0.4, 0.56)
  await expect(feature(page, 'canvas.spot')).toBeVisible()
  await drag(page, feature(page, 'canvas.source'), 54, 3)
  await click(page, 'heal.delete')
  await expect(feature(page, 'canvas.spot')).toHaveCount(0)
  await page.keyboard.press('Control+z')
  await expect(feature(page, 'canvas.spot')).toBeVisible()
  await page.keyboard.press('Control+Shift+z')
  await expect(feature(page, 'canvas.spot')).toHaveCount(0)
  await click(page, 'inspector.local.add')
  await drag(page, feature(page, 'canvas.mask'), -35, -22)
  await drag(page, feature(page, 'canvas.radius'), 21, -10)
  await expect(feature(page, 'inspector.local.x').locator('input[type=number]')).not.toHaveValue('0.5')
  await page.keyboard.press('Escape')
  await expect(feature(page, 'canvas.mask')).toHaveCount(0)
})
test('keyboard selection, text focus, presets and selective paste', async ({ page }) => {
  await load(page)
  const search = feature(page, 'workspace.search')
  await search.focus()
  await page.keyboard.type('qpr')
  await expect(search).toHaveValue('qpr')
  await search.fill('')
  await search.blur()
  await page.keyboard.press('ArrowRight')
  await expect(feature(page, 'preview.status')).toContainText('002')
  await page.keyboard.press('Shift+ArrowRight')
  await expect(feature(page, 'inspector.multi')).toBeVisible()
  await page.keyboard.press('Control+Shift+s')
  const input = page.getByRole('dialog').locator('input')
  await input.fill('Portrait')
  await input.press('Enter')
  await expect(feature(page, 'preset.choose')).toContainText('Portrait')
  await feature(page, 'preset.choose').selectOption({ index: 2 })
  await page.keyboard.press('Control+Shift+c')
  await page.keyboard.press('Control+Alt+Shift+v')
  await expect(feature(page, 'paste.heal').locator('input')).not.toBeChecked()
  await click(page, 'paste.all')
  await expect(feature(page, 'paste.crop').locator('input')).toBeChecked()
  await page.keyboard.press('Escape')
})
test('5000 frames remain virtual and navigable', async ({ page }) => {
  await load(page, 'large')
  await page.keyboard.press('End')
  await expect(page.locator('[data-feature="contact.select"][aria-pressed=true]')).toBeVisible()
  expect(await page.locator('[data-feature="contact.select"]').count()).toBeLessThan(42)
  await page.keyboard.press('Home')
  await expect(feature(page, 'preview.status')).toContainText('001')
  await page.keyboard.press('z')
  await drag(page, preview(page), 80, 0)
})
test('axe desktop workspace and settings', async ({ page }) => {
  await load(page, 'lang=en')
  for (let i = 0; i < 2; i++) {
    if (i) await page.keyboard.press('Control+,')
    const report = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21aa']).analyze()
    expect(report.violations.map((v) => [v.id, v.nodes.map((n) => n.target).slice(0, 6)])).toEqual([])
  }
})

test('host bootstrap negotiates mock Studio, delivers file-open events and badge after paint', async ({
  page,
}) => {
  await page.addInitScript(() => {
    const bus = new EventTarget()
    const sent: string[] = []
    const send = (data: unknown) => bus.dispatchEvent(new MessageEvent('message', { data }))
    Object.assign(window.chrome ?? (window.chrome = {}), {
      webview: {
        addEventListener: bus.addEventListener.bind(bus),
        postMessage(m: { id: string; method: string; kind: string; event: string }) {
          sent.push(m.method ?? m.event)
          if (m.kind === 'request')
            send({
              v: 1,
              kind: 'response',
              id: m.id,
              ok: true,
              result: m.method === 'studio.hello' ? { capabilities: { studio: false } } : {},
            })
          if (m.event === 'ui.ready' && document.querySelector('main')) {
            send({
              v: 1,
              kind: 'event',
              event: 'host.themeChanged',
              payload: { dark: true, accent: '#8DD7DF' },
            })
            send({
              v: 1,
              kind: 'event',
              event: 'host.openRequested',
              payload: { paths: ['Bridge.nef', 'Example.dng'] },
            })
          }
        },
      },
    })
    Object.assign(window, { sent })
  })
  await page.goto('/')
  await expect(feature(page, 'preview.status')).toContainText('Bridge.nef')
  expect(await page.evaluate(() => Reflect.get(window, 'sent'))).toEqual(
    expect.arrayContaining(['studio.hello', 'host.badge', 'ui.ready']),
  )
})
test('palette, filter, relink and undo roll removal', async ({ page }) => {
  await load(page, 'lang=en')
  await page.keyboard.press('Control+k')
  const input = page.getByRole('dialog').getByRole('searchbox')
  await input.fill('Color label')
  await input.press('Enter')
  await expect(page.getByRole('tab', { name: 'Info' })).toHaveAttribute('aria-selected', 'true')
  await click(page, 'library.missing')
  await click(page, 'library.relink')
  await feature(page, 'library.roll').click({ button: 'right' })
  await click(page, 'library.remove')
  await page.getByRole('dialog').getByRole('button', { name: 'Confirm' }).click()
  await expect(page.locator('[data-feature="library.roll"]')).toHaveCount(3)
  await page.keyboard.press('Control+z')
  await expect(page.locator('[data-feature="library.roll"]')).toHaveCount(4)
  await click(page, 'contact.filter')
  await feature(page, 'contact.min').selectOption('5')
  await page.keyboard.press('Escape')
  await expect(feature(page, 'contact.filter')).toHaveAttribute('aria-pressed', 'true')
})

test('grid reflects editor crop, orientation and the last selective-paste choice', async ({ page }) => {
  await load(page, 'lang=en')
  const cells = page.locator('[data-feature="contact.select"]')
  const dimensions = (index: number) =>
    cells
      .nth(index)
      .locator('canvas')
      .evaluate((c: HTMLCanvasElement) => [c.width, c.height])
  await expect.poll(() => dimensions(0)).toEqual([240, 160])
  await tab(page, 'frame')
  await feature(page, 'inspector.frame.sprockets').locator('input').uncheck()
  await feature(page, 'inspector.frame.ratio').selectOption('square')
  await expect.poll(() => dimensions(0)).toEqual([123, 123])
  await page.keyboard.press('Escape')
  await page.keyboard.press('Control+Shift+c')
  await cells.nth(1).click()
  await page.keyboard.press('Control+Alt+Shift+v')
  await feature(page, 'paste.crop').locator('input').check()
  await page.getByRole('dialog').getByRole('button', { name: 'Paste adjustments', exact: true }).click()
  await expect.poll(() => dimensions(1)).toEqual([123, 123])
  await cells.nth(2).click()
  await page.keyboard.press('Control+Shift+v')
  await expect.poll(() => dimensions(2)).toEqual([123, 123])
  await click(page, 'inspector.frame.clear')
  await page.keyboard.press('Control+]')
  await expect.poll(() => dimensions(2)).toEqual([123, 223])
})

test('WebSocket host receives the ready event and delivers padded binary pixels', async ({ page }) => {
  // Let Playwright stand in for the optional Swift dev host.
  const { makeLibrary, browse } = await import('../src/mock/library')
  const state = browse(makeLibrary(new URLSearchParams()))
  let ready = false
  await page.routeWebSocket('ws://127.0.0.1:54087/bridge', (ws) => {
    ws.onMessage((message) => {
      const m = JSON.parse(message.toString())
      if (m.event === 'ui.ready') ready = true
      if (m.kind !== 'request') return
      ws.send(
        JSON.stringify({
          v: 1,
          kind: 'response',
          id: m.id,
          ok: true,
          result: m.method === 'studio.state' ? state : null,
        }),
      )
      if (m.method !== 'studio.preview') return
      const { revision, purpose } = m.params
      const header = Buffer.from(
        JSON.stringify({
          v: 1,
          kind: 'pixels',
          bufferId: m.id,
          purpose,
          revision,
          width: 1,
          height: 2,
          rowBytes: 8,
          colorSpace: 'srgb',
          format: 'rgba8',
        }),
      )
      const prefix = Buffer.alloc(4)
      prefix.writeUInt32LE(header.byteLength)
      ws.send(
        Buffer.concat([
          prefix,
          header,
          Buffer.from([89, 80, 90, 255, 0, 0, 0, 0, 37, 142, 2, 255, 0, 0, 0, 0]),
        ]),
      )
    })
  })
  await page.goto('/?port=54087')
  const canvas = page.locator('main canvas').first()
  await expect(canvas).toHaveAttribute('width', '1')
  expect(
    await canvas.evaluate((el: HTMLCanvasElement) => [...el.getContext('2d')!.getImageData(0, 1, 1, 1).data]),
  ).toEqual([37, 142, 2, 255])
  await expect.poll(() => ready).toBe(true)
})

test('forced colors keep the focus, selected tab and grading controls distinct', async ({ page }) => {
  await page.emulateMedia({ forcedColors: 'active' })
  await load(page, 'lang=en')
  const selected = page.getByRole('tab', { name: 'Info' })
  await selected.click()
  await page.keyboard.press('r')
  const frame = page.getByRole('tab', { name: 'Frame' })
  await expect(frame).toBeFocused()
  await expect(frame).toHaveCSS('outline-style', 'solid')
  await expect(feature(page, 'inspector.frame.sprockets').locator('input')).toHaveCSS('appearance', 'auto')
  await tab(page, 'color')
  await expect(feature(page, 'inspector.color.shadows')).toHaveCSS('forced-color-adjust', 'none')
  await expect(feature(page, 'preview.status')).toHaveCSS('backdrop-filter', 'none')
})
