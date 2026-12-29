import { expect, test, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import { feature, submenu } from '../e2e/helpers'
import type { SecondDisplayState } from '../src/bridge/generated/studio'
import { executable, negative, photo, project, run, sandbox, tiltedNegative, windows } from './host'

test.skip(!windows, 'The Win32 host supplies the monitor list and owns the WebView2 popup.')

const layouts = { single: 1, wall: 2, scaled: 3, moved: 4, projector: 5, reconnected: 6 }
function native(pid: number, action?: keyof typeof layouts | 'close') {
  const args = action === 'close' ? ['-Close'] : action ? ['-Layout', String(layouts[action])] : []
  return Number(execFileSync('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', join(project, 'ui/e2e-real/display-window.ps1'),
    '-ProcessId', String(pid), ...args,
  ], { env: { ...process.env, JNL_TEST_EXE: executable }, windowsHide: true, timeout: 15000 }))
}

declare global {
  interface Window {
    displayTest: { state?: SecondDisplayState; selected?: string; attempts: number; view?: Window | null; key?: boolean }
  }
}

// Keep the actual WindowProxy returned to React. Some runtimes do not expose
// the new target as a Playwright popup. Never probe by opening another one.
async function observe(page: Page) {
  await page.evaluate(() => {
    const probe: Window['displayTest'] = window.displayTest = { attempts: 0 }
    const open = window.open.bind(window)
    window.open = (...args) => {
      const view = open(...args)
      if (args[1] === 'jnl-second-display') {
        probe.attempts++
        probe.view = view
      }
      return view
    }
    window.addEventListener('keydown', (e) => {
      if (e.ctrlKey && e.shiftKey && e.key.toLowerCase() === 'd') probe.key = e.defaultPrevented
    })
    window.chrome!.webview!.addEventListener('message', ({ data }) => {
      const state = data.event === 'studio.delta' ? data.payload.state : data.event === 'studio.state' ? data.payload : undefined
      if (state) {
        probe.selected = state.selectedAssetID
        probe.state = state.secondDisplay
      }
    })
  })
}

const state = (page: Page) => page.evaluate(() => window.displayTest.state)
const toggle = async (page: Page) => {
  await page.evaluate(() => { delete window.displayTest.key })
  await page.keyboard.press('Control+Shift+d')
  expect(await page.evaluate(() => window.displayTest.key), 'Workspace consumed Ctrl+Shift+D').toBe(true)
}

async function readPhoto(page: Page) {
  return page.evaluate(() => {
    const { view, attempts, state, selected } = window.displayTest
    if (!view || view.closed) return { attempts, closed: view?.closed, isOpen: state?.isOpen }
    const canvases = [...view.document.querySelectorAll<HTMLCanvasElement>('canvas[data-second]')]
    return {
      attempts, selected, title: view.document.title, width: view.innerWidth, height: view.innerHeight, scale: view.devicePixelRatio,
      photos: canvases.map((c) => {
        // The old pixels may still be there after a selection change. Sample
        // the actual rendered ramp and wait for this scan's full dimensions.
        if (c.width <= 1) return { painted: false }
        const pixels = c.getContext('2d')!.getImageData(0, Math.floor(c.height / 2), c.width, 1).data
        const red = pixels.filter((_, i) => i % 4 === 0)
        return {
          id: c.dataset.second, name: c.getAttribute('aria-label'), width: c.width,
          painted: c.clientWidth > 0 && c.clientHeight > 0 && pixels[3] === 255 && Math.max(...red) - Math.min(...red) > 10,
          caption: c.parentElement?.querySelector('figcaption')?.textContent,
        }
      }),
    }
  })
}

async function menu(page: Page, id: string) {
  await page.locator('nav button').nth(2).click()
  await submenu(page, 'secondDisplay').click()
  return feature(page.locator('[role=menu]'), 'second-display.' + id)
}

test('the packaged photo window follows Studio through placement, comparison, hotplug and reopen', async () => {
  const root = sandbox()
  const a = '01-negative.bmp', b = '02-tilted-negative.bmp'
  await run(root, [[negative(root, 640, 400), tiltedNegative(root, 8)]], async (page, pid) => {
    await observe(page)
    await page.keyboard.press('Control+i')
    await expect(feature(page, 'preview.status')).toContainText(a)
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await expect.poll(() => state(page)).toBeDefined()
    const available = (await state(page))!.displays.length
    console.log('Native destinations outside workspace:', available)
    const layout = async (name: keyof typeof layouts, ids: string[]) => {
      native(pid, name)
      await expect.poll(async () => (await state(page))?.displays.map((x) => x.id)).toEqual(ids)
    }
    const closed = async () => {
      await expect.poll(() => state(page)).toMatchObject({ isOpen: false, photos: [] })
      await expect.poll(() => readPhoto(page)).toMatchObject({ closed: true })
      await expect.poll(() => native(pid)).toBe(0)
    }
    const showing = async (name: string, extra = {}) => {
      await expect.poll(() => readPhoto(page)).toMatchObject({
        title: 'Second display', ...extra, photos: [{ name, painted: true, width: name === a ? 640 : 1200 }],
      })
    }

    // On a one-monitor runner this is the physical layout. Never use a real
    // extra monitor for the rest of the test, even when one happens to exist.
    if (available) await layout('single', [])
    await toggle(page)
    const reason = 'Connect another display to use this.'
    await expect(page.getByText(reason, { exact: true })).toBeVisible()
    const row = await menu(page, 'window')
    await expect(row).toBeDisabled()
    await expect(row).toHaveAttribute('data-tip', reason)
    await page.keyboard.press('Escape')
    await expect(page.locator('[role=menu]')).toHaveCount(0)
    expect(await readPhoto(page)).toMatchObject({ attempts: 0, isOpen: false })
    expect(native(pid)).toBe(0)

    await layout('wall', ['wall'])
    await toggle(page)
    try {
      await expect.poll(() => state(page)).toMatchObject({ isOpen: true, displayID: 'wall' })
      await showing(a, { width: 960, height: 640, scale: 1 })
    } finally {
      console.log('First open', { nativeWindows: native(pid), cdpPages: page.context().pages().length, ...await readPhoto(page) })
    }
    expect(native(pid)).toBe(1)
    const first = (await state(page))!.photos[0]
    await photo(page, b).click()
    await showing(b)
    const next = (await state(page))!.photos[0]
    expect(next).not.toBe(first)
    await (await menu(page, 'lock')).click()
    await expect.poll(() => state(page)).toMatchObject({ isLocked: true, photos: [next] })
    await photo(page, a).click()
    await showing(b, { selected: first })
    await (await menu(page, 'lock')).click()
    await showing(a)
    await (await menu(page, 'comparison')).click()
    await expect.poll(() => readPhoto(page)).toMatchObject({ photos: [
      { id: first + ':original', caption: 'Original', painted: true },
      { id: first + ':current', painted: true },
    ] })
    await (await menu(page, 'lightbox')).click()
    await photo(page, b).click({ modifiers: ['Shift'] })
    await expect.poll(() => readPhoto(page)).toMatchObject({ photos: [
      { id: first + ':current', caption: expect.stringContaining(a), painted: true, width: 640 },
      { id: next + ':current', caption: expect.stringContaining(b), painted: true, width: 1200 },
    ] })
    await photo(page, a).click()
    await (await menu(page, 'photo')).click()
    await showing(a)

    await layout('scaled', ['wall'])
    await showing(a, { width: 800, height: 600, scale: 1.25, attempts: 1 })
    expect(native(pid)).toBe(1)
    await layout('moved', ['desk'])
    await expect.poll(() => state(page)).toMatchObject({ displayID: 'desk', isOpen: true })
    await showing(a, { width: 800, height: 600, scale: 1, attempts: 1 })
    expect(native(pid)).toBe(1)
    await layout('wall', ['wall'])
    await showing(a, { width: 960, height: 640, attempts: 1 })
    await layout('projector', ['other'])
    await closed()
    await layout('reconnected', ['other', 'wall'])
    await expect.poll(() => state(page)).toMatchObject({ displayID: 'wall', isOpen: true })
    await showing(a, { width: 960, attempts: 2 })
    native(pid, 'close')
    await closed()
    await layout('single', [])
    await layout('reconnected', ['other', 'wall'])
    expect(await state(page)).toMatchObject({ displayID: 'wall', isOpen: false })

    await toggle(page)
    await showing(a, { width: 960, attempts: 3 })
    // Deliver both shortcuts in one turn. A CDP round trip between them can
    // let Studio's ordinary publication timer hide a missed close.
    const handled = await page.evaluate(() => [1, 2].map(() => {
      const key = { key: 'D', code: 'KeyD', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true }
      const consumed = !document.body.dispatchEvent(new KeyboardEvent('keydown', key))
      document.body.dispatchEvent(new KeyboardEvent('keyup', key))
      return consumed
    }))
    expect(handled).toEqual([true, true])
    try {
      await showing(a, { width: 960, attempts: 4 })
    } finally {
      console.log('Rapid reopen', { nativeWindows: native(pid), ...await readPhoto(page) })
    }
    expect(native(pid)).toBe(1)
    await toggle(page)
    await closed()
  }, [], 'displays')
})
