import { displayPath } from '../src/design/paths'
import { render, fireEvent, cleanup, act } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { readableAccent } from '../src/design/accent'
import { Slider } from '../src/design/Controls'
import { connect, createStore, currentRoll, fail, get, receive, revise, ui, useAssets } from '../src/store'
import { Inspector } from '../src/Inspector'
import { lightboxKeys, shortcut, shortcuts } from '../src/commands'
import { t, translate, studioText } from '../src/i18n'
import { Client, binaryFrame, type Receive, type Request, type Pixels } from '../src/bridge/client'
import { webview } from '../src/bridge/transports'
import { mock } from '../src/mock/studio'
import { paste } from '../src/mock/library'
import { equalFrames, filename, appendToken } from '../src/bridge/helpers'
import { defaults } from '../src/bridge/generated/spec'
import { moveEdge } from '../src/mock/strip'
import { resized } from '../src/Geometry'
import { readFileSync } from 'node:fs'
afterEach(cleanup)
it('updates only selectors that changed', () => {
  const s = createStore({ a: 0, b: 0 }),
    rendered = vi.fn()
  function Counter() {
    const a = s.use((s) => s.a)
    rendered()
    return <div>{a}</div>
  }
  const page = render(<Counter />)
  act(() => s.set({ b: 2 }))
  expect(rendered).toHaveBeenCalledTimes(1)
  act(() => s.set({ a: 2 }))
  expect(page.getByText('2')).toBeTruthy()
})
it('map-backed asset selectors observe an in-place delta update', () => {
  const before = get()
  const asset = { id: 'asset', rating: 0 } as any
  const previous = {
    revision: 10,
    rolls: [{ id: 'roll', assets: [asset] }],
    filteredAssets: ['asset'],
    missingOriginals: [],
    preferences: {},
    enabledCommands: [],
    metadata: {},
    selectedAssetID: 'asset',
    exportJobs: [],
  } as any
  receive(previous)
  function Rating() {
    return <span>{useAssets().get('asset')?.rating}</span>
  }
  const page = render(<Rating />)
  const replacement = { ...asset, rating: 4 }
  const delta = {
    baseRevision: 10,
    reuseFilter: true,
    reuseMissing: true,
    state: { ...previous, revision: 11, rolls: [], filteredAssets: [], missingOriginals: [] },
    replacements: [{ roll: 0, index: 0, asset: replacement }],
  } as any
  act(() => receive({ ...previous, revision: 11, rolls: [{ id: 'roll', assets: [replacement] }], filteredAssets: ['asset'] }, delta))
  expect(page.getByText('4')).toBeTruthy()
  ui(before)
})
it('maps shortcuts without consuming input, repeats or IME composition', () => {
  expect(
    shortcut(new KeyboardEvent('keydown', { ctrlKey: true, altKey: true, shiftKey: true, key: 'V' })),
  ).toBe('edit.selective')
  expect(shortcut(new KeyboardEvent('keydown', { key: 'p', repeat: true }))).toBeUndefined()
  expect(shortcut(new KeyboardEvent('keydown', { key: 'r', isComposing: true }))).toBeUndefined()
  for (const tag of ['input', 'textarea'] as const) {
    const input: HTMLElement = document.createElement(tag)
    input.addEventListener('keydown', (e) => expect(shortcut(e)).toBeUndefined())
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'q' }))
  }
})
it('fine steps, reset and numeric commit use the same slider action', () => {
  const change = vi.fn()
  const page = render(
    <Slider label="Exposure" range={[-2, 2, 0.1]} value={0.5} reset={0.25} change={change} />,
  )
  fireEvent.keyDown(page.getByRole('slider'), { key: 'ArrowRight', shiftKey: true })
  fireEvent.doubleClick(page.getByRole('slider'))
  const input = page.getByRole('spinbutton')
  fireEvent.change(input, { target: { value: '9' } })
  fireEvent.blur(input)
  expect(change.mock.calls.map((c) => c[0])).toEqual([0.51, 0.25, 2])
})
it('covers both catalogs and Swift positional placeholders', () => {
  const features = JSON.parse(readFileSync('../parity/features.json', 'utf8'))
  for (const lang of ['en', 'zh-Hans'] as const) {
    for (const f of features) expect(translate(lang, f.id)).toBeTruthy()
    // A key without a name used to take the whole window down with the help page.
    for (const id of [...Object.values(shortcuts), ...Object.values(lightboxKeys)])
      expect(translate(lang, id)).toBeTruthy()
    expect(translate(lang, 'update.ready', '1.2.3')).toContain('1.2.3')
  }
  expect(() => translate('en', 'invalid')).toThrow()
})
const pixel: Pixels = {
  v: 1,
  kind: 'pixels',
  purpose: 'preview',
  revision: 1,
  bufferId: 'test',
  width: 1,
  height: 1,
  rowBytes: 4,
  format: 'rgba8',
  colorSpace: 'srgb',
}
it('resolves unbundled update keys and keeps the installer error detail', () => {
  fail(new Error('update.invalidManifest'))
  expect(get().error).toBe(t('update.invalidManifest'))
  fail(Object.assign(new Error('EACCES'), { code: 'update.installFailed' }))
  expect(get().error).toBe(t('update.installFailed', 'EACCES'))
  ui({ error: undefined })
})
it('discards superseded frames and forwards structured errors', async () => {
  let deliver: Receive
  const requests: Request[] = [],
    draw = vi.fn()
  const client = new Client(
    {
      start: (f) => (deliver = f),
      send: (r) => {
        if (r.kind === 'request') requests.push(r)
      },
    },
    vi.fn(),
  )
  const opts = { renderRevision: 1, original: false, purpose: 'preview', maxDimension: 10, assetID: 'abc' }
  client.preview(opts, draw)
  client.preview(opts, draw)
  expect(requests[1].method).toBe('studio.cancel')
  expect(requests[1].params).toMatchObject({ id: requests[0].id })
  deliver!(pixel, new ArrayBuffer(4))
  expect(draw).not.toHaveBeenCalled()
  deliver!({ ...pixel, revision: 2 }, new ArrayBuffer(4))
  expect(draw).toHaveBeenCalledOnce()
  const report = vi.fn()
  for (const code of ['cancelled', 'render_failed']) {
    client.preview(opts, draw, report)
    deliver!({
      v: 1,
      kind: 'response',
      id: requests.at(-1)!.id,
      ok: false,
      error: { code, message: 'thumbnail' },
    })
    await Promise.resolve()
  }
  expect(report).toHaveBeenCalledOnce()
  expect(report).toHaveBeenCalledWith(expect.objectContaining({ code: 'render_failed' }))
  const promise = client.invoke('studio.state', {})
  deliver!({
    v: 1,
    kind: 'response',
    id: requests.at(-1)!.id,
    ok: false,
    error: { code: 'bad', message: 'test' },
  })
  await expect(promise).rejects.toMatchObject({ code: 'bad' })
})
it('parses binary frames, rejects truncation and releases native buffers synchronously', () => {
  const header = new TextEncoder().encode(JSON.stringify(pixel))
  const bytes = new Uint8Array(header.length + 8)
  new DataView(bytes.buffer).setUint32(0, header.length, true)
  bytes.set(header, 4)
  const receive = vi.fn()
  binaryFrame(bytes.buffer, receive)
  expect(receive.mock.calls[0][1].byteLength).toBe(4)
  expect(() => binaryFrame(bytes.buffer.slice(0, 10), receive)).toThrow()
  const releaseBuffer = vi.fn()
  let listener: (e: unknown) => void
  webview({
    postMessage: vi.fn(),
    releaseBuffer,
    addEventListener: vi.fn((name, cb) => {
      if (name === 'sharedbufferreceived') listener = cb
    }),
  }).start(receive, vi.fn())
  listener!({ getBuffer: () => bytes.buffer, additionalData: pixel })
  expect(releaseBuffer).toHaveBeenCalledWith(bytes.buffer)
})
it('combines one gesture into one undo, preserves redo and strips spatial data on paste', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn()),
    read = () => client.invoke('studio.state', {})
  const s = await read()
  for (const exposure of [0.1, 0.2, 0.3])
    await client.invoke('studio.command', {
      type: 'adjust',
      id: s.selectedAssetID!,
      values: { exposure },
      group: 'same',
    })
  await client.invoke('studio.command', { type: 'undo' })
  expect((await read()).canUndo).toBe(false)
  expect((await read()).rolls[0].assets[0].adjustments.exposure).toBe(defaults.exposure)
  await client.invoke('studio.command', { type: 'redo' })
  expect((await read()).rolls[0].assets[0].adjustments.exposure).toBe(0.3)
  expect(
    paste(defaults, { ...defaults, rotationQuarterTurns: 2, localAdjustments: [], healSpots: [] }),
  ).not.toHaveProperty('rotationQuarterTurns')
})
it('applies a recommended strip template and detaches it on manual edits', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  const read = () => client.invoke('studio.state', {})
  const id = Object.keys((await read()).stripAnalyses)[0]
  await client.invoke('studio.command', { type: 'select', id })
  await client.invoke('studio.command', { type: 'analyzeStrip' })
  const { stripLayout, stripRevision, filmStripTemplates } = await read()
  const templateID = stripLayout?.recommendedTemplateID
  expect(templateID).toBe(filmStripTemplates.find((t) => t.frames.length === 6)?.id)
  const revision = stripRevision!
  await client.invoke('studio.command', { type: 'editStrip', revision, templateID })
  expect((await read()).stripLayout).toMatchObject({ templateID, automatic: false, count: 6 })
  await client.invoke('studio.command', { type: 'editStrip', revision, count: 4 })
  expect((await read()).stripLayout?.templateID).toBeUndefined()
  await client.invoke('studio.command', { type: 'template', action: 'import', paths: ['Rig A', 'Rig B'] })
  const items = (await read()).filmStripTemplates
  expect(items.slice(-2).map((t) => t.name)).toEqual(['Rig A', 'Rig B'])
  expect((await read()).stripLayout?.count).toBe(4)
})

it('uses each strip’s own detections, skips an unrecognized primary and undoes the batch together', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  const read = () => client.invoke('studio.state', {})
  const before = await read()
  const [six, four] = Object.keys(before.stripAnalyses)
  await client.invoke('studio.command', { type: 'browse', values: { selectedSection: 'allPhotos' } })
  await client.invoke('studio.command', { type: 'select', id: six })
  await client.invoke('studio.command', { type: 'select', id: four, mode: 'toggle' })
  await client.invoke('studio.command', { type: 'select', id: before.selectedAssetID, mode: 'toggle' })
  await client.invoke('studio.command', { type: 'analyzeStrip' })
  const revision = (await read()).stripRevision!
  expect((await read()).stripLayout?.batchPerStrip).toBe(false)
  const perStrip = () => client.invoke('studio.command', { type: 'editStrip', revision, batchPerStrip: true })
  await perStrip()
  expect((await read()).stripLayout).toMatchObject({ batchPerStrip: true, frames: [], canCommit: true })
  await client.invoke('studio.command', { type: 'editStrip', revision, count: 3 })
  expect((await read()).stripLayout?.batchPerStrip).toBe(false)
  await perStrip()
  await client.invoke('studio.command', { type: 'split', revision })
  const result = await read()
  const children = result.rolls.flatMap((roll) => roll.assets).filter((asset) => asset.sourceAssetID)
  expect(children.filter((asset) => asset.sourceAssetID === six)).toHaveLength(6)
  expect(children.filter((asset) => asset.sourceAssetID === four)).toHaveLength(4)
  expect(result.selectedAssetIDs).toHaveLength(10)
  await client.invoke('studio.command', { type: 'undo' })
  expect((await read()).rolls).toEqual(before.rolls)
  expect((await read()).canUndo).toBe(false)
})

it('keeps the grab offset of an edge and prevents neighboring split edges from crossing', () => {
  // Grabbed 0.02 beside the edge, it stays 0.02 beside the pointer.
  const rect = resized({ x: 0.1, y: 0, width: 0.8, height: 1 }, 'left', { x: 0.32, y: 0.5 }, { x: 0.12, y: 0.4 })
  expect(rect.x).toBeCloseTo(0.3)
  expect(rect.x + rect.width).toBeCloseTo(0.9)
  expect(resized(rect, 'left', { x: 2, y: 0 }, { x: 0, y: 0 }).width).toBeCloseTo(0.05)
  const frames = moveEdge(equalFrames(6), 0, 'right', 0.98, false)
  expect(frames[0].crop.x + frames[0].crop.width).toBeLessThan(frames[1].crop.x)
})

it('commits the Info roll archive once per field and uses its values in search and export', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  const previous = get()
  vi.stubGlobal('ResizeObserver', class {
    observe() {}
    disconnect() {}
  })
  try {
    connect(client)
    await client.invoke('studio.command', { type: 'preferences', values: { showHistogram: false } })
    ui({ tab: 'info' })
    const view = render(<Inspector />)
    const archive = view.container.querySelector('[data-feature="inspector.info.roll-archive"]')!
    expect(archive.querySelectorAll('input,textarea')).toHaveLength(4)
    const camera = view.getByLabelText(t('archive.filmCamera')) as HTMLInputElement
    fireEvent.change(camera, { target: { value: 'Leica' } })
    fireEvent.change(camera, { target: { value: ' Leica / M6 ' } })
    expect(get().state.canUndo).toBe(false)
    fireEvent.blur(camera)
    expect(camera.value).toBe('Leica / M6')
    await act(async () => client.invoke('studio.command', { type: 'undo' }))
    expect(get().state.canUndo).toBe(false)
    expect(camera.value).toBe('')
    await act(async () => client.invoke('studio.command', { type: 'redo' }))
    const iso = view.getByLabelText(t('archive.ratedISO')) as HTMLInputElement
    iso.focus()
    fireEvent.change(iso, { target: { value: '400' } })
    fireEvent.keyDown(iso, { key: 'Enter' })
    const roll = currentRoll(get())!
    expect(roll).toMatchObject({ filmCamera: 'Leica / M6', ratedISO: 400 })
    const recipe = { ...get().state.exportRecipe, filenameTemplate: '{camera}-{iso}' }
    expect(filename(roll.assets[0], roll, 1, recipe)).toBe('Leica M6-ISO400-JNL.jpg')
    const unicode = { ...roll, filmCamera: 'a'.repeat(119) + '📷' }
    expect(filename(roll.assets[0], unicode, 1, recipe)).toBe(unicode.filmCamera + '-JNL.jpg')
    const blank = { ...roll, filmCamera: undefined, ratedISO: undefined }
    expect(filename(roll.assets[0], blank, 1, { ...recipe, filenameTemplate: '{camera}{iso}' })).toBe('KAM_001-JNL.jpg')
    await act(async () => client.invoke('studio.command', { type: 'browse', values: { searchText: 'ISO 400' } }))
    expect(get().state.filteredAssets).toContain(roll.assets[0].id)
    fireEvent.change(iso, { target: { value: '102401' } })
    fireEvent.blur(iso)
    expect(get().state.filteredAssets).toHaveLength(0)
  } finally {
    cleanup()
    ui(previous)
    vi.unstubAllGlobals()
  }
})

it('matches Swift export naming for separators, unknown tokens, suffixes and Gregorian dates', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  const { rolls, exportRecipe } = await client.invoke('studio.state', {})
  const roll = { ...rolls[0], name: 'East / West' }
  const date = new Date(2026, 10, 7)
  expect(appendToken(appendToken(undefined, 'roll'), 'seq')).toBe('{roll}-{seq}')
  expect(appendToken('{roll}_', 'name')).toBe('{roll}_{name}')
  expect(
    filename(
      roll.assets[0],
      roll,
      3,
      { ...exportRecipe, filenameTemplate: '{roll}-{seq}-{date}-{typo}', filenameSuffix: '../-Print' },
      date,
    ),
  ).toBe('East West-003-20261107-{typo}-Print.jpg')
})

it('keeps compatible shell accents and bounds extreme values for both themes', () => {
  expect(readableAccent('#88d8ed', false)).toBe('#88d8ed')
  expect(readableAccent('#006280', true)).toBe('#006280')
  expect(readableAccent('#ffffff', true)).not.toBe('#ffffff')
  expect(readableAccent('#000000', false)).not.toBe('#000000')
  expect(readableAccent('#bad', true)).toBeUndefined()
})
it('aborts pixel URL fallback when a newer revision replaces it', async () => {
  let deliver: Receive
  const draw = vi.fn(),
    fail = vi.fn()
  const client = new Client({ start: (f) => (deliver = f), send: vi.fn() }, fail)
  const opts = { renderRevision: 1, original: false, purpose: 'preview', maxDimension: 10, assetID: 'a' }
  const fetchMock = vi.fn(
    (_url: string, { signal }: { signal: AbortSignal }) =>
      new Promise((_, reject) => signal.addEventListener('abort', () => reject(Error('aborted')))),
  )
  vi.stubGlobal('fetch', fetchMock)
  try {
    client.preview(opts, draw)
    deliver!(pixel)
    client.preview(opts, draw)
    expect(fetchMock.mock.calls[0][1].signal.aborted).toBe(true)
    deliver!({ ...pixel, revision: 2 }, new ArrayBuffer(4))
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(fail).not.toHaveBeenCalled()
    expect(draw).toHaveBeenCalledOnce()
  } finally {
    vi.unstubAllGlobals()
  }
})

it('formats Studio keys with opaque arguments, including literal names that look like commands', () => {
  const phrase = (key: string, ...args: string[]) => [{ key: 'studio.' + key, arguments: args }]
  expect(studioText(phrase('splitAgain', '富士 “%@” 01.tif'), 'en')).toBe('Split “富士 “%@” 01.tif” again?')
  expect(studioText(phrase('roll', '72', '6'), 'en')).toBe('Aperture 72% · Film base from 6 frames')
  expect(studioText(phrase('border', '72'), 'zh-Hans')).toBe('画幅识别 72% · 色罩已中和')
  expect(studioText(phrase('queueSave', 'EIO 42'), 'en')).toBe('Could not save the export queue. EIO 42')
  expect(studioText(phrase('suggestTemplate', '6', '2026-12-20 1930'), 'en')).toBe('My 6-frame layout 2026-12-20 1930')
  expect(studioText(phrase('removeLUTText', '1', '0'), 'en')).toContain('one frame.')
  expect(studioText(phrase('literal', '取消'), 'en')).toBe('取消')
  expect(studioText(phrase('cancel'), 'en')).toBe('Cancel')
  expect(studioText([{ key: 'studio.labeled', arguments: [''], argumentKeys: { 0: 'red' } }], 'en')).toBe('Set label to Red')
})
it('displays Windows paths without losing UNC hosts or decoding raw picker paths', () => {
  expect(displayPath('file:///C:/Roll%201/%E5%BA%95.tif')).toBe('C:\\Roll 1\\底.tif')
  expect(displayPath('file://lab/Raw%20Files/01.tif')).toBe('\\\\lab\\Raw Files\\01.tif')
  expect(displayPath('C:/Roll%20/01.tif')).toBe('C:\\Roll%20\\01.tif')
  expect(displayPath('/tmp/a.tif')).toBe('/tmp/a.tif')
})

it('bounds scrolling without shared buffers and releases late URL metadata', async () => {
  let deliver: Receive
  const requests: Request[] = [], released: string[] = []
  const report = vi.fn()
  const client = new Client({
    start: (f) => (deliver = f),
    send: (m) => {
      if (m.kind === 'event') {
        if (m.event === 'ui.releasePixels') released.push((m.payload as { bufferId: string }).bufferId)
      } else if (m.method === 'studio.cancel') {
        deliver({ v: 1, kind: 'response', id: m.id, ok: true, result: null })
      } else requests.push(m)
    },
  }, report)
  client.usePixelURLs(true)
  const opts = { renderRevision: 1, assetID: 'a', original: false, maxDimension: 240 }
  const cancel = Array.from({ length: 100 }, (_, i) =>
    client.preview({ ...opts, purpose: 'thumb' + i }, vi.fn()))
  expect(requests).toHaveLength(6)
  vi.stubGlobal('fetch', vi.fn(() => new Promise(() => {})))
  try {
    deliver!({ ...pixel, purpose: 'thumb0', bufferId: 'active' })
    cancel.forEach((stop) => stop())
    deliver!({ ...pixel, revision: 2, purpose: 'thumb1', bufferId: 'abandoned' })
    expect(released).toEqual(['active', 'abandoned'])
    const draw = vi.fn()
    client.preview({ ...opts, purpose: 'preview' }, draw)
    await vi.waitFor(() => expect(requests).toHaveLength(7))
    deliver!({ ...pixel, revision: 101 }, new ArrayBuffer(4))
    expect(draw).toHaveBeenCalledOnce()
    expect(report).not.toHaveBeenCalled()
  } finally { vi.unstubAllGlobals() }
})

it('keeps two quick edits of one structure apart', async () => {
  const client = new Client(mock(new URLSearchParams()), vi.fn())
  connect(client)
  const state = await client.invoke('studio.state', {})
  ui({ state, assets: new Map(state.rolls.flatMap((r) => r.assets.map((a) => [a.id, a]))) })
  const mono = { isEnabled: true, filter: 'none', filterStrength: 1, toning: 'sepia', toningStrength: 0.5, paperWarmth: 0 } as const
  // No state has arrived in between, so the photo on screen is still in colour.
  revise('monochrome', () => mono)
  revise('monochrome', (v) => ({ ...v!, toningStrength: 0.8 }))
  revise('monochrome', (v) => ({ ...v!, paperWarmth: -0.3 }))
  await vi.waitFor(() =>
    expect(get().assets.get(state.selectedAssetID!)?.adjustments.monochrome).toEqual({
      ...mono, toningStrength: 0.8, paperWarmth: -0.3,
    }),
  )
})
