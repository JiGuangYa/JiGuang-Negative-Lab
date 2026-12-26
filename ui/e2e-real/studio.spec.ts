import { test, expect, type Page } from '@playwright/test'
import { join } from 'node:path'
import { readFileSync, readdirSync, writeFileSync, copyFileSync, renameSync } from 'node:fs'
import { confirm, convert, negative, photo, project, run, sandbox, windows } from './host'
import { click, drag, feature, preview, tab } from '../e2e/helpers'

async function name(page: Page, text: string) {
  const field = page.getByRole('dialog').getByRole('textbox').last()
  await field.fill(text)
  await field.press('Enter')
}

test('open a scan at launch, move it offline, relink it and undo the relink', async () => {
  const root = sandbox()
  const file = negative(root)
  await run(
    root,
    [],
    async (page) => {
      await expect(feature(page, 'preview.status')).toContainText('01-negative')
      await expect(feature(page, 'preview.loading')).toHaveCount(0)
      await page.keyboard.press('3')
    },
    [file],
  )
  const asset = () => JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))[0].assets[0]
  const before = asset()
  expect(before.rating).toBe(3)
  renameSync(file, join(root, 'exports', '01-negative.bmp'))
  await run(root, [], async (page) => {
    const offline = feature(page, 'preview.offline')
    await expect(offline).toBeVisible()
    await page.locator('main [data-feature="library.relink"]').click()
    await expect(feature(page, 'preview.status')).toContainText('01-negative')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await page.keyboard.press('Control+z')
    await expect(offline).toBeVisible()
    await page.keyboard.press('Control+Shift+z')
    await expect(feature(page, 'preview.status')).toContainText('01-negative')
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
  })
  expect(asset()).toMatchObject({ id: before.id, rating: 3 })
  expect(asset().url).toContain('/exports/01-negative.bmp')
})

test('film shooting archive survives a real restart and exports XMP and filename tokens', async () => {
  const root = sandbox()
  const notes = 'Night "walk"\n桥 & river'
  const fields = { filmCamera: 'Leica / M6', filmLens: 'Summicron 35mm f/2', ratedISO: 400, rollNotes: notes }
  await run(root, [[negative(root)]], async (page) => {
    await convert(page)
    await tab(page, 'info')
    const archive = feature(page, 'inspector.info.roll-archive')
    for (const [name, value] of Object.entries(fields)) {
      const input = archive.locator('[name=' + name + ']')
      await input.fill(String(value))
      await input.press('Enter')
    }
    await expect(archive.locator('textarea')).toHaveValue(notes)
    await page.keyboard.press('Control+z')
    await expect(archive.locator('textarea')).toHaveValue('')
    await page.keyboard.press('Control+Shift+z')
    await expect(archive.locator('textarea')).toHaveValue(notes)
  })
  expect(JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))[0]).toMatchObject(fields)
  await run(root, [], async (page) => {
    await tab(page, 'info')
    const archive = feature(page, 'inspector.info.roll-archive')
    for (const [name, value] of Object.entries(fields)) {
      await expect(archive.locator('[name=' + name + ']')).toHaveValue(String(value))
    }
    const search = feature(page, 'workspace.search')
    for (const query of ['leica', 'summicron', 'ISO 400', '400', 'river']) {
      await search.fill('not in this roll')
      await expect(archive).toHaveCount(0)
      await search.fill(query)
      await expect(archive.locator('[name=filmCamera]')).toHaveValue(fields.filmCamera)
      await expect(search).toHaveValue(query)
    }
    await search.fill('')
    await search.blur()
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.archive')
    for (const token of ['camera', 'iso']) {
      await feature(page, 'export.tokens').locator('[data-tip="{' + token + '}"]').click()
    }
    await expect(feature(page, 'export.example')).toContainText('Leica M6-ISO400-JNL.tif')
    await click(page, 'export.folder')
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible({ timeout: 30000 })
    const xmp = readFileSync(join(root, 'exports', 'Leica M6-ISO400-JNL.tif')).toString('utf8')
    expect(xmp).toContain('<rdf:li>Leica / M6</rdf:li><rdf:li>Summicron 35mm f/2</rdf:li><rdf:li>ISO 400</rdf:li>')
    expect(xmp).toContain('Night &quot;walk&quot;\n桥 &amp; river')
    await page.keyboard.press('Escape')
  })
})

test('real negatives, spatial edits, history, presets, export, virtual frames and recovery', async () => {
  const root = sandbox()
  const library = join(root, 'library.json')
  const files = [negative(root)]
  if (!windows) {
    for (const file of ['DirtPath-colorchecker-960.png', 'KodakEktar100GrainScan04-960.png']) {
      copyFileSync(join(project, 'Tests/.fixture-cache', file), join(root, file))
      files.push(join(root, file))
    }
  }
  await run(root, [files], async (page) => {
    await convert(page)
    const input = feature(page, 'inspector.develop.exposure').locator('input[type=number]')
    await input.fill('1.25')
    await input.press('Enter')
    await input.blur()
    await expect(input).toHaveValue('1.25')
    await page.keyboard.press('Control+z')
    await expect(input).not.toHaveValue('1.25')
    await page.keyboard.press('Control+Shift+z')
    await expect(input).toHaveValue('1.25')
    await page.keyboard.press('Control+Shift+s')
    await name(page, 'Real studio')
    await expect(feature(page, 'preset.choose')).toContainText('Real studio')
    await page.keyboard.press('q')
    await drag(page, preview(page), 35, -28, 0.36, 0.56)
    await expect(feature(page, 'canvas.spot')).toBeVisible()
    const source = feature(page, 'canvas.source')
    const automatic = (await source.getAttribute('cx'))!
    await drag(page, source, 28, 3)
    await expect(source).not.toHaveAttribute('cx', automatic)
    await click(page, 'heal.source')
    await expect(source).toHaveAttribute('cx', automatic)
    await drag(page, source, 21, 4)
    await expect(source).not.toHaveAttribute('cx', automatic)
    await click(page, 'inspector.local.add')
    await drag(page, feature(page, 'canvas.mask'), -35, -22)
    await expect(feature(page, 'inspector.local.x').locator('input[type=number]')).not.toHaveValue('0.5')
    await page.keyboard.press('Escape')
    await expect(feature(page, 'preview.detail')).toBeEnabled()
    await click(page, 'inspector.frame.line')
    // Keep both points inside the preview even on the compact CI desktop.
    await drag(page, preview(page), 80, 5, 0.25, 0.5)
    await tab(page, 'frame')
    await expect(feature(page, 'inspector.frame.straighten').locator('input[type=number]')).toHaveValue(
      '-3.6',
    )
    // A crop can be given up as a whole, whatever was changed in it.
    await page.keyboard.press('r')
    await feature(page, 'inspector.frame.ratio').selectOption('square')
    await click(page, 'canvas.cancel')
    await expect(feature(page, 'canvas.crop')).toHaveCount(0)
    await tab(page, 'local')
    await click(page, 'heal.brush')
    await preview(page).hover()
    await expect(feature(page, 'heal.ring')).toBeVisible()
    await page.keyboard.press('Escape')
    await tab(page, 'frame')
    await page.keyboard.press('r')
    await expect(feature(page, 'inspector.frame.ratio')).not.toHaveValue('square')
    await feature(page, 'inspector.frame.ratio').selectOption('ratio3x2')
    await drag(page, page.locator('[data-edge=topRight]'), -55, 46)
    await page.keyboard.press('Enter')
    await expect(feature(page, 'canvas.crop')).toHaveCount(0)
    for (const style of ['archive', 'share']) {
      await page.keyboard.press('Control+Shift+e')
      await click(page, 'export.' + style)
      if (style === 'archive') await click(page, 'export.folder')
      await click(page, 'export.enqueue')
      await click(page, 'queue.show')
      await expect(feature(page, 'queue.reveal')).toBeVisible({
        timeout: 30000,
      })
      await click(page, 'queue.clear')
      await expect(feature(page, 'queue.empty')).toBeVisible()
      await page.keyboard.press('Escape')
      // The files are one click away also after the list was cleared.
      await expect(feature(page, 'export.notice')).toBeVisible()
    }
    await tab(page, 'frame')
    await click(page, 'inspector.frame.split')
    await expect(feature(page, 'split.count')).toBeVisible()
    await page.keyboard.press('Escape')
    await click(page, 'inspector.frame.split')
    await feature(page, 'split.count').selectOption('3')
    await click(page, 'split.save')
    await name(page, 'Real layout')
    await expect(feature(page, 'split.templates')).toContainText('Real layout')
    await click(page, 'split.create')
    await tab(page, 'info')
    await expect(feature(page, 'inspector.info.virtual')).toBeVisible()
    if (!windows) {
      // Exercise ImageIO on both public fixtures and develop the scans.
      for (const file of files.slice(1)) {
        const filename = file.split('/').at(-1)!
        await photo(page, filename).click()
        const status = feature(page, 'preview.status')
        await expect(status).toContainText(filename)
        await expect(feature(page, 'preview.loading')).toHaveCount(0)
        const previous = await status.innerText()
        await page.keyboard.press('Control+n')
        await expect(status).not.toHaveText(previous)
      }
    }
    await page.keyboard.press('Control+,')
    await feature(page, 'settings.appearance').selectOption('light')
    await expect(page.locator('html')).toHaveAttribute('data-mode', 'light')
    await page.keyboard.press('Escape')
  })
  const json = (name: string) => JSON.parse(readFileSync(join(root, name + '.json'), 'utf8'))
  const assets = json('library').flatMap((roll: { assets: unknown[] }) => roll.assets)
  expect(assets.filter((a: { sourceCrop?: unknown }) => a.sourceCrop)).toHaveLength(3)
  const edits = assets.find((a: { filename: string }) => a.filename === '01-negative.bmp').adjustments
  expect(edits).toMatchObject({ exposure: 1.25, crop: { aspect: 'ratio3x2' } })
  expect(edits.localAdjustments).toHaveLength(1)
  expect(edits.healSpots[0].isSourceManual).toBe(true)
  expect(assets).toHaveLength(files.length + 3)
  expect(JSON.stringify(json('templates'))).toContain('Real layout')
  expect(JSON.stringify(json('presets'))).toContain('Real studio')
  expect(json('queue')).toBeTruthy()
  const folder = join(root, 'exports')
  const data = (ext: string) => readFileSync(join(folder, readdirSync(folder).find((f) => f.endsWith(ext))!))
  const tif = data('.tif'),
    jpeg = data('.jpg')
  expect(tif.readUInt32LE(0)).toBe(0x2a4949)
  const ifd = tif.readUInt32LE(4)
  // WIC and the portable writer may include different optional tags.
  const entries = Array.from({ length: tif.readUInt16LE(ifd) }, (_, i) => ifd + 2 + i * 12)
  const tag = (id: number) => {
    const entry = entries.find((e) => tif.readUInt16LE(e) === id)
    if (entry === undefined) throw Error('Missing TIFF tag ' + id)
    const size = tif.readUInt16LE(entry + 2) === 3 ? 2 : 4
    const count = tif.readUInt32LE(entry + 4)
    const offset = size * count > 4 ? tif.readUInt32LE(entry + 8) : entry + 8
    return Array.from({ length: count }, (_, i) => tif.readUIntLE(offset + size * i, size))
  }
  expect(tag(256)[0]).toBeGreaterThan(100)
  expect(tag(257)[0]).toBeGreaterThan(100)
  expect(tag(258).slice(0, 3)).toEqual([16, 16, 16])
  expect(jpeg.readUInt16BE(0)).toBe(0xffd8)
  expect(jpeg.readUInt16BE(jpeg.length - 2)).toBe(0xffd9)
  for (const image of [tif, jpeg]) {
    expect(image.includes('acsp')).toBe(true)
    expect(image.includes('xmpmeta')).toBe(true)
  }
  copyFileSync(library, join(root, 'library.backup.json'))
  writeFileSync(library, 'damaged temporary library')
  await run(root, [], async (page) => {
    await expect(page.locator('html')).toHaveAttribute('data-mode', 'light')
    await click(page, 'protection.backup')
    await expect(feature(page, 'contact.select')).toBeVisible()
  })
  expect(json('library').flatMap((r: { assets: unknown[] }) => r.assets)).toHaveLength(assets.length)
  expect(readdirSync(root).some((f) => f.includes('unreadable'))).toBe(true)
})

test('roll actions, culling, sampling, flat field, LUT and batch development', async () => {
  const root = sandbox()
  const files = [negative(root), join(root, '02-negative.bmp'), join(root, '03-negative.bmp')]
  for (const file of files.slice(1)) copyFileSync(files[0], file)
  const flat = readFileSync(files[0])
  for (let y = 0; y < 800; ++y)
    for (let x = 0; x < 1200; ++x) {
      const value = 185 - 18 * ((x / 600 - 1) ** 2 + (y / 400 - 1) ** 2)
      const offset = 54 + 3 * (1200 * y + x)
      flat[offset] = flat[offset + 1] = flat[offset + 2] = value
    }
  writeFileSync(join(root, 'light.bmp'), flat)
  writeFileSync(
    join(root, 'proof.cube'),
    'LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n',
  )
  await run(root, [files], async (page) => {
    await convert(page)
    await page.keyboard.press('4')
    await page.keyboard.press('p')
    await page.keyboard.press('6')
    await feature(page, 'library.roll').click({ button: 'right' })
    await click(page, 'library.rename')
    const english = (await page.locator('html').getAttribute('lang')) === 'en'
    await expect(page.getByRole('dialog')).toContainText(english ? 'Rename roll' : '重命名胶卷')
    await name(page, 'Studio roll')
    await expect(feature(page, 'library.roll')).toContainText('Studio roll')
    await tab(page, 'frame')
    await click(page, 'inspector.frame.flat')
    // This light falls off by about half a stop: no fault, no report.
    const enabled = feature(page, 'inspector.frame.enable').locator('input')
    await expect(enabled).toBeChecked()
    // The film base is measured again. The switch has to stay under the pointer.
    const notice = page.getByRole('status').filter({ hasText: english ? /flat.field/i : /平场校正/ })
    const height = async () => (await feature(page, 'inspector.frame.analysis').boundingBox())!.height
    await expect(notice).toContainText(english ? 'Enabled' : '启用')
    const before = await height()
    await click(page, 'inspector.frame.enable')
    await expect(enabled).not.toBeChecked()
    await expect(notice).toContainText(english ? 'Paused' : '暂停')
    expect(await height()).toBe(before)
    await tab(page, 'develop')
    await click(page, 'inspector.develop.dmin')
    const surface = preview(page)
    const bounds = (await surface.boundingBox())!
    await page.mouse.click(bounds.x + bounds.width * 0.03, bounds.y + bounds.height * 0.48)
    await expect(feature(page, 'inspector.develop.auto')).toBeVisible()
    await tab(page, 'local')
    await click(page, 'inspector.local.sample')
    await click(page, 'inspector.local.center')
    await expect(feature(page, 'inspector.local.gains')).toBeVisible()
    await tab(page, 'color')
    await click(page, 'inspector.color.import')
    await expect(feature(page, 'inspector.color.lut')).not.toHaveValue('')
    await page.keyboard.press('Control+Shift+n')
    await expect
      .poll(
        () => {
          try {
            const [roll] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
            return roll.assets.filter((asset: { isConverted: boolean }) => asset.isConverted).length
          } catch {
            return 0
          }
        },
        { timeout: 30000 },
      )
      .toBe(3)
    await page.keyboard.press('Control+Shift+c')
    await page.keyboard.press('ArrowRight')
    await expect(feature(page, 'preview.status')).toContainText('02-negative')
    await page.keyboard.press('Control+Alt+Shift+v')
    await click(page, 'paste.all')
    await confirm(page)
    await expect(page.getByRole('dialog')).toHaveCount(0)
    await page.keyboard.press('Delete')
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(2)
    await click(page, 'library.trash')
    const tiles = page.locator('[data-feature="contact.select"]')
    await expect(tiles).toHaveCount(1)
    await expect(tiles).toHaveAttribute('aria-label', /^02-negative\.bmp,/)
    await tiles.click({ button: 'right' })
    await click(page, 'contact.restore')
    await expect(tiles).toHaveCount(0)
    await click(page, 'library.all')
    await expect(page.locator('[data-feature="contact.select"]')).toHaveCount(3)
  })
  const [roll] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
  expect(roll.name).toBe('Studio roll')
  expect(roll.flatFieldProfile.isEnabled).toBe(false)
  expect(roll.assets[0]).toMatchObject({
    rating: 4,
    isFavorite: true,
    colorLabel: 1,
  })
  const edits = roll.assets[0].adjustments
  expect(edits.densityCalibration.filmBase.point.x).toBeCloseTo(0.03, 1)
  expect(edits.neutralWhiteBalance.point.x).toBeCloseTo(0.5)
  expect(edits.colorLookID).toBeTruthy()
  expect(roll.assets[1].adjustments.colorLookID).toBe(edits.colorLookID)
})

test('recommend, export and reimport a strip layout through the native pickers', async () => {
  const root = sandbox()
  const file = negative(root, 1800, 200)
  await run(root, [[file]], async (page) => {
    await convert(page)
    await tab(page, 'frame')
    await click(page, 'inspector.frame.split')
    await expect(feature(page, 'split.export-template')).toBeDisabled()
    await click(page, 'split.recommend-template')
    await expect(feature(page, 'split.count')).toHaveValue('6')
    await expect(feature(page, 'split.recommend-template')).toHaveCount(0)
    await click(page, 'split.export-template')
    const portable = join(root, 'portable.jnltemplate.json')
    await expect.poll(() => readdirSync(root)).toContain('portable.jnltemplate.json')
    const doc = JSON.parse(readFileSync(portable, 'utf8'))
    expect(doc.templates[0].isBuiltIn).toBe(false)
    doc.templates[0].name = 'Rig 01'
    writeFileSync(portable, JSON.stringify(doc))
    await click(page, 'split.import-templates')
    await expect(feature(page, 'split.templates')).toContainText('Rig 01')
    await click(page, 'split.recommend-template')
    await expect(feature(page, 'split.delete')).toBeEnabled()
    await page.keyboard.press('Escape')
  })
})

test('auto per strip detects different frame counts in one undoable batch', async () => {
  const root = sandbox()
  const second = join(root, '02-negative.bmp')
  renameSync(negative(root, 960, 112, 6), second)
  const first = negative(root, 640, 112, 4)
  await run(root, [[first, second]], async (page) => {
    await convert(page)
    await page.keyboard.press('Shift+ArrowRight')
    await tab(page, 'frame')
    await click(page, 'inspector.frame.split')
    const mode = feature(page, 'split.batch-auto')
    await expect(mode).toHaveValue('sharedLayout')
    await mode.selectOption('automaticPerStrip')
    await expect(feature(page, 'split.create')).toHaveText(/Auto-split 2 strips|逐条自动分割 2 张/)
    await expect(page.getByText(/Each strip is analyzed separately|每张长条单独识别画格/)).toBeInViewport()
    await click(page, 'split.create')
    const total = feature(feature(page, 'library.all'), 'library.counts')
    await expect(total).toHaveText('12')
    await page.keyboard.press('Control+z')
    await expect(total).toHaveText('2')
    await page.keyboard.press('Control+Shift+z')
    await expect(total).toHaveText('12')
  })
  const [roll] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
  for (const [filename, count] of [['01-negative.bmp', 4], ['02-negative.bmp', 6]] as const) {
    const source = roll.assets.find((a: { filename: string }) => a.filename === filename)
    expect(roll.assets.filter((a: { sourceAssetID?: string }) => a.sourceAssetID === source.id)).toHaveLength(count)
  }
})

test('batch split, replace and undo', async () => {
  const root = sandbox()
  const files = [negative(root), join(root, '02-negative.bmp')]
  copyFileSync(files[0], files[1])
  await run(root, [files], async (page) => {
    await convert(page)
    await page.keyboard.press('Shift+ArrowRight')
    await tab(page, 'frame')
    await click(page, 'inspector.frame.split')
    await expect(feature(page, 'split.batch')).toBeVisible()
    await feature(page, 'split.count').selectOption('2')
    await click(page, 'split.create')
    // The contact sheet mounts only the visible rows on small desktops.
    const total = feature(feature(page, 'library.all'), 'library.counts')
    await expect(total).toHaveText('6')
    await photo(page, '01-negative.bmp').click()
    await click(page, 'inspector.frame.split')
    await confirm(page)
    await expect(feature(page, 'split.replace')).toBeVisible()
    await feature(page, 'split.count').selectOption('3')
    await click(page, 'split.create')
    await expect(total).toHaveText('7')
    await page.keyboard.press('Control+z')
    await expect(total).toHaveText('6')
  })
  const [roll] = JSON.parse(readFileSync(join(root, 'library.json'), 'utf8'))
  expect(roll.assets).toHaveLength(6)
  for (const source of roll.assets.filter((a: { sourceAssetID?: string }) => !a.sourceAssetID))
    expect(roll.assets.filter((a: { sourceAssetID?: string }) => a.sourceAssetID === source.id)).toHaveLength(2)
})

// Reopen persisted records that a new import cannot produce, including
// proposals made before the isPendingReview flag was added.
test('retry a failed export, review legacy dust and unlink a missing LUT', async () => {
  const root = sandbox()
  const file = negative(root)
  await run(root, [[file]], async (page) => {
    await convert(page)
    await page.keyboard.press('Control+Shift+e')
    await click(page, 'export.share')
    await click(page, 'export.enqueue')
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
  })
  const lib = join(root, 'library.json')
  const data = JSON.parse(readFileSync(lib, 'utf8'))
  const adj = data[0].assets[0].adjustments
  adj.colorLookID = crypto.randomUUID()
  adj.healSpots = [
    {
      id: crypto.randomUUID(),
      points: [{ x: 0.2, y: 0.3 }],
      source: { x: 0.25, y: 0.45 },
      feather: 0.35,
      opacity: 1,
      radius: 0.012,
      origin: 'automatic',
      isEnabled: false,
      isSourceManual: false,
      mode: 'heal',
    },
  ]
  writeFileSync(lib, JSON.stringify(data))
  const q = join(root, 'queue.json')
  const queue = JSON.parse(readFileSync(q, 'utf8'))
  queue.jobs[0].status = 'failed'
  queue.jobs[0].failureMessage = 'I/O'
  writeFileSync(q, JSON.stringify(queue))
  await run(root, [], async (page) => {
    await expect(feature(page, 'preview.status')).toBeVisible()
    await expect(feature(page, 'preview.loading')).toHaveCount(0)
    await expect(feature(page, 'preset.missing')).toBeVisible()
    await expect(feature(page, 'preview.degraded')).toContainText('LUT')
    await expect(feature(page, 'contact.degraded')).toBeVisible()
    await expect
      .poll(() =>
        feature(page, 'contact.select')
          .locator('canvas')
          .evaluate((c) => (c as HTMLCanvasElement).width),
      )
      .toBe(240)
    await tab(page, 'color')
    await click(page, 'inspector.color.unlink')
    await expect(feature(page, 'preview.degraded')).toHaveCount(0)
    await tab(page, 'local')
    await click(page, 'heal.accept')
    await expect(feature(page, 'heal.accept')).toHaveCount(0)
    await page.keyboard.press('Control+z')
    await click(page, 'heal.discard')
    await expect(feature(page, 'heal.accept')).toHaveCount(0)
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.failed')).toBeVisible()
    await click(page, 'queue.retry')
    await expect(feature(page, 'queue.reveal')).toBeVisible()
    await page.keyboard.press('Escape')
  })
  expect(JSON.parse(readFileSync(lib, 'utf8'))[0].assets[0].adjustments.healSpots ?? []).toHaveLength(0)
  expect(readdirSync(join(root, 'exports')).length).toBe(2)
})
