import { expect, test, type Page } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdirSync, readdirSync, writeFileSync } from 'node:fs'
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
    await expect(page.locator('html')).toHaveAttribute('lang', process.env.JNL_REVIEW_LANGUAGE === 'en' ? 'en' : 'zh-Hans')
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

test('library and matrix', async () => {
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
    await tab(page, 'develop')
    await use('inspector.develop.dmin')
    await snap('density')
    await esc()
    await use('preset.save')
    await snap('preset')
    await esc()
    await key('Control+Shift+c')
    await key('ArrowRight')
    await key('Control+Alt+Shift+v')
    await snap('paste')
    await esc()
  })
})

test('scans', async () => {
  await run(
    sandbox(),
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
      await use('split.create')
      await page.getByRole('button', { name: 'strip.tif', exact: true }).click()
      await use('inspector.frame.split')
      await snap('replace-confirm')
      await confirm(page)
      await expect(feature(page, 'split.replace')).toBeVisible()
      await snap('replace')
      await esc()
    },
  )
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
    await snap('about')
    await esc()
  })
  const lib = join(root, 'library.json')
  copyFileSync(lib, join(root, 'library.backup.json'))
  writeFileSync(lib, 'corrupt fixture')
  await run(root, [], async (page, pid) => {
    const { use, snap } = review(page, pid)
    await snap('recover')
    await use('protection.later')
    await snap('readonly')
    await use('protection.recover')
    await use('protection.backup')
    await expect(feature(page, 'contact.select')).toBeVisible()
  })
})
