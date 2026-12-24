import { useEffect, useState, useRef, type ReactNode } from 'react'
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
  ChevronDown20Regular,
  Layer20Regular,
  Dismiss20Regular,
} from '@fluentui/react-icons'
import { get, useUI, current, ui, command, client, fail, confirmAction, defaultLayout, rememberLayout, sheet } from './store'
import { useTooltips } from './design/Tooltips'
import { t } from './i18n'
import { Library, Contact } from './Library'
import { Inspector, Presets, Ratio } from './Inspector'
import { Preview } from './Preview'
import { Consistency } from './Consistency'
import { TetherBar } from './Tether'
import { Lightbox } from './Lightbox'
import { Sheets, Prompt } from './Sheets'
import { Action } from './Action'
import { B, Sheet, Menu, below, Rating, Colors, clamp, type Position } from './design/Controls'
import { execute, holdMilliseconds, shortcut, takesHand, menuGroups, keyTitle, mark, activeJobs, can } from './commands'
import s from './Workspace.module.css'
function CommandMenu({ name, point, close }: { name: string; point: Position; close: () => void }) {
  const a = useUI(current),
    tethering = useUI((u) => !!u.state.tether?.session)
  return (
    <Menu point={point} close={close}>
      {menuGroups[name].map((key) => {
        if (key === 'contact.rating' && a)
          return (
            <div key={key} className="row">
              {t(key)}
              <Rating value={a.rating} change={(rating) => mark({ rating })} />
            </div>
          )
        if (key === 'contact.label' && a)
          return (
            <div key={key} className="row">
              {t(key)}
              <Colors value={a.colorLabel} change={(colorLabel) => mark({ colorLabel })} />
            </div>
          )
        if (key === 'inspector.frame.ratio' && a) return <Ratio key={key} a={a} />
        if (key === 'preset.choose' && a) return <Presets key={key} />
        switch (key) {
          case 'shell.about':
            return <Action key={key} menu data-feature="shell.about" />
          case 'shell.histogram':
            return <Action key={key} menu data-feature="shell.histogram" />
          case 'contact.all':
            return <Action key={key} menu data-feature="contact.all" />
          case 'yearbook.show':
            return <Action key={key} menu data-feature="yearbook.show" />
          case 'tether.setup':
            return <Action key={key} menu data-feature="tether.setup" label={t(tethering ? 'command.tetherStop' : 'command.tether')} />
          case 'contact.clear':
            return <Action key={key} menu data-feature="contact.clear" />
          case 'edit.batch':
            return <Action key={key} menu data-feature="edit.batch" />
          case 'update.check':
            return <Action key={key} menu data-feature="update.check" />
          default:
            return <Action menu key={key} data-feature={key} />
        }
      })}
      {name === 'file' && <B data-feature="shell.quit" onClick={quit} />}
      {name === 'help' && (
        <B label={t('palette')} onClick={() => sheet('palette')}>
          {t('palette')}
          <kbd>{keyTitle('Ctrl+k')}</kbd>
        </B>
      )}
    </Menu>
  )
}
export function quit() {
  const end = () => void client.invoke('host.close', {}).catch(fail)
  if (get().state.enabledCommands) {
    void client.invoke('studio.close', {}).then(ok => { if (ok) end() }).catch(fail)
  } else if (get().state.protection) confirmAction(t('shell.quit'), end, t('unsaved'))
  else end()
}
function Toolbar() {
  const [menu, open] = useState<{ name: string; point: Position }>()
  const jobs = useUI((s) => s.state.exportJobs),
    paused = useUI((s) => s.state.queuePaused),
    protection = useUI((s) => s.state.protection),
    search = useUI((s) => s.state.searchText),
    strip = useUI((s) => s.state.preferences.showsFilmstrip),
    sidebar = useUI((s) => s.sidebar),
    inspector = useUI((s) => s.inspector && s.state.rolls.length > 0),
    compare = useUI((s) => s.compare)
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
    <header className={s.title}>
      <div className={'row ' + s.bar} data-jnl-titlebar="">
        <img width="16" height="16" src="./icon.png" alt="" title={t('app')} />
        <nav className="row" data-feature="shell.menu" aria-label={t('shell.menu')}>
          {Object.keys(menuGroups).map((name) => (
            <B
              className="ghost"
              aria-expanded={name === menu?.name}
              onKeyDown={(e) => {
                const el = e.currentTarget
                if (e.key === 'ArrowDown') {
                  e.preventDefault()
                  open({ name, point: below(el) })
                }
                if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
                  e.preventDefault()
                  const parent = el.parentElement!
                  const next =
                    e.key === 'ArrowLeft'
                      ? (el.previousElementSibling ?? parent.lastElementChild)
                      : (el.nextElementSibling ?? parent.firstElementChild)
                  if (next instanceof HTMLElement) next.focus()
                }
              }}
              key={name}
              active={name === menu?.name}
              label={t('menu.' + name)}
              onClick={(e) => open(name === menu?.name ? undefined : { name, point: below(e.currentTarget) })}
            />
          ))}
        </nav>
        <i />
        <Action
          data-feature="shell.sidebar"
          icon={sidebar ? <PanelLeft20Filled /> : <PanelLeft20Regular />}
          active={sidebar}
        />
        <Action data-feature="shell.import" className="ghost" icon={<ImageAdd20Regular />}>
          <span>{t('shell.import')}</span>
        </Action>
        <i />
        <Action data-feature="edit.undo" icon={<ArrowUndo20Regular />} />
        <Action data-feature="edit.redo" icon={<ArrowRedo20Regular />} />
        <span className={'grow ' + s.drag} />
        <label className={s.search}>
          <Search16Regular />
          <input
            type="search"
            data-feature="workspace.search"
            placeholder={t('workspace.search')}
            title={t('workspace.search')}
            aria-label={t('workspace.search')}
            value={search}
            onChange={(e) => command({ type: 'browse', values: { searchText: e.target.value } })}
            onKeyDown={(e) => {
              // On to the results: the arrows browse them.
              if (e.key === 'Enter' || (e.key === 'Escape' && !search)) e.currentTarget.blur()
            }}
          />
          <span aria-hidden="true">{t('search')}</span>
        </label>
        <B
          label={t('palette')}
          title={t('palette') + '  ' + keyTitle('Ctrl+k')}
          icon={<WindowConsole20Regular />}
          onClick={() => sheet('palette')}
        />
        <span className="grow" />
        <div className={s.convert}>
          <Action data-feature="edit.convert" icon={<Wand20Regular />}>
            <span>{t('edit.convert')}</span>
          </Action>
          <B
            label={t('edit.batch')}
            icon={<ChevronDown20Regular />}
            onClick={(e) => open(menu?.point.trigger === e.currentTarget ? undefined : { name: 'develop', point: below(e.currentTarget) })}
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
        <Action data-feature="export.setup" primary icon={<ArrowExport20Regular />}>
          <span>{t('export')}</span>
        </Action>
        <i />
        <Action
          data-feature="shell.inspector"
          active={inspector}
          icon={inspector ? <PanelRight20Filled /> : <PanelRight20Regular />}
        />
      </div>
      {menu && <CommandMenu {...menu} close={() => open(undefined)} />}
    </header>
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
            <span>{t('checking')}</span>
          )}
          <B data-feature="update.dismiss" icon={<Dismiss20Regular />} onClick={() => hide(true)} />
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
}: {
  label: string
  children: ReactNode
  width: number
  min: number
  max: number
  change: (n: number) => void
  right?: boolean
}) {
  const start = useRef(0)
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
          change(clamp(width + (e.clientX - start.current) * (right ? -1 : 1), min, max))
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
    <aside aria-label={t(label)} className={s.pane} style={{ width }}>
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
  const empty = useUI((s) => !s.state.rolls.length),
    lightbox = useUI((s) => !!s.state.lightbox),
    error = useUI((s) => s.error),
    prompt = useUI((s) => s.prompt)
  useEffect(() => {
    // The original's key shows it while it is held; a tap switches.
    let held: number | undefined
    function keydown(e: KeyboardEvent) {
      if (e.defaultPrevented || get().sheet || get().prompt || get().error) return
      if (takesHand(e)) {
        e.preventDefault()
        return ui({ hand: true })
      }
      const key = shortcut(e)
      if (key) {
        e.preventDefault()
        if (key === 'preview.compare') held = e.ctrlKey ? undefined : performance.now()
        execute(key, true)
      }
    }
    function keyup(e: KeyboardEvent) {
      if (e.key === ' ' && get().hand) {
        e.preventDefault()
        ui({ hand: false })
      }
      if (e.key !== '\\' || held === undefined) return
      if (performance.now() - held >= holdMilliseconds) execute('preview.compare')
      held = undefined
    }
    // The key is released in another window then.
    const blur = () => ui({ hand: false })
    document.addEventListener('keydown', keydown)
    document.addEventListener('keyup', keyup)
    window.addEventListener('blur', blur)
    return () => {
      document.removeEventListener('keydown', keydown)
      document.removeEventListener('keyup', keyup)
      window.removeEventListener('blur', blur)
    }
  }, [])
  return (
    <>
    <div
      className={s.root}
      data-feature="shell.open"
      inert={lightbox}
      onContextMenu={(e) => {
        if (!(e.target instanceof HTMLInputElement)) e.preventDefault()
      }}
      onDragStart={(e) => {
        if (!(e.target instanceof HTMLInputElement)) e.preventDefault()
      }}
      onDragOver={(e) => {
        e.preventDefault()
        if (e.dataTransfer.types.includes('Files')) {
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
        {side && (
          <Pane label="shell.sidebar" width={left} min={162} max={324} change={L}>
            <Library />
          </Pane>
        )}
        {!empty && <Pane label="contact.grid" width={middle} min={154} max={640} change={M}>
          <Contact />
        </Pane>}
        <div className={s.center}>
          <TetherBar />
          {/* The lightbox shows the same photo; one canvas of it is enough. */}
          {!lightbox && <Preview dropping={dropping} />}
          <Consistency />
        </div>
        {!empty && inspector && (
          <Pane label="shell.inspector" width={right} min={312} max={458} right change={R}>
            <Inspector />
          </Pane>
        )}
      </div>
      {strip && !empty && <Contact strip />}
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
      <Sheets />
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
