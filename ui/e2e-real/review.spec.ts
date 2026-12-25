import { expect, test, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import {
  existsSync,
  copyFileSync,
  mkdirSync,
  rmdirSync,
  readdirSync,
  readFileSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { basename, join } from 'node:path'
import { click, feature, tab } from '../e2e/helpers'
import { confirm, project, run, sandbox, windows } from './host'

const scale = process.env.JNL_REVIEW_SCALE
const theme = process.env.JNL_REVIEW_THEME ?? 'dark'
test.skip(!windows || !scale, 'Opt-in Windows.Graphics.Capture review')
const dir = process.env.JNL_TEST_ROOT!
const scan = (file: string) => join(dir, 'scans', file)
const roll = (name: string) =>
  readdirSync(scan(name))
    .sort()
    .map((f) => scan(join(name, f)))

function review(page: Page, pid: number) {
  const key = (chord: string) => page.keyboard.press(chord)
  const esc = () => key('Escape')
  const use = (id: string) => click(page, id)
  const snap = async (name: string, wait = 450) => {
    await page.waitForTimeout(wait)
    const path = join(dir, 'windows', scale + '-' + theme)
    mkdirSync(path, { recursive: true })
    // Never infer the target from focus, title or desktop coordinates.
    execFileSync(join(project, '.build/windows/capture.exe'), [String(pid), join(path, name + '.png')])
    console.log(
      name,
      await page.evaluate(() => {
        const over = Array.from(
          document.querySelectorAll<HTMLElement>(
            'button, h1, h2, label, .row, .stack, .wrap, dialog, [data-feature]',
          ),
        ).filter(
          (e) =>
            e.clientWidth &&
            e.scrollWidth > e.clientWidth + 2 &&
            getComputedStyle(e).textOverflow !== 'ellipsis',
        )
        return [
          devicePixelRatio,
          innerWidth,
          innerHeight,
          document.documentElement.lang,
          getComputedStyle(document.documentElement).getPropertyValue('--accent'),
          ...over.slice(0, 8).map((e) => [e.dataset.feature || e.className, e.scrollWidth - e.clientWidth]),
        ]
      }),
    )
  }
  const start = async () => {
    expect(await page.evaluate(() => devicePixelRatio)).toBe(Number(scale) / 100)
    expect(page.url()).not.toContain('mock')
    await expect(page.locator('html')).toHaveAttribute(
      'lang',
      process.env.JNL_REVIEW_LANGUAGE === 'en' ? 'en' : 'zh-Hans',
    )
    if (theme !== 'dark') {
      await key('Control+,')
      await feature(page, 'settings.appearance').selectOption(theme)
      await esc()
    }
    await expect(page.locator('html')).toHaveAttribute('data-theme', theme)
  }
  const load = async (filename: string, develop = true) => {
    await key('Control+i')
    await expect(feature(page, 'preview.status')).toContainText(filename, {
      timeout: 30000,
    })
    await expect(feature(page, 'preview.loading')).toHaveCount(0, {
      timeout: 30000,
    })
    if (develop) {
      const status = await feature(page, 'preview.status').innerText()
      await key('Control+n')
      await expect(feature(page, 'preview.status')).not.toHaveText(status)
    }
  }
  return { key, esc, use, snap, start, load }
}

test('library', async () => {
  const files = roll('roll')
  expect(files).toHaveLength(36)
  await run(sandbox(), [files], async (page, pid) => {
    const { key, esc, use, snap, start } = review(page, pid)
    await start()
    await snap('empty')
    const dataTransfer = await page.evaluateHandle(() => {
      const files = new DataTransfer()
      files.items.add(new File([''], 'frame.tif'))
      return files
    })
    const stage = page.locator('main')
    await stage.dispatchEvent('dragover', { dataTransfer })
    await expect(feature(stage, 'preview.welcome').getByRole('status')).toBeVisible()
    if (theme === 'contrast')
      await expect(page.locator('[data-drop-overlay]')).toHaveCSS('background-color', /^rgba\(\d+, \d+, \d+, 0\)$/)
    await snap('drop')
    await stage.dispatchEvent('dragleave', { dataTransfer })
    await key('Control+i')
    await snap('import', 0)
    await expect(feature(feature(page, 'library.all'), 'library.counts')).toHaveText('36')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await snap('roll')
    await key('Control+Shift+n')
    await expect(feature(page, 'batch.progress')).toBeVisible()
    await snap('batch', 80)
    await expect(feature(page, 'batch.progress')).toHaveCount(0, {
      timeout: 120000,
    })
    await page.locator('[data-feature="contact.select"]').nth(2).click()
    await snap('develop', 1100)
    await key('Shift+ArrowRight')
    await expect(feature(page, 'inspector.multi')).toBeVisible()
    await use('shell.filmstrip')
    await expect(page.locator('section[aria-label] [data-feature="contact.select"][aria-pressed=true]').last()).toBeInViewport()
    await snap('multi')
    await feature(page, 'library.roll').click({ button: 'right' })
    await snap('roll-menu')
    await esc()
    await feature(page, 'contact.select').click({ button: 'right' })
    await snap('photo-menu')
    await esc()
    await key('Control+Shift+e')
    await snap('export')
    await esc()
  })
})

test('tools', async () => {
  const root = sandbox()
  const files = roll('roll').slice(2, 4)
  copyFileSync(scan('flat.tif'), join(root, 'flat.tif'))
  writeFileSync(
    join(root, 'proof.cube'),
    'LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n',
  )
  await run(root, [files], async (page, pid) => {
    const { key, esc, use, snap, start, load } = review(page, pid)
    await start()
    await load('03-C41')
    for (const name of ['develop', 'color', 'local', 'frame', 'info']) {
      await tab(page, name)
      await snap('tab-' + name)
    }
    await key('r')
    await snap('crop')
    await esc()
    await use('inspector.frame.line')
    await snap('straighten')
    await esc()
    await use('inspector.frame.flat')
    await expect(feature(page, 'inspector.frame.enable').locator('input')).toBeChecked()
    await snap('flat')
    await use('inspector.frame.remove')
    await expect(page.getByRole('dialog')).toBeVisible()
    await snap('remove-flat')
    await esc()
    await tab(page, 'local')
    await use('inspector.local.add')
    await snap('mask')
    await esc()
    await use('inspector.local.sample')
    await snap('wb')
    await esc()
    await key('q')
    await snap('heal')
    await esc()
    await tab(page, 'color')
    await use('inspector.color.import')
    await expect(feature(page, 'inspector.color.lut')).not.toHaveValue('')
    await snap('lut')
    await use('inspector.color.delete')
    await expect(page.getByRole('dialog')).toBeVisible()
    await snap('remove-look')
    await esc()
    await tab(page, 'develop')
    await use('inspector.develop.dmin')
    await snap('density')
    await esc()
    await use('preset.save')
    const prompt = page.getByRole('dialog')
    await expect(prompt).toBeVisible()
    await snap('preset')
    const saved = 'Silver Lake · 胶片'
    await prompt.getByRole('textbox').fill(saved)
    await confirm(page)
    await expect(feature(page, 'preset.choose')).toContainText(saved)
    for (const id of ['preset.rename', 'preset.update']) {
      await use(id)
      await expect(prompt).toBeVisible()
      await snap(id)
      await esc()
    }
    await use('preset.export')
    await expect.poll(() => existsSync(join(root, 'portable.jnlpreset.json'))).toBe(true)
    await use('preset.delete')
    await expect(prompt).toBeVisible()
    await snap('preset.delete')
    await confirm(page)
    await expect(feature(page, 'preset.choose')).not.toContainText(saved)
    await use('preset.import')
    await expect(feature(page, 'preset.choose')).toContainText(saved)
    await key('Control+Shift+c')
    await key('ArrowRight')
    await expect(feature(page, 'preview.status')).toContainText('04-C41')
    await key('Control+Alt+Shift+v')
    await expect(feature(page, 'paste.all')).toBeVisible()
    await snap('paste')
    await esc()
    await key('Delete')
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(1)
    await feature(page, 'library.trash').press('Shift+F10')
    await use('library.empty')
    await expect(prompt).toBeVisible()
    await snap('trash')
    await esc()
  })
})

test('scans', async () => {
  const root = sandbox()
  await run(
    root,
    ['chart', 'infrared', 'strip'].map((name) => [scan(name + '.tif')]),
    async (page, pid) => {
      const { esc, use, snap, start, load } = review(page, pid)
      await start()
      await load('chart')
      await use('inspector.develop.chart')
      await snap('chart')
      await use('inspector.develop.calibrate')
      await snap('calibrated')
      await expect(feature(page, 'inspector.develop.delta')).toBeVisible()
      await load('infrared')
      await tab(page, 'local')
      await use('heal.infrared')
      await expect(feature(page, 'canvas.spot')).toBeVisible()
      await snap('infrared')
      await esc()
      await load('strip', false)
      await tab(page, 'frame')
      await use('inspector.frame.split')
      await expect(feature(page, 'split.count')).toBeVisible()
      await snap('strip')
      await feature(page, 'split.count').selectOption('6')
      await use('split.save')
      const name = '35 mm · 六格'
      const field = page.getByRole('dialog').getByRole('textbox').last()
      await expect(field).toBeVisible()
      await snap('layout')
      await field.fill(name)
      await field.press('Enter')
      const templates = feature(page, 'split.templates')
      await expect(templates).toContainText(name)
      await templates.selectOption({ label: name })
      await use('split.delete')
      await expect(page.locator('dialog[open]')).toHaveCount(2)
      await snap('remove-layout')
      await esc()
      await use('split.create')
      const count = feature(feature(page, 'library.all'), 'library.counts')
      await expect(count).toHaveText('9')
      await page.getByRole('button', { name: 'strip.tif', exact: true }).click()
      await use('inspector.frame.split')
      await snap('replace-confirm')
      await confirm(page)
      await expect(feature(page, 'split.replace')).toBeVisible()
      await snap('replace')
      await feature(page, 'split.count').selectOption('4')
      await use('split.create')
      await expect(count).toHaveText('7')
    },
  )
  const assets = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8')).flatMap(
    (r: { assets: unknown[] }) => r.assets,
  )
  expect(assets.filter((a: { sourceCrop?: unknown }) => a.sourceCrop)).toHaveLength(4)
  const spots = assets.find((a: { filename: string }) => a.filename === 'infrared.tif').adjustments.healSpots
  expect(spots.length).toBeGreaterThan(0)
  for (const spot of spots) expect(spot).toMatchObject({ origin: 'infrared', isEnabled: true })
})

test('services', async () => {
  const root = sandbox()
  const mixed = roll('mixed')
  expect(mixed).toHaveLength(5)
  await run(root, [mixed], async (page, pid) => {
    const { key, esc, use, snap, start, load } = review(page, pid)
    await start()
    await load('01-negative')
    await snap('mixed')
    for (const filename of mixed.slice(1)) {
      await page.getByRole('button', { name: filename.split('\\').at(-1), exact: true }).click()
      await snap('decode-' + basename(filename), 0)
      await expect(feature(page, 'preview.loading')).toHaveCount(0, {
        timeout: 30000,
      })
    }
    await page.getByRole('button', { name: '1971.ARW', exact: true }).click()
    await key('Control+n')
    await expect(feature(page, 'export.setup')).toBeEnabled({ timeout: 30000 })
    await key('Control+Shift+e')
    await use('export.archive')
    await use('export.enqueue')
    await use('queue.show')
    await expect(feature(page, 'queue.progress')).toBeVisible()
    await expect(page.locator('dialog progress:indeterminate')).toBeVisible()
    await snap('queue', 50)
    await expect(feature(page, 'queue.reveal')).toBeVisible({
      timeout: 120000,
    })
    await snap('finished')
    await esc()
    for (const [name, k] of [
      ['settings', 'Control+,'],
      ['palette', 'Control+k'],
      ['help', 'Control+/'],
    ]) {
      await key(k)
      await snap(name)
      await esc()
    }
    await page.locator('nav button').last().click()
    await use('shell.about')
    await expect(page.getByRole('dialog')).toBeVisible()
    await expect(page.getByRole('dialog')).not.toContainText(/demo|演示/i)
    await snap('about')
    await esc()
  })
  const lib = join(root, 'library.json')
  copyFileSync(lib, join(root, 'library.backup.json'))
  writeFileSync(lib, 'corrupt fixture')
  await run(root, [[roll('roll')[0]]], async (page, pid) => {
    const { use, snap } = review(page, pid)
    await snap('recover')
    await use('protection.new')
    await snap('new-library')
    await page.keyboard.press('Escape')
    await use('protection.later')
    await snap('readonly')
    await page.keyboard.press('Control+i')
    await expect(feature(page, 'preview.status')).toContainText('01-C41')
    await page.locator('nav button').first().click()
    await use('shell.quit')
    await expect(page.getByRole('dialog')).toBeVisible()
    await snap('quit-readonly')
    await page.keyboard.press('Escape')
    await use('protection.recover')
    await use('protection.backup')
    await expect(feature(page, 'contact.select')).toBeVisible()
  })
})

test('dialogs, failed queue and pending dust', async () => {
  const root = sandbox()
  const files = roll('roll')
  const q = join(root, 'queue.json')
  const library = join(root, 'library.json')
  await run(root, [[files[3], files[8]]], async (page, pid) => {
    const { start, use, load, key, snap, esc } = review(page, pid)
    await start()
    await load('04-C41')
    await feature(page, 'queue.show').hover()
    await expect(page.getByRole('tooltip')).toBeVisible()
    await snap('tip')
    await key('z')
    await snap('bright')
    await key('z')
    await key('ArrowRight')
    await expect(feature(page, 'preview.status')).toContainText('09-C41')
    await key('Control+n')
    await key('z')
    await snap('dark', 1250)
    await key('z')
    await feature(page, 'library.roll').press('Shift+F10')
    await use('library.rename')
    await expect(page.getByRole('dialog')).toBeVisible()
    await snap('rename-roll')
    await esc()
    await feature(page, 'library.roll').press('Shift+F10')
    await use('library.remove')
    await snap('remove')
    await esc()
    await key('Control+Shift+e')
    await use('export.share')
    await use('export.enqueue')
    await use('queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await esc()
  })
  // Reopen a persisted failure with an actual destination and a legacy
  // proposal on each asset, independent of the restored selection order.
  const queue = JSON.parse(readFileSync(q, 'utf8'))
  queue.jobs[0].status = 'failed'
  queue.jobs[0].failureMessage = 'I/O · ' + '长文件名-long-filename-'.repeat(5) + '09-C41.jpg'
  writeFileSync(q, JSON.stringify(queue))
  const data = JSON.parse(readFileSync(library, 'utf8'))
  for (const a of data[0].assets) {
    a.adjustments.healSpots = [
      {
        id: crypto.randomUUID(),
        points: [{ x: 0.4, y: 0.3 }],
        source: { x: 0.45, y: 0.45 },
        feather: 0.35,
        opacity: 1,
        radius: 0.012,
        origin: 'automatic',
        isEnabled: false,
        isSourceManual: false,
        mode: 'heal',
      },
    ]
  }
  writeFileSync(library, JSON.stringify(data))
  await run(root, [], async (page, pid) => {
    const { key, use, snap, esc } = review(page, pid)
    await expect(feature(page, 'preview.status')).toBeVisible()
    await tab(page, 'local')
    await expect(feature(page, 'heal.accept')).toBeVisible()
    await key('q')
    await expect(feature(page, 'canvas.spot')).toBeVisible()
    await snap('dust-review')
    await use('heal.accept')
    await expect(feature(page, 'heal.accept')).toHaveCount(0)
    await use('queue.show')
    await expect(feature(page, 'queue.failed')).toBeVisible()
    await expect(feature(page, 'queue.progress').locator('span')).toHaveCSS('white-space', 'nowrap')
    await snap('failed')
    await use('queue.retry')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await snap('retry')
    await esc()
    await key('Control+Shift+e')
    await use('export.share')
    unlinkSync(q)
    mkdirSync(q)
    await use('export.enqueue')
    await expect(feature(page, 'workspace.alert')).toBeVisible()
    await snap('alert')
    await feature(page, 'workspace.alert').getByRole('button').last().click()
    await use('queue.show')
    await expect(feature(page, 'queue.paused')).toBeVisible()
    await snap('paused')
    await esc()
    await page.locator('nav button').first().click()
    await use('shell.quit')
    await expect(page.locator('dialog[open]')).toHaveCount(1)
    await expect(page.getByRole('dialog').getByRole('alert')).toBeVisible()
    await snap('quit-unsaved')
    await esc()
    await expect(page.locator('dialog[open]')).toHaveCount(0)
    await use('queue.show')
    rmdirSync(q)
    await use('queue.resume')
    await expect.poll(() => readdirSync(join(root, 'exports')).length).toBe(3)
    await esc()
  })
  // The shell forwards second launches. Block just the test library lock
  // path instead, keeping the saved queue and originals available for read.
  unlinkSync(library + '.lock')
  mkdirSync(library + '.lock')
  await run(root, [], async (page, pid) => {
    const { use, snap, esc } = review(page, pid)
    await expect(feature(page, 'protection.readonly')).toBeVisible()
    await use('queue.show')
    await expect(feature(page, 'queue.snapshot')).toBeVisible()
    await expect(feature(page, 'queue.clear')).toBeDisabled()
    await snap('locked')
    await esc()
  })
})

test('banners using offline status replay on a real Studio snapshot', async () => {
  // The signed installer updater is unavailable in isolated sessions.
  // Replay only presentation fields through the existing WebView callback.
  // The devhost suite separately exercises UpdateController end to end.
  await run(sandbox(), [[roll('roll')[2]]], async (page, pid) => {
    const { start, load, use, snap, esc } = review(page, pid)
    await page.addInitScript(() => {
      const host = window.chrome!.webview!
      const listen = host.addEventListener.bind(host)
      // Both the shell caption and Studio subscribe to messages. Deliver
      // the review snapshot to both, in the same order as native events.
      const listeners = new Set<(event: MessageEvent) => void>()
      let revision = 0
      listen('message', (event) => {
        const msg = event.data
        // Incremental changes advance the revision too. A replay at or below
        // the store's revision would be ignored as stale.
        if (msg.event === 'studio.delta') revision = Math.max(revision, msg.payload?.state?.revision ?? 0)
        const state = msg.event === 'studio.state' ? msg.payload : msg.result
        if (state?.update === undefined || !state.enabledCommands) return
        revision = Math.max(revision, state.revision)
        window.reviewUpdate = (update, busy = false) => {
          const payload = {
            ...state,
            revision: ++revision,
            update,
            restartBlocked: busy,
            availableVersion: '1.2.0',
            updateFailure: 'update.invalidManifest',
          }
          const event = new MessageEvent('message', {
            data: { v: 1, kind: 'event', event: 'studio.state', payload },
          })
          listeners.forEach((listener) => listener(event))
        }
      })
      Object.defineProperty(host, 'addEventListener', {
        value(type: 'message' | 'sharedbufferreceived', callback: (event: MessageEvent) => void) {
          if (type === 'message') {
            listeners.add(callback)
            listen(type, callback)
          } else listen(type, callback as never)
        },
      })
    })
    await page.reload()
    await expect(page.locator('html')).toHaveAttribute('data-motion', /^(on|off)$/)
    await start()
    await load('03-C41')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    for (const state of ['checking', 'failed', 'current', 'busy', 'ready'] as const) {
      await page.evaluate((s) => window.reviewUpdate(s === 'busy' ? 'ready' : s, s === 'busy'), state)
      await expect(feature(page, 'update.dismiss')).toBeVisible()
      if (state !== 'checking') await expect(feature(page, 'update.' + state)).toBeVisible()
      if (state === 'busy') await expect(feature(page, 'update.restart')).toBeDisabled()
      await snap('update-' + state)
    }
    await use('update.restart')
    await snap('restart')
    await esc()
    await use('update.dismiss')
  })
})

declare global {
  interface Window {
    reviewUpdate: (state: 'checking' | 'failed' | 'current' | 'ready', busy?: boolean) => void
  }
}
