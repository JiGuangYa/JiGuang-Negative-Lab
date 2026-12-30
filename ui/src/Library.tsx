import { sharesRange } from './film'
import { canFindFixedDust, canFindRetakes } from './commands'
import { ScrollViewer } from './design/ScrollViewer'
import { dragPhoto } from './dragOut'
import { upload } from './bridge/client'
import { useEffect, useLayoutEffect, useMemo, useRef, useState, memo, type MouseEvent } from 'react'
import {
  bundleIcon,
  ArrowSync16Regular,
  PaintBrush16Regular,
  Grid16Filled,
  SquareHintArrowBack16Regular,
  CheckmarkCircle16Filled,
  Star16Filled,
  LockClosed16Filled,
  SquareMultiple16Regular,
  Settings20Regular,
  Keyboard20Regular,
  ChevronLeft20Regular,
  ChevronRight20Regular,
  ImageMultiple20Regular,
  ImageMultiple20Filled,
  History20Regular,
  History20Filled,
  Options20Regular,
  Options20Filled,
  Heart20Regular,
  Heart20Filled,
  Heart16Filled,
  DarkTheme20Regular,
  DarkTheme20Filled,
  Delete20Regular,
  Delete20Filled,
  Filter20Filled,
  FolderSearch20Regular,
  FolderProhibited20Regular,
  FolderProhibited20Filled,
  VideoClip20Regular,
  VideoClip20Filled,
  MoreHorizontal20Regular,
  Filter20Regular,
  ArrowSort20Regular,
  Warning16Regular,
  ChevronDown20Regular,
  Add20Regular,
  Search16Regular,
  Dismiss16Regular,
  ChevronRight16Regular,
  GroupList20Regular,
  ImageStack20Filled,
  ImageStack20Regular,
} from '@fluentui/react-icons'
import { t } from './i18n'
import { get, ui, useAssets, useRollFor, useUI, command, client, fail, rememberLayout, missingIn, textScale } from './store'
import { Action } from './Action'
import { GuideLink } from './Guide'
import { Badge, B, Menu, MenuItem, SubMenu, below, type Position, Pick, Check, Rating, Colors, Dot, composing } from './design/Controls'
import { labels, ranges } from './bridge/generated/spec'
import type { LibrarySection, FilmAsset, FilmRoll, RollGroup, LibraryFilter, PhotoAlbumState, SmartAlbum } from './bridge/generated/studio'
import { albumAction, albumEditRefusal, can, canRoll, execute, mark, ownAlbum, rollCommand, rowLabel, rowRefusal } from './commands'
import { developed, filmKind, spokenName, stitchPart } from './film'
import s from './Library.module.css'
const ImageMultiple20 = bundleIcon(ImageMultiple20Filled, ImageMultiple20Regular)
const History20 = bundleIcon(History20Filled, History20Regular)
const Options20 = bundleIcon(Options20Filled, Options20Regular)
const Heart20 = bundleIcon(Heart20Filled, Heart20Regular)
const VideoClip20 = bundleIcon(VideoClip20Filled, VideoClip20Regular)
const DarkTheme20 = bundleIcon(DarkTheme20Filled, DarkTheme20Regular)
const FolderProhibited20 = bundleIcon(FolderProhibited20Filled, FolderProhibited20Regular)
const Filter20 = bundleIcon(Filter20Filled, Filter20Regular)
const Delete20 = bundleIcon(Delete20Filled, Delete20Regular)
const ImageStack20 = bundleIcon(ImageStack20Filled, ImageStack20Regular)
type RollMenu = { r?: FilmRoll; album?: SmartAlbum | PhotoAlbumState; point: Position }
function Row({
  open,
  id,
  icon: Icon,
  r,
  album,
  'data-feature': name,
}: {
  open: (menu: RollMenu) => void
  id: LibrarySection
  icon: typeof ImageMultiple20Regular
  r?: FilmRoll
  album?: SmartAlbum | PhotoAlbumState
  'data-feature': string
}) {
  const section = useUI((s) => s.state.selectedSection),
    counts = useUI((s) => s.state.counts),
    selected = useUI((s) => (album ? s.state.selectedAlbumID : s.state.selectedRollID))
  const missing = useUI((s) => missingIn(s.state))
  const item = r ?? album,
    hasMenu = !!item || id === 'trash'
  const active = section === id && (!item || item.id === selected)
  const label = item?.name ?? t(name)
  return (
    <div
      className={s.entry}
      data-takes={r ? 'roll ' + r.id : album && !('rules' in album) ? 'album ' + album.id : undefined}
      onKeyDown={(e) => {
        if (hasMenu && e.shiftKey && e.key === 'F10') {
          e.preventDefault()
          const { left, bottom } = e.currentTarget.getBoundingClientRect()
          open({ r, album, point: { x: left, y: bottom } })
        }
      }}
      onContextMenu={(e) => {
        if (hasMenu) {
          e.preventDefault()
          open({ r, album, point: { x: e.clientX, y: e.clientY } })
        }
      }}
    >
      <B
        data-feature={name}
        label={label}
        className={s.item}
        active={active}
        onClick={() => command({ type: 'browse', values: { selectedSection: id, selectedRollID: r?.id, selectedAlbumID: album?.id } })}
      >
        <Icon filled={active} />
        <span className="cut grow">{label}</span>
        {r?.flatFieldProfile?.isEnabled && <CheckmarkCircle16Filled className="good" />}
        {r?.assets.some((a) => missing.has(a.id)) && <Warning16Regular className="warn" />}
        <span data-feature="library.counts">
          <Badge>{counts[item?.id ?? id] ?? 0}</Badge>
        </span>
      </B>
      {hasMenu && (
        <B
          className={s.more}
          data-feature="library.roll-menu"
          icon={<MoreHorizontal20Regular />}
          onClick={(e) => open({ r, album, point: below(e.currentTarget) })}
        />
      )}
    </div>
  )
}
function RollFilter() {
  // Typing is quicker than the answers of the host.
  const [text, type] = useState(get().state.rollList.filter)
  const filter = (value: string) => {
    type(value)
    void command({ type: 'rollList', action: 'filter', value })
  }
  return (
    <div className={s.filter} data-feature="library.roll-filter">
      <Search16Regular />
      <input
        type="text"
        aria-label={t('library.roll-filter')}
        placeholder={t('library.roll-filter')}
        maxLength={200}
        value={text}
        onChange={(e) => filter(e.target.value)}
        onKeyDown={(e) => {
          if (composing(e.nativeEvent)) return
          if (e.key === 'Enter') {
            void command({ type: 'rollList', action: 'open' })
            e.currentTarget.blur()
          }
          if (e.key === 'Escape') {
            e.stopPropagation()
            if (text) filter('')
            else e.currentTarget.blur()
          }
        }}
      />
      {text && <B label={t('library.roll-clear')} icon={<Dismiss16Regular />} onClick={() => filter('')} />}
    </div>
  )
}
/** The rolls under their headings. The open one never leaves the list. */
function Rolls({ open }: { open: (menu: RollMenu) => void }) {
  const rolls = useUI((s) => s.state.rolls),
    { groups, grouping, filter, other } = useUI((s) => s.state.rollList),
    many = useUI(() => can('library.roll-filter'))
  const byID = useMemo(() => new Map(rolls.map((r) => [r.id, r])), [rolls])
  const row = (id: string) => {
    const r = byID.get(id)
    return r && <Row open={open} id="roll" icon={VideoClip20} data-feature="library.roll" r={r} key={id} />
  }
  const heading = ({ id, title, count, isFolded }: RollGroup) => {
    const name = title || t('rolls.noStock')
    return (
      <button
        type="button"
        className={'ghost ' + s.group}
        data-feature="library.roll-group"
        aria-expanded={!isFolded}
        aria-label={t('rolls.count', name, count)}
        disabled={!!filter.trim()}
        onClick={() => command({ type: 'rollList', action: 'toggle', value: id })}
      >
        <ChevronRight16Regular />
        <span className="cut grow">{name}</span>
        <span>{count}</span>
      </button>
    )
  }
  return (
    <>
      {many && <RollFilter />}
      {groups.map((group) => (
        <div key={group.id} role={grouping === 'none' ? undefined : 'group'} aria-label={grouping === 'none' ? undefined : group.title || t('rolls.noStock')}>
          {grouping !== 'none' && heading(group)}
          {group.rolls.map(row)}
        </div>
      ))}
      <div role="status">
        {!groups.length && !!filter.trim() && <small className={s.note} data-feature="library.roll-none">{t('library.roll-none')}</small>}
        {other && <small className={s.note} data-feature="library.roll-other">{t('library.roll-other')}</small>}
      </div>
      {other && row(other)}
    </>
  )
}
export function Library() {
  const section = useUI((s) => s.state.selectedSection)
  const roll = useUI((s) => s.state.selectedRollID)
  const own = useUI((s) => s.state.photoAlbums)
  const refusal = useUI(albumEditRefusal)
  const albums = useUI((s) => s.state.smartAlbums),
    album = useUI((s) => s.state.selectedAlbumID)
  const pane = useRef<HTMLDivElement>(null)
  const previous = useRef<number>(undefined)
  useLayoutEffect(() => {
    const item = pane.current?.querySelector<HTMLElement>('button[aria-pressed=true]')
    if (!item) return
    const top = item.parentElement!.offsetTop
    item.style.setProperty('--from', (previous.current === undefined ? 0 : previous.current - top) + 'px')
    previous.current = top
  }, [section, roll, album])
  const list = useUI((s) => s.state.rollList),
    many = useUI(() => can('library.roll-filter'))
  const [grouping, group] = useState<Position>()
  const [menu, open] = useState<RollMenu>()
  const toggle = (next: RollMenu) =>
    open(next.point.trigger && next.point.trigger === menu?.point.trigger ? undefined : next)
  const r = menu?.r
  // The same rules as for the roll menu of the title bar.
  const of = (name: string) => rollCommand(name, r)
  return (
    <div ref={pane} className={s.sidebar}>
      <ScrollViewer className={s.list}>
        <h2>{t('library')}</h2>
        <Row open={toggle} id="allPhotos" icon={ImageMultiple20} data-feature="library.all" />
        <Row open={toggle} id="recentImports" icon={History20} data-feature="library.imports" />
        <Row open={toggle} id="recentlyEdited" icon={Options20} data-feature="library.edited" />
        <Row open={toggle} id="favorites" icon={Heart20} data-feature="library.favorites" />
        <h2>
          {t('library.roll')}
          <span className={s.tools}>
            {many && (
              <B
                label={t('menu.rollList')}
                icon={<GroupList20Regular />}
                aria-haspopup="menu"
                onClick={(e) => group(grouping ? undefined : below(e.currentTarget))}
              />
            )}
            <span className="row">
              <Action data-feature="shell.import" icon={<Add20Regular />} />
              <GuideLink topic="copying" />
            </span>
          </span>
        </h2>
        <Rolls open={toggle} />
        <h2>
          {t('menu.photoAlbums')}
          <Action data-feature="album.create" label={t('command.newPhotoAlbum')} icon={<Add20Regular />} />
        </h2>
        {own.map((album) => (
          <Row open={toggle} id="smartAlbum" icon={ImageStack20} data-feature="album.own" album={album} key={album.id} />
        ))}
        <h2>
          {t('smart')}
          <Action data-feature="album.new" aria-description={refusal} icon={<Add20Regular />} />
        </h2>
        {albums.map((album) => (
          <Row open={toggle} id="smartAlbum" icon={Filter20} data-feature="album.open" album={album} key={album.id} />
        ))}
        <Row open={toggle} id="unconverted" icon={DarkTheme20} data-feature="library.unconverted" />
        <Row open={toggle} id="missingOriginals" icon={FolderProhibited20} data-feature="library.missing" />
        <hr />
        <Row open={toggle} id="trash" icon={Delete20} data-feature="library.trash" />
      </ScrollViewer>
      <div className={s.bottom}>
        <Action data-feature="shell.settings" icon={<Settings20Regular />} className="ghost">
          <span>{t('shell.settings')}</span>
        </Action>
        <Action data-feature="shell.help" icon={<Keyboard20Regular />} className="ghost">
          <span>{t('shell.help')}</span>
        </Action>
      </div>
      {grouping && (
        <Menu role="menu" label={t('menu.rollList')} point={grouping} close={() => group(undefined)}>
          <MenuItem radio checked={list.grouping === 'none'} data-feature="library.group-none" label={t('library.group-none')} onClick={() => execute('library.group-none')} />
          <MenuItem radio checked={list.grouping === 'year'} data-feature="library.group-year" label={t('library.group-year')} onClick={() => execute('library.group-year')} />
          <MenuItem radio checked={list.grouping === 'stock'} data-feature="library.group-stock" label={t('library.group-stock')} onClick={() => execute('library.group-stock')} />
        </Menu>
      )}
      {menu && (
        <Menu point={menu.point} close={() => open(undefined)}>
          {r ? (
            <>
              <B data-feature="library.add" {...of('library.add')} />
              <SubMenu name="copyStand">
                <MenuItem data-feature="library.tether" {...of('library.tether')} />
                <MenuItem label={t('command.scanRigs')} onClick={() => command({ type: 'scanRigs', action: 'open', rollID: r.id })} />
                <hr />
                <MenuItem label={t('command.retakes')} disabled={!canFindRetakes(r)} title={!canFindRetakes(r) ? t('retake.need') : undefined}
                  onClick={() => command({ type: 'retakes', action: 'open', rollID: r.id })} />
                <MenuItem data-feature="library.fixed-dust" label={t('command.fixedDust')} disabled={!canFindFixedDust(r)}
                  title={!canFindFixedDust(r) ? t('studio.fixedDustFew') : undefined}
                  onClick={() => command({ type: 'fixedDust', action: 'open', rollID: r.id })} />
              </SubMenu>
              <SubMenu name="orientation" data-feature="library.orientation">
                {(['camera', 'ignore'] as const).map((policy) => (
                  <MenuItem
                    key={policy}
                    radio
                    label={t(policy)}
                    checked={(r.rawOrientationPolicy ?? 'camera') === policy}
                    disabled={!canRoll('library.orientation', r)}
                    onClick={() => command({ type: 'roll', id: r.id, action: policy })}
                  />
                ))}
              </SubMenu>
              <SubMenu name="rollFilmKind">
                <MenuItem radio checked={filmKind(r) === 'negative'} data-feature="library.negatives" {...of('library.negatives')} />
                <MenuItem radio checked={filmKind(r) === 'blackAndWhite'} data-feature="library.black-and-white" {...of('library.black-and-white')} />
                <MenuItem radio checked={filmKind(r) === 'slide'} data-feature="library.slides" {...of('library.slides')} />
                <hr />
                <MenuItem data-feature="library.stock" {...of('library.stock')} />
              </SubMenu>
              <hr />
              <B data-feature="library.batch" {...of('library.batch')} />
              <B data-feature="library.level" {...of('library.level')} />
              <SubMenu name="evenness">
                <MenuItem data-feature="library.consistency" {...of('library.consistency')} />
                <hr />
                <MenuItem data-feature="library.whites" {...of('library.whites')} />
                <MenuItem data-feature="library.white-source" {...of('library.white-source')} />
                <MenuItem data-feature="library.shared-range" checked={sharesRange(r)} {...of('library.shared-range')} />
              </SubMenu>
              <hr />
              <SubMenu name="rollOutput">
                <MenuItem data-feature="library.export" {...of('library.export')} />
                <MenuItem data-feature="library.export-changed" {...of('library.export-changed')} />
                <MenuItem data-feature="lightbox.video" label={t('windows.video.export')}
                  onClick={() => command({ type: 'videoExport', action: 'start', rollID: r.id })} />
                <hr />
                <MenuItem data-feature="library.contact-sheet" {...of('library.contact-sheet')} />
                <MenuItem data-feature="library.web-album" {...of('library.web-album')} />
                <hr />
                <MenuItem data-feature="library.package" {...of('library.package')} />
              </SubMenu>
              <B data-feature="library.records" {...of('library.records')} />
              <hr />
              <B data-feature="library.rename" {...of('library.rename')} />
              <B data-feature="library.new-photos" {...of('library.new-photos')} />
              <SubMenu name="sources">
                <MenuItem data-feature="library.relink" {...of('library.relink')} />
                <MenuItem data-feature="library.folder" {...of('library.folder')} />
              </SubMenu>
              <B data-feature="library.history" {...of('library.history')} />
              <hr />
              <B data-feature="library.remove" className="danger" {...of('library.remove')} />
            </>
          ) : menu.album ? (
            <>
              <MenuItem data-feature="lightbox.video" label={t('windows.video.export')}
                onClick={() => command({ type: 'videoExport', action: 'start', albumID: menu.album!.id })} />
              {'rules' in menu.album ? <B data-feature="album.edit" disabled={!!refusal} title={refusal} aria-description={refusal} onClick={() => albumAction('album.edit', menu.album!.id)} />
                : <B data-feature="album.rename" disabled={!!get().state.protection} label={t('command.renameAlbum')} onClick={() => albumAction('album.rename', menu.album!.id)} />}
              <B data-feature="album.delete" disabled={'rules' in menu.album ? !!refusal : !!get().state.protection}
                title={'rules' in menu.album ? refusal : undefined} className="danger" onClick={() => albumAction('album.delete', menu.album!.id)} />
            </>
          ) : (
            <Action data-feature="library.empty" />
          )}
        </Menu>
      )}
    </div>
  )
}
export function useSize<T extends HTMLElement>() {
  const ref = useRef<T>(null),
    [size, set] = useState({ width: 0, height: 0 })
  useEffect(() => {
    const obs = new ResizeObserver(([e]) => set({ width: e.contentRect.width, height: e.contentRect.height }))
    obs.observe(ref.current!)
    return () => obs.disconnect()
  }, [])
  return [ref, size] as const
}
export const Thumbnail = memo(function Thumbnail({
  a,
  strip = false,
  original = false,
  width = 240,
  slot = strip ? 'thumbStrip' : 'thumb',
}: {
  a: FilmAsset
  strip?: boolean
  original?: boolean
  width?: number
  slot?: string
}) {
  const ref = useRef<HTMLCanvasElement>(null)
  const [error, setError] = useState<string>()
  const renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  useEffect(() => {
    const el = ref.current!
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(
      () => {
        cancel = client.preview(
          {
            assetID: a.id,
            renderRevision,
            original,
            maxDimension: width,
            purpose: (original ? 'split' : slot) + a.id,
          },
          (h, b) => {
            upload(el, h, b)
            el.dataset.ready = 'true'
            setError(undefined)
          },
          (error) => setError(error.message),
        )
      },
      original ? 0 : 80,
    )
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [a.id, renderRevision, strip, original, width, slot])
  return (
    <>
      <canvas ref={ref} hidden={!!error} aria-label={a.filename} />
      {error && <span data-tip={error} role="img" aria-label={t('unavailable')}><Warning16Regular /></span>}
    </>
  )
})
export function FrameMenu({ a }: { a: FilmAsset }) {
  const trash = useUI((s) => s.state.selectedSection === 'trash')
  const studio = useUI((s) => !!s.state.enabledCommands)
  const albums = useUI((s) => s.state.photoAlbums),
    chosen = useUI((s) => s.state.selectedAssetIDs.includes(a.id))
  const removed = useUI((s) => (s.state.selectedAssetIDs.includes(a.id) ? s.state.selectedAssetIDs : [a.id]).some((id) => s.rollFor.get(id)?.removedAt))
  const [enabled, setEnabled] = useState<string[]>([])
  const offline = useUI((s) => missingIn(s.state).has(a.id))
  const edgeBlock = useUI((s) => s.state.filmEdge?.blocked)
  const edgeIssue = offline ? t('filmEdge.reason.offline') : edgeBlock && t('filmEdge.reason.' + edgeBlock)
  const changed = useUI((s) =>
    (s.state.selectedAssetIDs.includes(a.id) ? s.state.selectedAssetIDs : [a.id]).some((id) => s.state.changedExports.includes(id)),
  )
  useEffect(() => {
    if (!studio) return
    let live = true
    void client.invoke('studio.photoMenu', { id: a.id }).then(({ commands }) => {
      if (live) setEnabled(commands)
    }).catch(fail)
    return () => { live = false }
  }, [studio, a.id])
  const perform = (action: string) => void command({ type: 'photo', id: a.id, action })
  const target = (action: string) =>
    studio ? { disabled: !enabled.includes(action), onClick: () => perform(action) } : {}
  return (
    <>
      {trash ? (
        <>
          <Action data-feature="contact.restore" {...target('restore')} />
          {removed && <Action data-feature="contact.restore-roll" {...target('restoreRoll')} />}
          <hr />
          <Action data-feature="library.empty" label={t('command.emptyTrash')} className="danger" />
        </>
      ) : (
        <>
          <Action menu data-feature="contact.favorite" {...target('favorite')} />
          <div className="row">
            {t('contact.rating')}
            <Rating data-feature="contact.rating" value={a.rating} change={(rating) => studio ? perform(`rate.${rating}`) : mark({ rating })} />
          </div>
          <div className="row">
            {t('contact.label')}
            <Colors
              data-feature="contact.label"
              value={a.colorLabel}
              change={(colorLabel) => studio ? perform(`label.${colorLabel}`) : mark({ colorLabel })}
            />
          </div>
          <hr />
          <Action menu data-feature="edit.copy-photos" {...target('copyPhotos')} />
          <Action menu data-feature="edit.copy" {...target('copy')} />
          <Action menu data-feature="edit.paste" {...target('paste')} />
          <SubMenu name="filmKind">
            {([
              ['treatAsNegative', 'edit.negative', 'negative'],
              ['treatAsBlackAndWhite', 'edit.black-and-white', 'blackAndWhite'],
              ['treatAsSlide', 'edit.slide', 'slide'],
            ] as const).map(([action, name, kind]) => {
              return (
                <MenuItem
                  key={action}
                  radio
                  label={t('command.' + action)}
                  checked={filmKind(a) === kind}
                  disabled={studio ? !enabled.includes(action) : !can(name)}
                  onClick={() => (studio ? perform(action) : execute(name))}
                />
              )
            })}
            <hr />
            <Action menu data-feature="edit.lock" label={rowLabel({ command: 'lock' })} {...target('lock')} />
          </SubMenu>
          <SubMenu name="photoAlbums">
            <Action menu data-feature="album.collect" label={t('command.albumFromSelection')} {...target('albumFromSelection')} />
            {albums.length > 0 && <hr />}
            {albums.map((x) => (
              <MenuItem key={x.id} data-feature="album.toggle" label={x.name} checked={chosen ? x.holds : undefined}
                disabled={studio ? !enabled.includes('toggleAlbum.' + x.id) : !can('album.toggle')}
                onClick={() => (studio ? perform('toggleAlbum.' + x.id) : command({ type: 'photoAlbum', action: 'toggle', id: x.id }))} />
            ))}
            <hr />
            <Action menu data-feature="album.remove" label={t('command.removeFromAlbum')} {...target('removeFromAlbum')} />
            <hr />
            <Action menu data-feature="album.earlier" label={t('command.arrange.earlier')} {...target('arrange.earlier')} />
            <Action menu data-feature="album.later" label={t('command.arrange.later')} {...target('arrange.later')} />
            <Action menu data-feature="album.first" label={t('command.arrange.first')} {...target('arrange.first')} />
            <Action menu data-feature="album.last" label={t('command.arrange.last')} {...target('arrange.last')} />
          </SubMenu>
          <Action menu data-feature="edit.reuse" label={rowLabel({ command: 'reuse' })} {...target('reuse')} />
          <Action menu data-feature="inspector.develop.auto-balance" {...target('autoBalance')} />
          <Action menu data-feature="match.show" {...target('matchReference')} />
          {a.isConverted && !a.isSlide && !a.sourceCrop && (
            <>
              <B role="menuitem" label={t('filmEdge.usePhoto')} disabled={!!edgeIssue} title={edgeIssue}
                onClick={() => void command({ type: 'filmEdge', action: 'chooseSource', sourceID: a.id })} />
              <B role="menuitem" label={t('filmEdge.usePhoto120')} disabled={!!edgeIssue} title={edgeIssue}
                onClick={() => void command({ type: 'filmEdge', action: 'chooseSource', sourceID: a.id, format: 'unperforated120' })} />
            </>
          )}
          <SubMenu name="output">
            <Action menu data-feature="edit.external" label={rowLabel({ command: 'externalEdit' })} {...target('externalEdit')} />
            <Action menu data-feature="sequence.compose" {...target('composeFrames')} />
            <Action menu data-feature="photoprint.show" {...target('printPhotos')} />
          </SubMenu>
          {offline && <Action data-feature="library.relink" {...target('relinkPhoto')} />}
          <Action data-feature="inspector.frame.split" {...target('split')} />
          <Action menu data-feature="photo.three-light" aria-description={can('photo.three-light') ? undefined : rowRefusal('photo.three-light', get())} {...target('threeLight')} />
          <Action menu data-feature="photo.exposure-bracket" aria-description={can('photo.exposure-bracket') ? undefined : rowRefusal('photo.exposure-bracket', get())} {...target('exposureBracket')} />
          {can('photo.stitch') && <Action menu data-feature="photo.stitch" {...target('stitch')} />}
          <Action menu data-feature="version.create" {...target('virtualCopy')} />
          <Action menu data-feature="contact.reveal" {...target('reveal')} />
          <SubMenu name="photoOutput">
            <Action menu data-feature="export.setup" {...target('exportSelection')} />
            <Action menu data-feature="export.previous" {...target('exportPrevious')} />
            {changed && <Action menu data-feature="export.changed" {...target('reexportChanged')} />}
          </SubMenu>
          <hr />
          <Action menu data-feature="photo.show-roll" label={t('command.goToRoll')} {...target('goToRoll')} />
          <Action menu data-feature="photo.move" label={t('command.moveToRoll')} {...target('moveToRoll')} />
          <Action menu data-feature="photo.split-roll" label={t('command.splitRoll')} {...target('splitRoll')} />
          <hr />
          <Action menu data-feature="contact.trash" {...target('trash')} className="danger" />
        </>
      )}
    </>
  )
}
function reset() {
  void command({
    type: 'browse',
    values: {
      libraryFilter: { minimumRating: 0, developmentState: 'any', favoritesOnly: false },
      searchText: '',
    },
  })
}
export function Contact({ strip = false }: { strip?: boolean }) {
  const assets = useAssets(),
    ids = useUI((s) => s.state.filteredAssets),
    focus = useUI((s) => s.state.selectedAssetID),
    selection = useUI((s) => s.state.selectedAssetIDs)
  const section = useUI((s) => s.state.selectedSection),
    r = useUI((s) => s.state.rolls.find((r) => r.id === s.state.selectedRollID))
  const filter = useUI((s) => s.state.libraryFilter),
    sort = useUI((s) => s.state.sortOrder)
  const [width, setWidth] = useState(() => get().state.preferences.layout?.thumbnail ?? 110),
    [ref, size] = useSize<HTMLDivElement>()
  // Cameras count from one again and again: outside a roll its name helps.
  const rolled = useUI((s) => s.state.selectedSection !== 'roll'),
    rollFor = useRollFor()
  const [menu, open] = useState<{ kind: 'filter' | 'sort' | 'photo'; point: Position; asset?: FilmAsset }>()
  useLayoutEffect(() => {
    if (menu?.asset && !ids.includes(menu.asset.id)) open(undefined)
  }, [ids, menu])
  const [offset, scroll] = useState(0),
    text = useUI(textScale)
  const cols = strip ? 1 : Math.max(1, Math.floor(size.width / width)),
    cell = strip ? 102 : Math.floor(size.width / cols),
    // One line of text is under each picture.
    step = strip ? cell : Math.round(cell * 0.69 + 18 + 16 * text)
  const from = Math.max(0, Math.floor(offset / step) - 1) * cols,
    end = from + cols * (Math.ceil((strip ? size.width : size.height) / step) + 3)
  useEffect(() => {
    if (!strip) ui({ columns: cols })
  }, [strip, cols])
  const direction = strip ? 'scrollLeft' : 'scrollTop'
  // One Tab stop per grid. Follow keyboard selection only in the pane
  // that had focus, even when Home or End needs another virtualized row.
  const pendingFocus = useRef<string>(undefined)
  const entry = focus && ids.slice(from, end).includes(focus) ? focus : ids[from]
  useLayoutEffect(() => {
    const grid = ref.current!, active = document.activeElement
    const inside = grid.contains(active) && active?.matches('[data-feature="contact.select"]')
    if (focus && (inside || (pendingFocus.current === focus && active === document.body))) {
      const next = grid.querySelector<HTMLButtonElement>('[data-focus=true]')
      pendingFocus.current = next ? undefined : focus
      next?.focus({ preventScroll: true })
    } else pendingFocus.current = undefined
  }, [focus, from, end, ref])
  useEffect(() => {
    const el = ref.current!,
      index = focus ? ids.indexOf(focus) : -1
    if (index < 0) return
    const pos = Math.floor(index / cols) * step,
      view = strip ? size.width : size.height
    // The very first ResizeObserver callback supplies the actual width.
    // Scrolling a zero-width strip would hide the preceding selection.
    if (!view) return
    if (pos < el[direction]) el[direction] = pos
    else if (pos + step > el[direction] + view) el[direction] = pos + step - view
  }, [focus, ids, cols, step, direction, size, strip, ref])
  const update = (partial: Partial<LibraryFilter>) =>
    command({ type: 'browse', values: { libraryFilter: { ...filter, ...partial } } })
  function choose(e: MouseEvent, id: string) {
    void command({ type: 'select', id, mode: e.shiftKey ? 'range' : e.ctrlKey ? 'toggle' : 'single' })
  }
  const active =
    filter.favoritesOnly ||
    filter.minimumRating > 0 ||
    filter.colorLabel !== undefined ||
    filter.developmentState !== 'any' ||
    filter.exportState !== undefined ||
    !!filter.lockedOnly
  const scans = useUI((s) => s.state.scanWarnings)
  const changes = useUI((s) => s.state.changedExports),
    changedExports = useMemo(() => new Set(changes), [changes])
  const own = useUI(ownAlbum),
    ordered = useUI((s) => !!s.state.albumOrder)
  const album = useUI((s) => ownAlbum(s) ?? s.state.smartAlbums.find((x) => x.id === s.state.selectedAlbumID))
  const title = section === 'roll' ? (r?.name ?? t('library')) : section === 'smartAlbum' && album ? album.name : t(section)
  const rollExposureHint = useUI((s) => r && s.state.rollExposureHints?.[r.id])
  return (
    <section className={strip ? s.strip : s.contact} data-feature="share.drag-out" aria-label={strip ? t('shell.filmstrip') : undefined}>
      {strip && ids.length > 0 && (
        <div className={s.filmTools}>
          <Action data-feature="preview.hud.previous" icon={<ChevronLeft20Regular />} />
          <output>
            {focus ? ids.indexOf(focus) + 1 : 0} / {ids.length}
          </output>
          <Action data-feature="preview.hud.next" icon={<ChevronRight20Regular />} />
        </div>
      )}
      {!strip && (
        <div className={s.header}>
          <div className="grow cut">
            <h1 className="cut" data-tip={title}>{title}</h1>
            <small>{t(ids.length === 1 ? 'frame' : 'frames', ids.length)}</small>
            {rollExposureHint && (
              <button
                type="button"
                data-feature="library.roll-exposure-hint"
                className="dim row"
                title={rollExposureHint}
                onClick={() => command({ type: 'consistency', action: 'open', rollID: r!.id })}
              >
                <Warning16Regular />
                {t('consistency.exposure-short')}
              </button>
            )}
          </div>
          {section === 'missingOriginals' && (
            <Action data-feature="library.find-originals" icon={<FolderSearch20Regular />} />
          )}
          <B
            data-feature="contact.filter"
            icon={<Filter20Regular />}
            active={active}
            onClick={(e) => open(menu?.kind === 'filter' ? undefined : { kind: 'filter', point: below(e.currentTarget) })}
          />
          <B
            data-feature="contact.sort"
            icon={<ArrowSort20Regular />}
            onClick={(e) => open(menu?.kind === 'sort' ? undefined : { kind: 'sort', point: below(e.currentTarget) })}
          />
        </div>
      )}
      <ScrollViewer
        horizontal={strip}
        className={s.scroller}
        data-feature="contact.grid"
        viewport={ref}
        onScroll={(e) => scroll(e.currentTarget[direction])}
      >
        {!ids.length && !strip && (
          <div className={s.zero} data-feature="contact.empty">
            {own ? <ImageStack20Regular /> : <ImageMultiple20Regular />}
            <h2>{t(own ? 'album.empty' : 'empty.' + section)}</h2>
            {own && !active && !get().state.searchText && <p>{t('album.empty-text')}</p>}
            {(active || get().state.searchText) && <B data-feature="contact.reset" onClick={reset} />}
          </div>
        )}
        <div
          style={
            strip
              ? { width: step * ids.length, height: '100%' }
              : { height: step * Math.ceil(ids.length / cols) }
          }
          className={s.inner}
          data-feature="contact.range"
        >
          {ids.slice(from, end).map((id, n) => {
            const a = assets.get(id)!,
              i = from + n,
              missing = missingIn(get().state).has(id),
              changed = changedExports.has(id),
              scan = scans?.[id]?.map((x) => t('scan.' + x)),
              part = stitchPart(a, assets)
            return (
              <button
                type="button"
                data-tip={[rolled ? a.filename + ' · ' + rollFor.get(id)?.name : a.filename, ...(strip ? (scan ?? []) : [])].join('\n')}
                aria-label={spokenName(a, { index: i, count: ids.length, roll: rolled ? rollFor.get(id)?.name : undefined, offline: missing, changed, scan, part })}
                data-feature="contact.select"
                tabIndex={entry === id ? 0 : -1}
                key={id}
                className={s.cell}
                aria-pressed={selection.includes(id)}
                data-focus={id === focus}
                style={{
                  width: cell,
                  height: strip ? 74 : step,
                  top: strip ? 0 : Math.floor(i / cols) * step,
                  left: strip ? i * cell : (i % cols) * cell,
                }}
                data-takes={own ? 'photo ' + id : undefined}
                onPointerDown={(e) => section !== 'trash' && dragPhoto(e, id)}
                onClick={(e) => choose(e, id)}
                onDoubleClick={(e) => {
                  if (!e.shiftKey && !e.ctrlKey) execute('lightbox.open')
                }}
                onKeyDown={(e) => {
                  if (e.shiftKey && e.key === 'F10') {
                    e.preventDefault()
                    if (!get().state.enabledCommands && !selection.includes(id))
                      void command({ type: 'select', id, mode: 'single' })
                    const { left, bottom } = e.currentTarget.getBoundingClientRect()
                    open({ kind: 'photo', point: { x: left, y: bottom }, asset: a })
                  }
                }}
                onContextMenu={(e) => {
                  e.preventDefault()
                  // Studio resolves the clicked frame when the action runs.
                  if (!get().state.enabledCommands && !selection.includes(id)) choose(e, id)
                  open({ kind: 'photo', point: { x: e.clientX, y: e.clientY }, asset: a })
                }}
              >
                <span className={s.image} data-feature="contact.toggle">
                  {!missing && <Thumbnail a={a} strip={strip} />}
                  {selection.length > 1 && selection.includes(id) && <CheckmarkCircle16Filled className={s.selected} />}
                  {missing ? (
                    <span data-feature="contact.offline" title={t('contact.offline')}>
                      <FolderProhibited20Regular />
                    </span>
                  ) : (
                    !developed(a) && <small data-feature="contact.negative">{t('contact.negative')}</small>
                  )}
                  {get().state.degraded[id] && (
                    <span data-feature="contact.degraded" className="warn" title={t('contact.degraded')}>
                      <Warning16Regular />
                    </span>
                  )}
                  {a.retouchedFrom && !missing && (
                    <small className={s.retouched} data-feature="contact.retouched" title={t('contact.retouched')}>
                      <PaintBrush16Regular />
                    </small>
                  )}
                  {(a.stitchedFrom || part) && !missing && (
                    <small className={s.stitched} data-feature="contact.stitched" title={t(a.stitchedFrom ? 'contact.stitched' : 'contact.stitch-part')}>
                      {a.stitchedFrom ? <Grid16Filled /> : <SquareHintArrowBack16Regular />}
                    </small>
                  )}
                  {a.copyIndex && (
                    <small className={s.copy} data-feature="version.badge" title={t('version.copy', a.copyIndex)}>
                      <SquareMultiple16Regular />
                      {a.copyIndex}
                    </small>
                  )}
                  {a.isLocked && (
                    <small className={s.lock} data-feature="contact.locked" title={t('contact.locked')}>
                      <LockClosed16Filled />
                    </small>
                  )}
                  {a.isFavorite && <Heart16Filled className={s.heart} />}
                  {changed && (
                    <span className={s.outdated} data-feature="contact.changed" title={t('contact.changed')}>
                      <ArrowSync16Regular />
                    </span>
                  )}
                </span>
                {!strip && (
                  <span className={s.caption}>
                    {String(i + 1).padStart(3, '0')}
                    {scan && (
                      <span data-feature="contact.scan-warning" className={s.scan} data-tip={scan.join('\n')}>
                        <Warning16Regular />
                      </span>
                    )}
                    <span className="grow" title={t('stars', a.rating)}>
                      {a.rating > 0 && (
                        <>
                          <span className={s.count}>{a.rating}</span>
                          {Array.from({ length: a.rating }, (_, index) => (
                            <Star16Filled key={index} />
                          ))}
                        </>
                      )}
                    </span>
                    {a.colorLabel > 0 && <Dot n={a.colorLabel} />}
                  </span>
                )}
              </button>
            )
          })}
        </div>
      </ScrollViewer>
      {!strip && (
        <div className={s.bottom}>
          <small className="cut grow">
            {selection.length === 1 ? get().assets.get(focus!)?.filename : t('selected', selection.length)}
          </small>
          <input
            data-feature="contact.size"
            type="range"
            aria-label={t('contact.size')}
            value={width}
            style={
              {
                '--fill': ((width - ranges.size[0]) * 100) / (ranges.size[1] - ranges.size[0]) + '%',
              } as React.CSSProperties
            }
            min={ranges.size[0]}
            max={ranges.size[1]}
            onChange={(e) => {
              setWidth(+e.target.value)
              rememberLayout({ thumbnail: +e.target.value })
            }}
          />
        </div>
      )}
      {menu && (
        <Menu point={menu.point} close={() => open(undefined)}>
          {menu.asset ? (
            <div className="stack" data-feature="contact.menu">
              <FrameMenu a={menu.asset} />
            </div>
          ) : menu.kind === 'filter' ? (
            <div className="stack" style={{ padding: 8 }}>
              <Pick
                data-feature="contact.min"
                value={String(filter.minimumRating)}
                options={['0', '1', '2', '3', '4', '5']}
                format={(v) => (+v ? '★'.repeat(+v) : t('any'))}
                change={(v) => update({ minimumRating: +v })}
              />
              <Pick
                data-feature="contact.color"
                value={filter.colorLabel === undefined ? 'any' : labels[filter.colorLabel]}
                options={['any', ...labels]}
                change={(v) => update({ colorLabel: v === 'any' ? undefined : labels.indexOf(v) as typeof filter.colorLabel })}
              />
              <Pick
                data-feature="contact.state"
                value={filter.developmentState}
                options={['any', 'converted', 'unconverted'] as const}
                change={(developmentState) => update({ developmentState })}
              />
              <Pick
                data-feature="contact.exported"
                value={filter.exportState ?? 'any'}
                options={['any', 'never', 'current', 'changed'] as const}
                format={(v) => t(v === 'any' ? v : 'export.state.' + v)}
                change={(v) => update({ exportState: v === 'any' ? undefined : v })}
              />
              <Check
                data-feature="contact.favorites"
                value={filter.favoritesOnly}
                change={(favoritesOnly) => update({ favoritesOnly })}
              />
              <Check
                data-feature="contact.locked-only"
                value={!!filter.lockedOnly}
                change={(on) => update({ lockedOnly: on || undefined })}
              />
              <B data-feature="contact.reset" onClick={reset} />
            </div>
          ) : (
            <>
            {own && (
              <B data-feature="album.order" active={ordered} label={t('album.order')} onClick={() => command({ type: 'browse', values: { albumOrder: true } })}>
                {t('album.order')}
                {ordered && <ChevronDown20Regular className="end" />}
              </B>
            )}
            {(
              [
                'filenameAscending',
                'filenameDescending',
                'importNewest',
                'importOldest',
                'ratingDescending',
                'colorLabel',
                'frameNumber',
              ] as const
            ).map((key) => (
              <B
                key={key}
                active={!ordered && sort === key}
                label={t(key)}
                onClick={() => command({ type: 'browse', values: { sortOrder: key } })}
              >
                {t(key)}
                {!ordered && sort === key && <ChevronDown20Regular className="end" />}
              </B>
            ))}
            </>
          )}
        </Menu>
      )}
    </section>
  )
}
