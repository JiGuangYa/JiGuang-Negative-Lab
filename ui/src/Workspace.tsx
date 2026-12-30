import { useEffect, useLayoutEffect, useState, useRef, type ReactNode } from 'react'
import { Guide } from './Guide'
import {
  PanelLeft20Filled,
  PanelRight20Filled,
  PanelBottom20Filled,
  DarkTheme20Filled,
  WindowConsole20Regular,
  Info20Filled,
  Warning20Filled,
  ArrowSync20Regular,
  PanelLeft20Regular,
  PanelRight20Regular,
  PanelBottom20Regular,
  ImageAdd20Regular,
  ArrowUndo20Regular,
  ArrowRedo20Regular,
  Wand20Regular,
  ArrowExport20Regular,
  DarkTheme20Regular,
  Search16Regular,
  BookmarkAdd20Regular,
  ChevronDown20Regular,
  Layer20Regular,
  Dismiss20Regular,
} from '@fluentui/react-icons'
import { get, useUI, ui, subscribe, isEmpty, command, client, fail, defaultLayout, rememberLayout, sheet, textScale, pressLightboxCompare } from './store'
import { comparing } from './comparison'
import { useTooltips } from './design/Tooltips'
import { t } from './i18n'
import { Library, Contact } from './Library'
import { Inspector } from './Inspector'
import { MenuBar, type OpenMenu } from './Menus'
import { MaskHint, Preview } from './Preview'
import { Consistency } from './Consistency'
import { TetherBar } from './Tether'
import { Lightbox } from './Lightbox'
import { Sheets, Prompt } from './Sheets'
import { Action } from './Action'
import { B, Menu, Sheet, below, clamp, composing } from './design/Controls'
import { SecondDisplay } from './SecondDisplay'
import { execute, stripKey, fineTune, printerKeys, printerStep, holdMilliseconds, shortcut, takesHand, keyOf, activeJobs, can, convertTitle, rowLabel } from './commands'
import { searchFields } from './bridge/generated/spec'
import s from './Workspace.module.css'
function Toolbar() {
  useUI((s) => s.state.shortcutOverrides)
  const [menu, open] = useState<OpenMenu>()
  const jobs = useUI((s) => s.state.exportJobs),
    previous = useUI((s) => s.state.previousExportSummary),
    paused = useUI((s) => s.state.queuePaused),
    protection = useUI((s) => s.state.protection),
    search = useUI((s) => s.state.searchText),
    strip = useUI((s) => s.state.preferences.showsFilmstrip && !s.photoOnly),
    sidebar = useUI((s) => s.sidebar && !s.photoOnly),
    inspector = useUI((s) => s.inspector && !s.photoOnly && !isEmpty(s)),
    compare = useUI((s) => s.compare),
    undo = useUI(() => rowLabel({ command: 'undo' })),
    redo = useUI(() => rowLabel({ command: 'redo' })),
    convert = useUI((s) => convertTitle(s))
  const [suggest, show] = useState(false)
  const [choice, choose] = useState(-1)
  const prefix = suggest && search.split('"').length % 2 ? search.match(/(?:^|\s)-?([^\s:：]+)$/)?.[1] : undefined
  const options = prefix ? Object.keys(searchFields).filter((k) => k.startsWith(prefix.toLowerCase())) : []
  const complete = (field: string) => {
    const searchText = search.slice(0, -prefix!.length) + field + ':'
    command({ type: 'browse', values: { searchText } })
    choose(-1)
  }
  const failed = jobs.filter((j) => j.status === 'failed').length,
    pending = jobs.filter((j) => ['queued', 'running'].includes(j.status)).length
  useEffect(() => {
    void client
      .invoke('host.badge', {
        count: protection === 'locked' ? 0 : pending,
        state:
          protection === 'locked'
            ? 'none'
            : failed
              ? 'error'
              : pending
                ? paused
                  ? 'paused'
                  : 'normal'
                : 'none',
        percent: jobs.length ? Math.round((100 * (jobs.length - pending)) / jobs.length) : 0,
        failed: protection === 'locked' ? 0 : failed,
      })
      .catch(fail)
  }, [pending, failed, protection, paused, jobs.length])
  return (
    <header className={s.title} data-jnl-titlebar="">
      <img width="16" height="16" src="./icon.png" alt="" title={t('app')} />
      <MenuBar menu={menu?.name === 'export' ? undefined : menu} open={open} />
      <div className={'row ' + s.bar}>
        {menu?.name === 'export' && (
          <Menu role="menu" label={t('export')} point={menu.point} close={() => open(undefined)}>
            <Action menu data-feature="export.previous" />
            <Action menu data-feature="export.setup" />
          </Menu>
        )}
        <i />
        <Action
          data-feature="shell.sidebar"
          icon={sidebar ? <PanelLeft20Filled /> : <PanelLeft20Regular />}
          active={sidebar}
        />
        <Action data-feature="shell.import" className="ghost" icon={<ImageAdd20Regular />}>
          <span data-feature="automation.shortcuts-import">{t('shell.import')}</span>
        </Action>
        <i />
        <Action data-feature="edit.undo" label={undo} icon={<ArrowUndo20Regular />} />
        <Action data-feature="edit.redo" label={redo} icon={<ArrowRedo20Regular />} />
        <span className={'grow ' + s.drag} />
        <div className={s.search}>
          <Search16Regular />
          <input
            type="search"
            data-feature="workspace.search"
            placeholder={t('workspace.search')}
            title={t('workspace.search')}
            aria-label={t('workspace.search')}
            value={search}
            onFocus={() => show(true)}
            onBlur={() => show(false)}
            onChange={(e) => {
              show(true)
              choose(-1)
              command({ type: 'browse', values: { searchText: e.target.value } })
            }}
            onKeyDown={(e) => {
              if (composing(e.nativeEvent)) return
              if (options.length && ['ArrowDown', 'ArrowUp', 'Escape'].includes(e.key)) {
                e.preventDefault()
                if (e.key === 'Escape') show(false)
                else choose(e.key === 'ArrowDown' ? (choice + 1) % options.length : choice <= 0 ? options.length - 1 : choice - 1)
                return
              }
              if (e.key === 'Enter' && options[choice]) {
                e.preventDefault()
                return complete(options[choice])
              }
              // On to the results: the arrows browse them.
              if (e.key === 'Enter' || (e.key === 'Escape' && !search)) e.currentTarget.blur()
            }}
          />
          <span aria-hidden="true">{t('search')}</span>
          {!!search.trim() && (
            <Action
              data-feature="album.save-search"
              label={t('album.save-search')}
              disabled={!can('album.new')}
              icon={<BookmarkAdd20Regular />}
              onClick={() => execute('album.new')}
            />
          )}
          {!!options.length && (
            <div className={'acrylic ' + s.fields} role="listbox" data-feature="workspace.search-fields" aria-label={t('workspace.search-fields')}>
              {options.map((field, i) => (
                <button className="ghost" key={field} role="option" aria-selected={i === choice} tabIndex={-1}
                  onMouseDown={(e) => e.preventDefault()} onClick={() => complete(field)}>{field}:</button>
              ))}
            </div>
          )}
        </div>
        <B
          label={t('palette')}
          title={t('palette') + '  ' + keyOf('palette')}
          icon={<WindowConsole20Regular />}
          onClick={() => sheet('palette')}
        />
        <span className="grow" />
        <div className={s.convert}>
          <Action data-feature="edit.convert" label={convert} icon={<Wand20Regular />}>
            <span>{convert}</span>
          </Action>
          <B
            label={t('convertMore')}
            icon={<ChevronDown20Regular />}
            onClick={(e) => open(menu?.point.trigger === e.currentTarget ? undefined : { name: 'convert', point: below(e.currentTarget) })}
          />
        </div>
        <Action
          data-feature="preview.compare"
          icon={compare ? <DarkTheme20Filled /> : <DarkTheme20Regular />}
          active={compare}
        />
        <i />
        <Action
          data-feature="shell.filmstrip"
          icon={strip ? <PanelBottom20Filled /> : <PanelBottom20Regular />}
          active={strip && can('shell.filmstrip')}
        />
        <span data-feature="shell.badge" className={s.badge}>
          <Action data-feature="queue.show" icon={<Layer20Regular />} />
          {failed + pending > 0 && (
            <b style={failed ? { background: 'var(--danger)' } : undefined}>
              {failed + pending > 99 ? '99+' : failed + pending}
            </b>
          )}
        </span>
        <div className={s.convert}>
          <Action data-feature="export.setup" primary icon={<ArrowExport20Regular />}>
            <span>{t('export')}</span>
          </Action>
          <B label={t('export.previous')} title={previous ?? t('export.previous')} aria-haspopup="menu"
            aria-expanded={menu?.name === 'export'} icon={<ChevronDown20Regular />} disabled={!can('export.previous')}
            onClick={(e) => open(menu?.name === 'export' ? undefined : { name: 'export', point: below(e.currentTarget) })}
          />
        </div>
        <i />
        <Action
          data-feature="shell.inspector"
          active={inspector}
          icon={inspector ? <PanelRight20Filled /> : <PanelRight20Regular />}
        />
      </div>
    </header>
  )
}
/** Megabytes the way both systems count them. */
const megabytes = (bytes: number) => (bytes / 1e6).toFixed(1)
function UpdateDownload() {
  const p = useUI((s) => s.updateProgress)
  if (!p?.total) return (
    <>
      <span>{t('update.checking')}</span>
      <progress className={s.download} aria-label={t('update.checking')} />
    </>
  )
  const title = t(p.phase === 'verifying' ? 'update.verifying' : 'update.downloading', p.version)
  return (
    <>
      <strong>{title}</strong>
      <progress className={s.download} data-feature="update.progress" aria-label={title} max={p.total} value={p.received} />
      {/* The title is announced. Numbers that change all the time are not. */}
      <small aria-live="off">
        {p.phase === 'interrupted' ? t('update.interrupted') : t('update.received', megabytes(p.received), megabytes(p.total))}
        {p.phase === 'downloading' && !!p.minutesLeft &&
          ` · ${p.minutesLeft === 1 ? t('update.underMinute') : t('update.minutesLeft', p.minutesLeft)}`}
      </small>
    </>
  )
}
function ImportReview() {
  const request = useUI((s) => s.state.interruptedImport)
  const batch = useUI((s) => !!s.state.batch)
  if (!request) return null
  const reason = t(!request.canResume ? 'import.changed' : batch ? 'studio.converting' : 'import.detail')
  const resolve = (discard: boolean) => command({ type: 'resolveImport', id: request.id, discard })
  return (
    <div role="group" aria-label={t('shell.import-review')} className={s.notice} data-feature="shell.import-review"
      onKeyDown={(e) => { if (e.key === ' ' || e.key === 'Enter') e.stopPropagation() }}>
      <ArrowSync20Regular className="accent" />
      <span className="grow" role="status">
        <strong>{t('import.interrupted', request.count, request.first,
          request.separateRolls ? t('studio.rollPerFolder') : request.destination)}</strong>
        <br />
        <span className="dim" id="import-review-reason">{reason}</span>
      </span>
      <B primary label={t('import.resume')} disabled={!request.canResume || batch} aria-describedby="import-review-reason"
        title={reason} onClick={() => resolve(false)} />
      <B label={t('import.discard')} onClick={() => resolve(true)} />
    </div>
  )
}
function Notices() {
  const state = useUI((s) => s.state),
    [hidden, hide] = useState(false)
  useEffect(() => {
    if (state.update !== 'idle') hide(false)
  }, [state.update, state.availableVersion])
  const busy = state.restartBlocked ?? (!!state.batch || activeJobs())
  return (
    <>
      {state.interruptedImport && !state.protection && <ImportReview />}
      {state.protection && state.rolls.length > 0 && (
        <div role="alert" className={s.notice} data-feature="protection.readonly">
          <Warning20Filled className="warn" />
          <span className="warn">{t(state.protection)}</span>
          {can('protection.recover') && <Action data-feature="protection.recover" />}
        </div>
      )}
      {state.backupWarning && (
        <div role="status" className={s.notice} data-feature="protection.warning">
          <Info20Filled className="accent" />
          {t('protection.warning')}
          <B
            icon={<Dismiss20Regular />}
            label={t('close')}
            onClick={() => command({ type: 'dismissWarning' })}
          />
        </div>
      )}
      {!hidden && state.update !== 'idle' && (
        <div role="status" className={s.notice}>
          <ArrowSync20Regular className="accent" />
          {state.update === 'ready' ? (
            <>
              <strong data-feature="update.ready">{t('update.ready', state.availableVersion)}</strong>
              {busy ? (
                <small data-feature="update.busy">{t('update.restartBusy')}</small>
              ) : (
                <small>{t('update.readyDetail', state.version)}</small>
              )}
              <B data-feature="update.restart" primary disabled={busy} onClick={() => sheet('restart')} />
            </>
          ) : state.update === 'failed' ? (
            <span className="danger" data-feature="update.failed">
              {state.updateFailure ?? t('update.invalidSignature')}
            </span>
          ) : state.update === 'current' ? (
            <span data-feature="update.current">{t('update.upToDateTitle')}</span>
          ) : (
            <UpdateDownload />
          )}
          {state.update === 'checking' ? (
            <B data-feature="update.hide" icon={<Dismiss20Regular />} onClick={() => command({ type: 'hideUpdate' })} />
          ) : (
            <B data-feature="update.dismiss" icon={<Dismiss20Regular />} onClick={() => hide(true)} />
          )}
        </div>
      )}
    </>
  )
}
function Pane({
  children,
  label,
  width,
  min,
  max,
  change,
  right = false,
  scales = true,
}: {
  label: string
  children: ReactNode
  width: number
  min: number
  max: number
  change: (n: number) => void
  right?: boolean
  /** Whether it holds text, which may be larger. */
  scales?: boolean
}) {
  const start = useRef(0),
    text = useUI(textScale),
    // As --text-pane in the style sheet.
    factor = scales ? 1 + (text - 1) * 0.6 : 1
  const handle = (
    <div
      data-feature="workspace.resize"
      role="separator"
      aria-label={t(label)}
      tabIndex={0}
      aria-valuemin={min}
      aria-valuemax={max}
      aria-valuenow={width}
      aria-orientation="vertical"
      className={s.handle}
      onPointerDown={(e) => {
        start.current = e.clientX
        e.currentTarget.setPointerCapture(e.pointerId)
      }}
      onPointerMove={(e) => {
        if (e.currentTarget.hasPointerCapture(e.pointerId)) {
          change(clamp(width + ((e.clientX - start.current) / factor) * (right ? -1 : 1), min, max))
          start.current = e.clientX
        }
      }}
      onKeyDown={(e) => {
        if (['ArrowRight', 'ArrowLeft'].includes(e.key)) {
          e.stopPropagation()
          change(clamp(width + (e.key === 'ArrowRight' ? 8 : -8) * (right ? -1 : 1), min, max))
        }
      }}
    />
  )
  return (
    <aside aria-label={t(label)} className={s.pane} style={{ width: width * factor }}>
      {right && handle}
      {children}
      {!right && handle}
    </aside>
  )
}
export function Workspace() {
  useTooltips()
  const side = useUI((s) => s.sidebar),
    inspector = useUI((s) => s.inspector),
    strip = useUI((s) => s.state.preferences.showsFilmstrip)
  const saved = { ...defaultLayout, ...get().state.preferences.layout }
  const [left, L] = useState(saved.sidebarWidth),
    [middle, M] = useState(saved.contactWidth),
    [right, R] = useState(saved.inspectorWidth),
    [dropping, drop] = useState(false)
  const first = useRef(true)
  useEffect(() => {
    if (first.current) first.current = false
    else rememberLayout({ sidebar: side, inspector, sidebarWidth: left, contactWidth: middle, inspectorWidth: right })
  }, [side, inspector, left, middle, right])
  const empty = useUI(isEmpty),
    // The panes keep their own state and widths meanwhile.
    alone = useUI((s) => s.photoOnly && !isEmpty(s)),
    lightbox = useUI((s) => !!s.state.lightbox),
    sheetOpen = useUI((s) => !!s.sheet),
    error = useUI((s) => s.error),
    prompt = useUI((s) => s.prompt),
    guide = useUI((s) => !!s.guide)
  // Capture before the workspace becomes inert. A command that waits for
  // Studio (e.g. Split strip) may also disable its button before showModal
  // can remember it. Only intervene when native restoration left no focus.
  const covered = lightbox || sheetOpen
  const previous = useRef<HTMLElement>(undefined)
  const wasOpen = useRef(false)
  useLayoutEffect(() => {
    const closing = wasOpen.current && !covered
    wasOpen.current = covered
    if (!closing || document.activeElement !== document.body) return
    const old = previous.current
    if (!old) return
    const selected = '[data-feature="contact.select"][data-focus=true]'
    const target = old?.matches('[data-feature="contact.select"]')
      ? old.closest('[data-feature="contact.grid"]')?.querySelector<HTMLElement>(selected) : old
    target?.focus({ preventScroll: true })
    if (document.activeElement === document.body)
      (document.querySelector<HTMLElement>(selected) ?? document.querySelector<HTMLElement>('nav button'))?.focus()
  }, [covered])
  useEffect(() => {
    // A comparison is replaced on swap or reopen. Remember the one the key changed.
    function originalView() {
      const s = get()
      if (s.state.lightbox) return s.state.lightbox.viewID
      if (comparing(s)) return s.comparison
      if (s.tool === 'none' && !s.overlay && !s.state.testStrip) return 'photo'
    }
    function originalSide() {
      const s = get()
      return s.state.lightbox?.showsOriginal ?? (comparing(s) ? s.comparison!.swapped : s.compare)
    }
    let held: {
      key: string; since: number; photo: string; view: ReturnType<typeof originalView>; before: boolean
      releaseLightbox?: () => Promise<void>
    } | undefined
    // Discard immediately, even if the user comes back before key-up.
    const unsubscribe = subscribe(() => {
      if (!held) return
      if (get().state.selectedAssetID !== held.photo || originalView() !== held.view ||
          (held.view === 'photo' && get().compare === held.before)) held = undefined
    })
    function endOriginalHold() {
      const original = held
      held = undefined
      if (original?.releaseLightbox) void original.releaseLightbox()
      else if (original && originalSide() !== original.before) execute('preview.compare')
    }
    // The magnified cast does the same with its own key.
    let cast: { key: string; since: number; before: boolean } | undefined
    // All one press of a printer key changes is one undo step.
    let press: { key: string; group: string; last: number } | undefined
    function keydown(e: KeyboardEvent) {
      if (e.defaultPrevented || composing(e) || get().sheet || get().guide || get().prompt || get().error) return
      if (stripKey(e)) return e.preventDefault()
      if (takesHand(e)) {
        e.preventDefault()
        return ui({ hand: true })
      }
      const step = printerStep(e)
      if (step) {
        e.preventDefault()
        const now = performance.now(),
          running = e.repeat && press?.key === step
        // The keyboard may repeat faster than an eye can follow.
        if (running && now - press!.last < 90) return
        press = { key: step, group: running ? press!.group : crypto.randomUUID(), last: now }
        return fineTune(step, e.shiftKey, press.group)
      }
      const key = shortcut(e)
      if (key) {
        e.preventDefault()
        if (key === 'preview.cast' && can(key)) cast = { key: e.key.toLowerCase(), since: performance.now(), before: !!get().state.castView }
        if (key === 'preview.compare') {
          held = undefined
          const photo = get().state.selectedAssetID
          if (!e.ctrlKey && photo && can(key)) {
            const press = { key: e.key.toLowerCase(), since: performance.now(), photo, before: originalSide() }
            const box = get().state.lightbox
            if (box) {
              held = { ...press, view: box.viewID, releaseLightbox: pressLightboxCompare(box.viewID) }
              return
            }
            execute(key, true)
            const view = originalView()
            if (view && originalSide() !== press.before) held = { ...press, view }
            return
          }
        }
        execute(key, true)
      }
    }
    function endCastHold() {
      if (cast && !!get().state.castView !== cast.before) void command({ type: 'castView', on: cast.before })
      cast = undefined
    }
    function keyup(e: KeyboardEvent) {
      if (press && printerKeys[e.key.toLowerCase()] === press.key) press = undefined
      if (e.key === ' ' && get().hand) {
        e.preventDefault()
        ui({ hand: false })
      }
      if (cast?.key === e.key.toLowerCase()) {
        if (performance.now() - cast.since >= holdMilliseconds) endCastHold()
        cast = undefined
      }
      if (held?.key === e.key.toLowerCase()) {
        if (performance.now() - held.since >= holdMilliseconds) endOriginalHold()
        else held = undefined
      }
    }
    // The key is released in another window then.
    const blur = () => {
      press = undefined
      endOriginalHold()
      endCastHold()
      ui({ hand: false })
    }
    const focus = (e: FocusEvent) => {
      if (held && e.target instanceof Element && e.target.closest('[role=menu]')) endOriginalHold()
    }
    document.addEventListener('keydown', keydown)
    document.addEventListener('keyup', keyup)
    document.addEventListener('focusin', focus)
    window.addEventListener('blur', blur)
    return () => {
      unsubscribe()
      document.removeEventListener('keydown', keydown)
      document.removeEventListener('keyup', keyup)
      document.removeEventListener('focusin', focus)
      window.removeEventListener('blur', blur)
    }
  }, [])
  return (
    <>
    <div
      className={s.root}
      data-feature="shell.open"
      inert={lightbox}
      onFocusCapture={(e) => {
        if (e.currentTarget.contains(e.target)) previous.current = e.target
      }}
      onContextMenu={(e) => {
        if (!(e.target instanceof HTMLInputElement)) e.preventDefault()
      }}
      onDragStart={(e) => {
        if (!(e.target instanceof HTMLInputElement)) e.preventDefault()
      }}
      onDragOver={(e) => {
        e.preventDefault()
        if (get().state.draggingOut) e.dataTransfer.dropEffect = 'none'
        else if (e.dataTransfer.types.includes('Files')) {
          e.dataTransfer.dropEffect = 'copy'
          drop(true)
        }
      }}
      onDragLeave={(e) => {
        if (!e.relatedTarget) drop(false)
      }}
      onDrop={(e) => {
        e.preventDefault()
        drop(false)
        if (!window.chrome?.webview)
          void command({ type: 'import', paths: [...e.dataTransfer.files].map((f) => f.name) })
      }}
    >
      <Toolbar />
      <Notices />
      <div className={s.content} data-feature="shell.drop">
        {side && !alone && (
          <Pane label="shell.sidebar" width={left} min={162} max={324} change={L}>
            <Library />
          </Pane>
        )}
        {!empty && !alone && <Pane label="contact.grid" scales={false} width={middle} min={154} max={640} change={M}>
          <Contact />
        </Pane>}
        <div className={s.center}>
          <TetherBar />
          {/* The lightbox shows the same photo; one canvas of it is enough. */}
          {!lightbox && <Preview dropping={dropping} />}
          {!lightbox && <MaskHint />}
          <Consistency />
        </div>
        {!empty && !alone && inspector && (
          <Pane label="shell.inspector" width={right} min={312} max={458} right change={R}>
            <Inspector />
          </Pane>
        )}
      </div>
      {strip && !empty && !alone && <Contact strip />}
      {dropping && (
        <div className={s.drop} data-drop-overlay="">
          {!empty && (
            <div role="status" className="floating">
              <ImageAdd20Regular />
              {t('shell.drop')}
            </div>
          )}
        </div>
      )}
    </div>
    {lightbox && <Lightbox />}
      <SecondDisplay />
      <Sheets />
      {guide && <Guide />}
      {prompt && <Prompt />}
      {error && !prompt && (
        <Sheet
          data-feature="workspace.alert"
          title={t('workspace.alert')}
          close={() => ui({ error: undefined })}
          footer={<B primary label={t('update.ok')} onClick={() => ui({ error: undefined })} />}
        >
          <p role="alert">{error}</p>
        </Sheet>
      )}
    </>
  )
}
