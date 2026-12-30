import { chromium, expect, test, type Browser, type Page } from '@playwright/test'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { createServer } from 'node:net'
import { join, resolve } from 'node:path'
import { homedir, tmpdir } from 'node:os'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { setTimeout as delay } from 'node:timers/promises'
import { click, feature } from '../e2e/helpers'

export const windows = process.platform === 'win32'
export const project = resolve('..')
export const executable = join(
  project,
  '.build',
  windows ? 'windows/stage/JiGuangNegativeLabWindows.exe' : 'release/jnl-devhost',
)
declare global {
  interface Window {
    observedFeatures: Set<string>
  }
}
const suite = (root: string) => 'jnl.real.' + root.split('jnl-real-').at(-1)
const roots: string[] = []
// Tests restart the app on the same settings, so these go when all is done.
process.once('exit', () => {
  const names = roots.map(suite)
  if (windows) for (const name of names) rmSync(join(process.env.APPDATA ?? tmpdir(), name + '.plist'), { force: true })
  else if (process.platform === 'darwin' && names.length) {
    for (const name of names) spawnSync('defaults', ['delete', name])
    // macOS writes an empty file a moment later.
    spawnSync('sleep', ['1'])
    for (const name of names) rmSync(join(homedir(), 'Library/Preferences', name + '.plist'), { force: true })
  }
})
export function sandbox() {
  const root = mkdtempSync(join(process.env.JNL_TEST_ROOT || tmpdir(), 'jnl-real-'))
  roots.push(root)
  mkdirSync(join(root, 'exports'))
  return root
}

// A bordered colour negative with a continuous density ramp in both axes.
// Use four-pixel-aligned rows to avoid BMP scan-line padding.
/** A picture file; `light` tells how much of the lamp comes through at a point. */
function bitmap(file: string, width: number, height: number, light: (x: number, y: number) => number) {
  const image = Buffer.alloc(54 + width * height * 3)
  image.write('BM')
  for (const [offset, value] of [
    [2, image.length],
    [10, 54],
    [14, 40],
    [18, width],
    [22, height],
    [26, 1],
    [28, 24],
  ])
    image.writeUInt32LE(value, offset)
  let i = 54
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const k = light(x, y)
      image[i++] = 100 * k
      image[i++] = 160 * k
      image[i++] = 242 * k
    }
  }
  writeFileSync(file, image)
  return file
}

export function negative(root: string, width = 1200, height = 800, frames = 1, border = frames > 1 ? 0.1 : 0.05) {
  const frameWidth = width / frames
  return bitmap(join(root, '01-negative.bmp'), width, height, (x, y) => {
    const v = (x % frameWidth) / frameWidth,
      u = y / height
    return Math.min(u, v, 1 - u, 1 - v) < border ? 1 : 0.06 + 0.8 * (v * 0.65 + u * 0.35)
  })
}

/** Film that lies askew under the camera, clockwise by so many degrees: a
 *  frame of 840 × 560 pixels in the middle and clear film around it. */
export function tiltedNegative(root: string, degrees: number) {
  const angle = (degrees * Math.PI) / 180
  return bitmap(join(root, '02-tilted-negative.bmp'), 1200, 800, (x, y) => {
    // Rows of a bitmap run from the bottom up.
    const dx = x + 0.5 - 600, dy = 400 - (y + 0.5),
      u = (dx * Math.cos(angle) + dy * Math.sin(angle)) / 840 + 0.5,
      v = (dy * Math.cos(angle) - dx * Math.sin(angle)) / 560 + 0.5
    if (u < 0 || u > 1 || v < 0 || v > 1) return 1
    const house = u > 0.2 && u < 0.45 && v > 0.4 && v < 0.75
    return house ? 0.5 : v < 0.6 ? 0.08 + 0.12 * v : 0.3 - 0.1 * u
  })
}

async function freePort() {
  const server = createServer().listen(0, '127.0.0.1')
  await once(server, 'listening')
  const address = server.address()
  server.close()
  await once(server, 'close')
  if (!address || typeof address === 'string') throw Error('No loopback port')
  return address.port
}

export async function run(
  root: string,
  imports: string[][],
  body: (page: Page, pid: number) => Promise<void>,
  files: string[] = [],
  provider?: 'infrared' | 'updates' | 'pixelURL' | 'slowDecode' | 'displays',
) {
  const port = await freePort()
  const child = spawn(executable, [windows ? '--devtools' : String(port), ...files], {
    env: {
      ...process.env,
      JNL_LIBRARY_PATH: join(root, 'library.json'),
      JNL_PRESETS_PATH: join(root, 'presets.json'),
      JNL_FILM_STRIP_TEMPLATES_PATH: join(root, 'templates.json'),
      JNL_SCAN_RIGS_PATH: join(root, 'scan-rigs.json'),
      JNL_COLOR_LOOKS_PATH: join(root, 'looks.json'),
      JNL_SMART_ALBUMS_PATH: join(root, 'albums.json'),
      JNL_PHOTO_ALBUMS_PATH: join(root, 'photo-albums.json'),
      JNL_EXPORT_QUEUE_PATH: join(root, 'queue.json'),
      JNL_EXPORT_DESTINATION_PATH: join(root, 'exports'),
      JNL_DEFAULTS_SUITE: suite(root),
      JNL_E2E: '1',
      JNL_E2E_PROVIDER: provider,
      ...(provider === 'displays' && { JNL_REVIEW_SCALE: '100', JNL_REVIEW_LANGUAGE: 'en' }),
      JNL_E2E_PORT: String(port),
      JNL_E2E_PICKERS: JSON.stringify({
        import: imports,
        template: [[join(root, 'portable.jnltemplate.json')]],
        saveTemplate: [[join(root, 'portable.jnltemplate.json')]],
        preset: [[join(root, 'portable.jnlpreset.json')]],
        savePreset: [[join(root, 'portable.jnlpreset.json')]],
        cube: [[join(root, 'proof.cube')]],
        saveSheet: [[join(root, 'sheet.pdf')]],
        saveAlbum: [[join(root, 'album.html')]],
        saveCard: [[join(root, 'recipe.jpg')]],
        recipe: [[join(root, 'recipe.jpg')]],
        log: [[join(root, 'log.csv')]],
        saveLog: [[join(root, 'log.csv')]],
        flat: [[join(root, existsSync(join(root, 'flat.tif')) ? 'flat.tif' : 'light.bmp')]],
        folder: [[join(root, 'exports')]],
        watch: [[join(root, 'capture')]],
      }),
      WEBVIEW2_USER_DATA_FOLDER: join(root, 'webview-' + port),
      WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:
        '--remote-debugging-port=' +
        port +
        ' --remote-debugging-address=127.0.0.1 --disable-backgrounding-occluded-windows',
    },
  })
  let log = '',
    stderr = '',
    browser: Browser | undefined,
    page: Page | undefined
  let stage = 'studio startup'
  let watchdog: NodeJS.Timeout | undefined
  const diagnostics = () => ({
    stage,
    pageClosed: page?.isClosed(),
    browserConnected: browser?.isConnected(),
    exitCode: child.exitCode,
    lastMarker: stderr.match(/^exit: .+$/gm)?.at(-1) ?? 'no exit marker',
  })
  const errors: string[] = []
  child.stdout.on('data', (data) => (log += data))
  child.stderr.on('data', (data) => {
    stderr += data
    log += data
  })
  const ended = once(child, 'exit')
  try {
    // The first WebView2 of a fresh build machine can take half a minute to start.
    const started = Date.now()
    for (;;) {
      if (child.exitCode !== null) throw Error('Studio exited with ' + child.exitCode)
      if (
        windows
          ? await fetch('http://127.0.0.1:' + port + '/json/version').then(
              (r) => r.ok,
              () => false,
            )
          : log.includes('/bridge')
      )
        break
      if (Date.now() - started > (windows ? 90000 : 25000)) throw Error('Studio did not open its page in time')
      await delay(100)
    }
    const waited = Date.now() - started
    if (waited > 10000) console.log('Studio took ' + Math.round(waited / 1000) + ' s to open its page')
    if (windows) {
      browser = await chromium.connectOverCDP('http://127.0.0.1:' + port)
      const context = browser.contexts()[0]
      page = context.pages()[0] ?? (await context.waitForEvent('page', { timeout: 10000 }))
    } else {
      browser = await chromium.launch({ headless: true })
      page = await browser.newPage({ viewport: { width: 1440, height: 900 } })
    }
    page.setDefaultTimeout(10000)
    page.on('pageerror', (error) => errors.push(error.stack ?? error.message))
    // Observe even a transient busy state during a fast local export.
    const coverage = process.env.JNL_FEATURE_COVERAGE === '1'
    if (coverage || provider === 'updates') {
      const observe = () => {
        if (window.observedFeatures) return
        const seen = (window.observedFeatures = new Set<string>())
        const visit = (el: Element) => {
          const feature = el.getAttribute('data-feature')
          if (feature) seen.add(feature)
        }
        document.querySelectorAll('[data-feature]').forEach(visit)
        new MutationObserver((changes) => {
          for (const change of changes) {
            if (change.type === 'attributes' && change.target instanceof Element) visit(change.target)
            for (const el of change.addedNodes) {
              if (!(el instanceof Element)) continue
              visit(el)
              el.querySelectorAll('[data-feature]').forEach(visit)
            }
          }
        }).observe(document, {
          subtree: true,
          childList: true,
          attributes: true,
          attributeFilter: ['data-feature'],
        })
      }
      await page.addInitScript(observe)
      if (windows) {
        // CDP can attach to about:blank just before the native navigation.
        await page.waitForURL('https://app.jnl.local/**', { waitUntil: 'domcontentloaded' })
        await page.evaluate(observe)
      }
    }
    // Exercise the English presentation with a real Studio on the dev host.
    if (!windows) await page.goto('http://127.0.0.1:4297/?port=' + port + '&lang=en')
    if (provider === 'slowDecode') {
      const phase = page.locator('[role=status][data-phase=preview]')
      await expect(phase).toBeVisible()
      await expect(page.getByRole('progressbar')).toBeVisible()
      if (windows && process.env.JNL_CAPTURE_STARTUP) {
        const { execFileSync } = await import('node:child_process')
        execFileSync(join(project, '.build/windows/capture.exe'), [String(child.pid), join(root, 'startup.png')])
      }
    }
    await expect(feature(page, 'workspace.search')).toBeVisible({ timeout: provider === 'slowDecode' ? 80000 : 10000 })
    // The first paint can precede installation of workspace shortcuts.
    // Windows acknowledges ui.ready with host.themeChanged.
    await expect(page.locator('html')).toHaveAttribute('data-mode', /.+/)
    if (windows) await expect(page.locator('html')).toHaveAttribute('data-motion', /^(on|off)$/)
    stage = 'workflow'
    await body(page, child.pid!)
    if (coverage) {
      const features = await page.evaluate(() => [...window.observedFeatures])
      await test.info().attach('features', {
        body: JSON.stringify(features),
        contentType: 'application/json',
      })
    }
    expect(errors).toEqual([])
    // No error may be left open. The read-only banner is an expected, persistent warning.
    await expect(page.locator('[role="alert"]:not([data-feature="protection.readonly"])')).toHaveCount(0)
    stage = 'opening File menu'
    // Report even if the CDP connection itself stops responding. The existing
    // Playwright exit assertion remains the deadline and still fails the test.
    watchdog = setTimeout(() => console.error('Quit watchdog', diagnostics()), 10000)
    await feature(page, 'shell.menu').getByRole('button').first().click()
    stage = 'shell.quit'
    await click(page, 'shell.quit')
    if (windows) {
      stage = 'waiting for Windows process exit'
      await expect.poll(() => child.exitCode).toBe(0)
      stage = 'reading stderr after exit'
      // Node may deliver exit before it drains the stderr pipe. The second
      // marker is emitted even on a failed flush, so check the error as well.
      await expect.poll(() => stderr.match(/^exit: (?:window closed|library saved)$/gm))
        .toEqual(['exit: window closed', 'exit: library saved'])
      expect(stderr).not.toContain('Studio could not flush pending writes at exit.')
      if (process.env.JNL_REVIEW_SCALE) console.log(log.trim())
    } else {
      stage = 'closing devhost page'
      await page.close()
      await delay(200)
    }
  } catch (e) {
    // Display reviews use the PID-checked Windows.Graphics.Capture helper.
    if (provider !== 'displays')
      await page?.screenshot({ path: join(root, 'failure.png'), timeout: 5000 }).catch(() => undefined)
    console.error({
      root,
      ...diagnostics(),
      log,
      errors,
      text: await page
        ?.locator('body')
        .innerText({ timeout: 1000 })
        .then(
          (s) => s.slice(-850),
          () => undefined,
        ),
    })
    throw e
  } finally {
    try {
      stage = 'reaping child'
      if (child.exitCode === null) child.kill()
      await ended
      stage = 'closing browser connection'
      await browser?.close()
    } finally {
      clearTimeout(watchdog)
    }
    if (process.env.JNL_PREVIEW_TRACE === '1') writeFileSync(join(root, 'preview.log'), log)
  }
}

/** Accepts the open dialog. Windows 11 dialogs put the primary button first and Cancel last. */
export async function confirm(page: Page) {
  await page.getByRole('dialog').locator('button.primary').click()
}

export async function convert(page: Page) {
  await page.keyboard.press('Control+i')
  await expect(feature(page, 'preview.status')).toContainText('-negative.bmp')
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
  const status = await feature(page, 'preview.status').innerText()
  await page.keyboard.press('Control+n')
  await expect(feature(page, 'preview.status')).not.toHaveText(status)
  await expect(feature(page, 'preview.loading')).toHaveCount(0)
}

/** The cell of a photo. Its spoken name starts with the file name and goes on with roll, marks and place. */
export const photo = (page: Page, filename: string) =>
  page.locator(`[data-feature="contact.select"][aria-label^="${filename},"]`)
