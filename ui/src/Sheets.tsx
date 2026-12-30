import {
  Info20Filled,
  SubtractCircle20Regular,
  Add20Regular,
  ArrowDownload20Regular,
  Archive20Regular,
  Folder20Regular,
  CheckmarkCircle20Filled,
  DismissCircle20Filled,
  Clock20Regular,
  ArrowSync20Regular,
  Info20Regular,
  MoreHorizontal20Regular,
  Search20Regular,
  Color20Regular,
  Options20Regular,
  Tag20Regular,
  VideoClip20Regular,
  WindowConsole20Regular,
} from '@fluentui/react-icons'
import { ScrollViewer } from './design/ScrollViewer'
import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { B, Check, Menu, Slider, Pick, Sheet, Tabs, Badge, below, composing, type Position } from './design/Controls'
import { locale, t, studioText } from './i18n'
import { displayPath } from './design/paths'
import { client, sheet, command, fail, useUI, get, ui, confirmAction, current, textScale } from './store'
import { quit } from './Menus'
import { rank } from './palette'
import { standard, groups, recipe, printSize, sizes, ranges, exportPictures, formats, spaces, depths, avifDepths, tokens, sharpeningTargets, sharpeningStrengths, sameNamePolicies } from './bridge/generated/spec'
import { cropChoices, cropTitle } from './cropFormats'
import { execute, showPane, cropTo, allCommands, can, keyOf, rowLabel, keyless, printerKeys, speedEditKeys, type Listed, keyTitle, shortcuts, shortcutSlots, lightboxKeys, reveal, activeJobs } from './commands'
import { date } from './Inspector'
import { Split } from './Split'
import { GuideLink } from './Guide'
import { FrameSettings } from './ExportFrame'
import { ExportProof } from './ExportProof'
import { PrintSize, printTitle } from './PrintSize'
import { ContactSheet } from './ContactSheet'
import { PhotoPrint } from './PhotoPrint'
import { PrintMap } from './PrintMap'
import { WebAlbum } from './WebAlbum'
import { Level } from './Level'
import { FixedDust } from './FixedDust'
import { WhiteSource } from './WhiteSource'
import { CopyCheckPanel } from './CopyCheck'
import { LightCheckPanel } from './LightCheck'
import { Retakes } from './Retakes'
import { ScanRigs } from './ScanRigs'
import { Match } from './Match'
import { Tether } from './Tether'
import { FrameLog } from './FrameLog'
import { Album } from './Albums'
import { FilmStock } from './FilmStock'
import { NewPhotos } from './NewPhotos'
import { ThreeLight } from './ThreeLight'
import { ExposureBracket } from './ExposureBracket'
import { LibraryCheckSettings } from './LibraryCheckSettings'
import { MoveRoll } from './MoveRoll'
import { Yearbook } from './Yearbook'
import { Recipes } from './Recipes'
import { filename, appendToken, canExportMaster, includesDNG, negativeMaster, outputRecipe } from './bridge/helpers'
import type { ExportPreflight, ExportRecipe, InterfaceLanguage, PaletteGroup, PalettePlace, PaletteResults, Preferences, SameNamePolicy } from './bridge/generated/studio'
import { Failures } from './Failures'
import s from './Sheets.module.css'
const close = () => sheet()
function Cancel() {
  return <B label={t('cancel')} onClick={close} />
}
function Done() {
  return <B primary label={t('done')} onClick={close} />
}
function summarize(draft: ExportRecipe) {
  const d = outputRecipe(draft)
  return [
    d.linearDNG ? t('export.linearDNG') : d.format.toUpperCase(),
    t('bitDepth', d.bitDepth),
    d.linearDNG ? t('export.dngProfile') : d.picture === 'flatMaster' ? t('export.flatMaster') : t(d.colorSpace),
    ...(d.grayscale ? [t('export.grayAuto')] : []),
    d.printSize ? printTitle(d.printSize) : d.maxLongEdge ? t('pixels', d.maxLongEdge) : t('full'),
    ...(d.sharpening ? [t('sharpen.summary', t('sharpen.' + d.sharpening.target))] : []),
    ...(d.frame ? [t('frameShape.' + d.frame.shape) + ' ' + t('matte.' + d.frame.matte)] : []),
  ].join(' · ')
}
/** Saved settings that are written along with the ones below. */
function Plans({ recipe, apply }: { recipe: ExportRecipe; apply: (recipe: ExportRecipe) => void }) {
  const { plans, selected, usesSubfolders } = useUI((s) => s.state.exportPlans)
  const [menu, openMenu] = useState<{ id: string; point: Position }>()
  const plan = plans.find((p) => p.id === menu?.id)
  const list = useRef<HTMLElement>(null)
  const deleting = useRef<{ id: string; index: number }>(undefined)
  useLayoutEffect(() => {
    const target = deleting.current
    if (!target || plans.some((p) => p.id === target.id)) return
    deleting.current = undefined
    // A confirmation may have restored focus to a row that just disappeared.
    if (document.activeElement !== document.body) return
    const buttons = list.current!.querySelectorAll<HTMLButtonElement>('[data-feature="export.plan.menu"]')
    const next = buttons[Math.min(target.index, buttons.length - 1)]
    ;(next ?? list.current!.querySelector<HTMLButtonElement>('[data-feature="export.plan.save"]'))?.focus()
  }, [plans])
  const act = (action: 'update' | 'rename' | 'delete') => {
    if (action === 'delete') deleting.current = { id: plan!.id, index: plans.indexOf(plan!) }
    void command({ type: 'exportPlan', action, id: plan!.id, recipe: action === 'update' ? recipe : undefined })
    openMenu(undefined)
  }
  return (
    <section ref={list} className={s.plans} data-feature="export.plans" aria-label={t('export.plans')}>
      <strong>{t('export.plans')}</strong>
      {plans.map((p) => (
        <div key={p.id} className="row">
          <Check
            box
            data-feature="export.plan.select"
            label={p.name}
            hint={summarize(p.recipe)}
            value={selected.includes(p.id)}
            change={(value) => command({ type: 'exportPlan', action: 'select', id: p.id, value })}
          />
          <B
            data-feature="export.plan.menu"
            icon={<MoreHorizontal20Regular />}
            aria-haspopup="menu"
            onClick={(e) => openMenu(menu?.id === p.id ? undefined : { id: p.id, point: below(e.currentTarget) })}
          />
        </div>
      ))}
      <div className="row">
        <B
          data-feature="export.plan.save"
          icon={<Add20Regular />}
          onClick={() => command({ type: 'exportPlan', action: 'save', recipe })}
        >
          {t('export.plan.save')}
        </B>
        <span className="grow" />
        {selected.length > 0 && (
          <Check
            box
            data-feature="export.plan.subfolders"
            value={usesSubfolders}
            change={(value) => command({ type: 'exportPlan', action: 'subfolders', value })}
          />
        )}
      </div>
      {plan && (
        <Menu point={menu!.point} close={() => openMenu(undefined)}>
          <B
            data-feature="export.plan.apply"
            onClick={() => {
              apply(plan.recipe)
              openMenu(undefined)
            }}
          />
          <B data-feature="export.plan.update" onClick={() => act('update')} />
          <hr />
          <B data-feature="export.plan.rename" onClick={() => act('rename')} />
          <B data-feature="export.plan.delete" className="danger" onClick={() => act('delete')} />
        </Menu>
      )}
    </section>
  )
}
const effect = (c: ExportPreflight) =>
  !c.files && c.skipped
    ? t('sameName.nothing')
    : (['replaced', 'skipped', 'renamed', 'protected'] as const)
        .filter((key) => c[key])
        .map((key) => t('sameName.' + key, c[key]))
        .join(' · ') || t('sameName.none')
function size(bytes: number) {
  const units = ['kilobyte', 'megabyte', 'gigabyte', 'terabyte']
  let value = bytes / 1000,
    unit = 0
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000
    unit++
  }
  return new Intl.NumberFormat(locale, {
    style: 'unit', unit: units[unit], unitDisplay: 'short', maximumFractionDigits: unit > 1 ? 1 : 0,
  }).format(value)
}
/** The photos that were asked for as well, and what to do about them. */
function Skipped() {
  const skipped = useUI((s) => s.state.exportSkipped)
  if (!skipped) return null
  const { undeveloped, offline } = skipped
  const act = (action: 'convert' | 'select') => {
    void command({ type: 'prepareExport', skipped: action })
    ui({ sheet: undefined })
  }
  return (
    <div className={s.skipped} data-feature="export.skipped" role="status">
      <Info20Filled />
      <span className="grow">
        {t('export.skipped.title', undeveloped.length + offline.length) +
          [
            undeveloped.length ? t('export.skipped.undeveloped', undeveloped.length) : '',
            offline.length ? t('export.skipped.offline', offline.length) : '',
          ]
            .filter(Boolean)
            .join(t('export.skipped.separator', ''))}
      </span>
      {undeveloped.length > 0 && (
        <B data-feature="export.skipped.convert" children={t('export.skipped.convert')} onClick={() => act('convert')} />
      )}
      <B data-feature="export.skipped.select" children={t('export.skipped.select')} onClick={() => act('select')} />
    </div>
  )
}
function Recipe({ settings = false }: { settings?: boolean }) {
  const state = useUI((s) => s.state),
    ids = state.exportDraftIDs ?? []
  const [draft, change] = useState(state.exportRecipe),
    [submitting, setSubmitting] = useState(false),
    settingsPick = useRef(false),
    d = outputRecipe(draft),
    flat = negativeMaster(d),
    skipKey = includesDNG(draft, state.exportPlans) ? 'studio.skippedNegatives' : 'studio.skippedMasters',
    reason = d.linearDNG ? t('export.linear-dng') : flat ? t('export.flatHint') : undefined,
    folder = settings ? state.exportSettingsFolder ?? state.exportDestinationFolder : state.exportDestinationFolder
  const first = flat && !settings ? ids.findIndex((id) => canExportMaster(get().assets.get(id))) : 0,
    a = first < 0 ? undefined : get().assets.get(ids[first]) ?? current(get()),
    r = a && get().rollFor.get(a.id),
    sequence = state.exportPlans.usesRollFolders && first > 0
      ? 1 + ids.slice(0, first).filter((id) => get().rollFor.get(id)?.id === r?.id).length : first + 1
  const update = (v: Partial<ExportRecipe>) => change({ ...draft, ...v })
  const summary = summarize(d),
    outputs = settings ? 1 : 1 + state.exportPlans.selected.length
  const policy = state.exportSameName,
    check = settings ? undefined : state.exportPreflight,
    nothing = check && !check.files
      ? check.skipped ? t('sameName.nothing') : check.skippedMasters ? t(skipKey, check.skippedMasters) : undefined
      : undefined
  const checkExport = (sameName?: SameNamePolicy) => void command({ type: 'checkExport', recipe: draft, folder, sameName })
  const open = !settings && ids.length > 0,
    photos = ids.join()
  useEffect(() => {
    if (open) checkExport()
  }, [open, draft, folder, photos, JSON.stringify(state.exportPlans)])
  // Leaving the tab and closing Settings both unmount this recipe.
  useEffect(() => () => {
    if (settingsPick.current) void command({ type: 'cancelExport', settings: true })
  }, [])
  async function chooseFolder() {
    if (submitting) return
    setSubmitting(true)
    if (settings) settingsPick.current = true
    await command({ type: 'checkExport', recipe: draft, folder, chooseFolder: true })
    setSubmitting(false)
  }
  async function save() {
    if (nothing || submitting) return
    setSubmitting(true)
    if (settings) {
      try {
        await client.invoke('studio.command', { type: 'export', recipe: draft, folder, ids: [] })
        settingsPick.current = false
        if (get().sheet === 'settings') ui({ sheet: undefined })
      } catch (error) {
        fail(error as Error)
      }
    } else {
      await command({ type: 'export', recipe: draft, folder, ids, sameName: policy })
    }
    setSubmitting(false)
  }
  const form = (
    <>
      {!settings && state.exportSetupReason && <p role="status" className="warn">{studioText(state.exportSetupReason)}</p>}
      {!settings && <Skipped />}
      {!settings && <Plans recipe={draft} apply={change} />}
      <div data-feature="export.linear-dng">
        <Pick
          data-feature="export.flat-master"
          value={draft.linearDNG ? 'linearDNG' : draft.picture ?? 'finished'}
          options={exportPictures}
          format={(picture) => t('export.' + picture)}
          change={(picture) => update({
            picture: picture === 'flatMaster' ? picture : undefined,
            linearDNG: picture === 'linearDNG' || undefined,
          })}
        />
      </div>
      {reason && <small role="status" className="caption dim">{reason}</small>}
      <div className="wrap">
        <B
          data-feature="export.share"
          disabled={flat}
          title={reason}
          icon={<ArrowDownload20Regular />}
          children={t('export.share')}
          onClick={() => update({ ...recipe, maxLongEdge: undefined, printSize: undefined, embedsMetadata: d.embedsMetadata, frame: d.frame })}
        />
        <B
          data-feature="export.archive"
          disabled={flat}
          title={reason}
          icon={<Archive20Regular />}
          children={t('export.archive')}
          onClick={() =>
            update({
              format: 'tiff',
              bitDepth: 16,
              colorSpace: 'displayP3',
              maxLongEdge: undefined,
              printSize: undefined,
              filenameSuffix: recipe.filenameSuffix,
              jpegQuality: 1,
            })
          }
        />
      </div>
      <div className={s.form}>
      <div data-feature="export.avif">
        <Pick
          data-feature="export.format"
          disabled={flat}
          title={reason}
          value={d.linearDNG ? 'dng' : d.format}
          options={d.linearDNG ? ['dng'] : formats}
          format={d.linearDNG ? () => 'DNG' : (v) => v === 'avif' ? t('windows.avif') : v.toUpperCase()}
          change={(format) => { if (format !== 'dng') update({ format, bitDepth: format === 'jpeg' ? 8 : d.bitDepth, avifBitDepth: format === 'avif' ? (d.avifBitDepth ?? 8) : undefined }) }}
        />
      </div>
        <Pick
          data-feature="export.depth"
          value={d.format === 'avif' ? String(d.avifBitDepth ?? 8) : String(d.bitDepth)}
          disabled={flat || d.format === 'jpeg'}
          title={reason}
          options={(d.format === 'avif' ? avifDepths : depths).map(String)}
          format={(v) => t('bitDepth', v)}
          change={(v) => d.format === 'avif'
            ? update({ avifBitDepth: v === '10' ? 10 : undefined })
            : update({ bitDepth: v === '8' ? 8 : 16 })}
        />
        <Pick
          data-feature="export.colorspace"
          disabled={flat}
          title={reason}
          value={d.colorSpace}
          options={spaces}
          format={flat ? () => t(d.linearDNG ? 'export.dngProfile' : 'export.flatProfile') : undefined}
          change={(colorSpace) => update({ colorSpace })}
        />
        <Pick
          data-feature="export.size"
          value={d.printSize ? 'print' : String(d.maxLongEdge ?? 0)}
          options={['0', ...sizes.map(String), 'print']}
          format={(v) => (v === '0' ? t('full') : v === 'print' ? t('export.print.option') : t('pixels', v))}
          change={(v) => update({ maxLongEdge: +v || undefined, printSize: v === 'print' ? printSize : undefined })}
        />
        <Pick
          data-feature="export.sharpening"
          disabled={flat}
          title={reason ?? t('sharpen.hint')}
          value={d.sharpening?.target ?? 'off'}
          options={['off', ...sharpeningTargets]}
          format={(v) => t('sharpen.' + v)}
          change={(v) => {
            const target = sharpeningTargets.find((k) => k === v)
            update({ sharpening: target && { target, strength: d.sharpening?.strength ?? 'standard' } })
          }}
        />
        {d.sharpening && (
          <Pick
            data-feature="export.sharpening.strength"
            value={d.sharpening.strength}
            options={sharpeningStrengths}
            format={(v) => t('sharpen.' + v)}
            change={(strength) => update({ sharpening: { ...d.sharpening!, strength } })}
          />
        )}
      </div>
      {d.printSize && (
        <PrintSize size={d.printSize} change={(printSize) => update({ printSize })} check={check?.print} photos={ids.length} />
      )}
      {(draft.format === 'jpeg' || draft.format === 'avif') && (
        <fieldset disabled={flat} title={reason} style={{ display: 'contents' }}>
          <Slider
            data-feature="export.quality"
            label={draft.format === 'avif' ? t('export.avifQuality') : undefined}
            value={draft.jpegQuality}
            reset={recipe.jpegQuality}
            range={ranges.quality}
            change={(jpegQuality) => { if (!flat) update({ jpegQuality }) }}
          />
        </fieldset>
      )}
      {open && a && d.format === 'jpeg' && (
        <ExportProof key={[photos, state.selectedAssetID, state.selectedAssetIDs.join()].join('/')} recipe={draft} asset={a} />
      )}
      <Check
        data-feature="export.grayscale"
        disabled={flat}
        title={reason}
        value={!!d.grayscale}
        change={(gray) => update({ grayscale: gray || undefined })}
      />
      {d.grayscale && <small>{t('export.grayHint')}</small>}
      <Check
        data-feature="export.xmp"
        value={d.embedsMetadata ?? true}
        change={(embedsMetadata) => update({ embedsMetadata })}
      />
      <small className="caption dim" data-feature="export.xmp.words">{t('export.xmpHint')}</small>
      {!settings && d.embedsMetadata !== false && state.exportDateNotice && (
        <span data-feature="export.exposure-date" className="caption dim">{studioText(state.exportDateNotice)}</span>
      )}
      {!settings && (
        <FrameSettings
          disabledReason={reason}
          frame={d.frame}
          change={(frame) => update({ frame })}
          photos={ids.flatMap((id) => {
            const a = get().assets.get(id)
            return a ? [{ a, r: get().rollFor.get(id) }] : []
          })}
        />
      )}
      <hr />
      <label className="row">
        {t('export.suffix')}
        <input
          data-feature="export.suffix"
          disabled={flat}
          title={reason}
          type="text"
          className="end"
          value={d.filenameSuffix}
          onChange={(e) => update({ filenameSuffix: e.target.value })}
        />
      </label>
      <label className="row">
        {t('export.template')}
        <input
          data-feature="export.template"
          type="text"
          className="grow"
          placeholder={t('templateExample')}
          value={d.filenameTemplate ?? ''}
          onChange={(e) => update({ filenameTemplate: e.target.value })}
        />
      </label>
      <div className="wrap" data-feature="export.tokens">
        {tokens.map((k) => (
          <B
            key={k}
            title={'{' + k + '}'}
            onClick={() => update({ filenameTemplate: appendToken(d.filenameTemplate, k) })}
          >
            {t('token.' + k)}
          </B>
        ))}
      </div>
      {a && r && (
        <small data-feature="export.example">
          {t('export.example')} · {filename(a, r, sequence, d)}
        </small>
      )}
      <hr />
      <div className="row">
        <Folder20Regular />
        <strong>{t('export.folder')}</strong>
        <span className="grow cut" data-tip={displayPath(folder)}>
          {displayPath(folder)}
        </span>
        <B data-feature="export.folder" label={t('browse')} disabled={submitting} onClick={chooseFolder} />
      </div>
      {!settings && (
        <>
          <Check
            data-feature="export.roll-folders"
            value={!!state.exportPlans.usesRollFolders}
            change={(value) => command({ type: 'exportPlan', action: 'rollFolders', value })}
          />
          {state.exportPlans.usesRollFolders ? check?.folderExample && (
            <small className="cut" data-tip={check.folderExample}>{check.folderExample.replaceAll('/', '\\')}</small>
          ) : new Set(ids.map((id) => get().rollFor.get(id)?.id)).size > 1 && <small>{t('export.roll-hint')}</small>}
          <Pick
            data-feature="export.same-name"
            value={policy}
            options={sameNamePolicies}
            format={(v) => t('sameName.' + v)}
            change={checkExport}
          />
          {check && (
            <small data-feature="export.same-name.effect" aria-live="polite">
              {effect(check)}
            </small>
          )}
        </>
      )}
      <p data-feature="export.summary">
        {check?.skippedMasters ? t('export.fileCount', check.files) : (
          <>
            {!settings && t(ids.length === 1 ? 'frame' : 'frames', ids.length) + (outputs > 1 ? ' × ' : ' · ')}
            {outputs > 1 ? t('export.outputs', outputs, outputs * ids.length) : summary}
          </>
        )}
      </p>
      {!!check?.skippedMasters && <small role="status">{t(skipKey, check.skippedMasters)}</small>}
      {check?.grayFiles !== undefined && (
        <small role="status">{t('export.grayCount', check.grayFiles, check.files - check.grayFiles)}</small>
      )}
      {check?.estimatedBytes !== undefined && check.freeBytes !== undefined && (
        <small data-feature="export.space" className={check.estimatedBytes > check.freeBytes ? 'warn' : undefined} aria-live="polite">
          {t(
            check.estimatedBytes > check.freeBytes ? 'export.space.short' : 'export.space.estimate',
            size(check.estimatedBytes),
            size(check.freeBytes),
          )}
        </small>
      )}
    </>
  )
  if (settings)
    return (
      <>
        {form}
        <B primary label={t('save')} disabled={submitting} onClick={save} />
      </>
    )
  return (
    <Sheet
      data-feature="export.setup"
      extra={<GuideLink topic="export" />}
      title={t('export.setup')}
      width={580}
      close={close}
      onEnter={save}
      footer={
        <>
          {state.firstRollReviewCount !== undefined && (
            <div className={s.review} id="first-roll-review" role="status" aria-atomic="true" data-roll-review="">
              <strong>
                {t('firstRoll.scope', ids.length, state.firstRollReviewCount)}
                {check && ' · ' + t('export.fileCount', check.files)}
              </strong>
              <span>
                {summary}{(d.format === 'jpeg' || d.format === 'avif') && ' · ' + Math.round(d.jpegQuality * 100) + '%'}
                {outputs > 1 && ' · ' + t('firstRoll.additional', outputs - 1)}
              </span>
              {/* Elide the start of a long path, keeping the destination visible. */}
              <span className="cut" dir="rtl" data-tip={displayPath(folder)}>
                <bdi dir="ltr">{displayPath(folder)}</bdi>
              </span>
            </div>
          )}
          <B data-feature="export.enqueue" primary disabled={!ids.length || !!nothing || submitting} title={nothing} onClick={save}
            aria-describedby={state.firstRollReviewCount ? 'first-roll-review' : undefined} />
          <Cancel />
        </>
      }
    >
      {form}
    </Sheet>
  )
}
function Queue() {
  const jobs = useUI((s) => s.state.exportJobs),
    offline = new Set(useUI((s) => s.state.missingOriginals)),
    sequenceProgress = useUI((s) => s.state.sequenceExportProgress),
    paused = useUI((s) => s.state.queuePaused),
    problem = useUI((s) => s.state.queueProblem),
    failures = jobs.filter((j) => j.status === 'failed' && !j.retryBlocked).length,
    locked = useUI((s) => s.state.protection === 'locked')
  const pending = jobs.filter((j) => ['running', 'queued'].includes(j.status)).length
  return (
    <Sheet
      data-feature="queue.show"
      width={720}
      title={t('queue.show')}
      close={close}
      footer={
        <>
          <B
            data-feature="queue.clear"
            disabled={locked || pending === jobs.length}
            onClick={() => command({ type: 'queue', action: 'clear' })}
          />
          <span className="grow" />
          {failures > 1 && !locked && (
            <B data-feature="queue.retry-failed" onClick={() => command({ type: 'queue', action: 'retryFailed' })}>
              {t('queue.retry-failed', failures)}
            </B>
          )}
          {paused && !locked && (
            <B data-feature="queue.resume" label={t(pending ? 'queue.resume' : 'queue.retrySave')}
              onClick={() => command({ type: 'queue', action: 'resume' })} />
          )}
          <B
            data-feature="queue.all"
            disabled={!pending || locked}
            onClick={() => command({ type: 'queue', action: 'cancel' })}
          />
          <Done />
        </>
      }
    >
      {locked && <p data-feature="queue.snapshot">{t('queue.snapshot')}</p>}
      {paused && (
        <p className="wrap warn" data-feature="queue.paused">
          {problem ? studioText(problem) : t(pending ? 'queue.paused' : 'studio.queueSavePending')}
          {problem && !locked && (
            <B data-feature="queue.move-waiting" onClick={() => command({ type: 'queue', action: 'moveWaiting' })} />
          )}
        </p>
      )}
      {!jobs.length ? (
        <p data-feature="queue.empty">{t('queue.empty')}</p>
      ) : (
        <>
          <div className="row" data-feature="queue.progress">
            <progress aria-label={t('queue.progress')} max={jobs.length} value={jobs.length - pending + (sequenceProgress ?? 0)} />
            <Badge>
              {jobs.length - pending}/{jobs.length}
            </Badge>
          </div>
          {jobs.map((j) => (
            <div key={j.id} className={'row ' + s.job}>
              {j.skipped ? (
                <SubtractCircle20Regular className="dim" />
              ) : j.status === 'completed' ? (
                <CheckmarkCircle20Filled className="good" />
              ) : j.status === 'failed' ? (
                <DismissCircle20Filled className="danger" />
              ) : j.status === 'cancelled' ? (
                <DismissCircle20Filled className="dim" />
              ) : j.status === 'running' ? (
                <ArrowSync20Regular className={'accent ' + s.running} />
              ) : (
                <Clock20Regular />
              )}
              <div className={'stack grow ' + s.detail}>
                <strong data-tip={j.asset.filename} className="cut">{j.asset.filename}</strong>
                <small className="cut" data-tip={displayPath(j.destinationURL)}>
                  {displayPath(j.destinationURL)}
                </small>
                <small>
                  {j.recipe.linearDNG ? t('export.linearDNG') : j.recipe.format.toUpperCase()} · {t(j.recipe.linearDNG ? 'export.dngProfile' : j.recipe.picture === 'flatMaster' ? 'export.flatMaster' : j.recipe.grayscale ? 'export.gray' : j.recipe.colorSpace)} · {t('bitDepth', j.recipe.bitDepth)}
                </small>
                {j.status === 'running' && <progress aria-label={t('running') + ' · ' + j.asset.filename} value={sequenceProgress} />}
                {j.failureMessage && (
                  <small data-feature="queue.failed" className="danger">
                    {j.status === 'failed' && !j.retryBlocked && offline.has(j.asset.id)
                      ? t('studio.originalOffline', j.asset.filename) : j.failureMessage}
                  </small>
                )}
              </div>
              {j.skipped ? <span data-feature="queue.skipped"><Badge>{t('queue.skipped')}</Badge></span> : <Badge>{t(j.status)}</Badge>}
              {j.status === 'completed' ? (
                <>
                  <B
                    data-feature="queue.folder"
                    onClick={() => reveal(j.destinationURL.slice(0, j.destinationURL.lastIndexOf('/')))}
                  />
                  <B data-feature="queue.reveal" onClick={() => reveal(j.destinationURL)} />
                </>
              ) : j.status === 'queued' || j.status === 'running' ? (
                <B
                  data-feature="queue.cancel"
                  disabled={locked}
                  onClick={() => command({ type: 'queue', action: 'cancel', id: j.id })}
                />
              ) : (
                <B
                  data-feature="queue.retry"
                  disabled={locked || j.retryBlocked}
                  onClick={() => command({ type: 'queue', action: 'retry', id: j.id })}
                />
              )}
            </div>
          ))}
        </>
      )}
    </Sheet>
  )
}
function PasteGroup({
  'data-feature': id,
  keys,
  change,
}: {
  'data-feature': string
  keys: string[]
  change: (keys: string[]) => void
}) {
  const k = id.slice(6)
  return (
    <Check
      box
      title={t('detail.' + k)}
      data-feature={id}
      value={keys.includes(k)}
      change={(v) => change(v ? [...keys, k] : keys.filter((key) => key !== k))}
    />
  )
}
function Paste() {
  const state = useUI((s) => s.state),
    [keys, change] = useState(state.pasteGroups)
  function submit() {
    if (keys.length) {
      ui({ tool: 'none', compare: false })
      void command({ type: 'paste', groups: keys })
      close()
    }
  }
  return (
    <Sheet
      data-feature="edit.selective"
      title={t('edit.selective')}
      close={close}
      onEnter={submit}
      footer={
        <>
          <B data-feature="paste.all" onClick={() => change(groups)} />
          <B data-feature="paste.standard" onClick={() => change(standard)} />
          <div className="grow" />
          <B primary label={t('edit.paste')} disabled={!keys.length} onClick={submit} />
          <Cancel />
        </>
      }
    >
      <small>
        {state.adjustmentClipboard?.sourceFilename} → {t('selected', state.selectedAssetIDs.length)}
      </small>
      <div className={s.groups}>
        <PasteGroup data-feature="paste.conversion" keys={keys} change={change} />
        <PasteGroup data-feature="paste.tone" keys={keys} change={change} />
        <PasteGroup data-feature="paste.white" keys={keys} change={change} />
        <PasteGroup data-feature="paste.curve" keys={keys} change={change} />
        <PasteGroup data-feature="paste.mono" keys={keys} change={change} />
        <PasteGroup data-feature="paste.grade" keys={keys} change={change} />
        <PasteGroup data-feature="paste.lut" keys={keys} change={change} />
        <PasteGroup data-feature="paste.skin" keys={keys} change={change} />
        <PasteGroup data-feature="paste.border" keys={keys} change={change} />
        <PasteGroup data-feature="paste.masks" keys={keys} change={change} />
        <PasteGroup data-feature="paste.orientation" keys={keys} change={change} />
        <PasteGroup data-feature="paste.crop" keys={keys} change={change} />
        <PasteGroup data-feature="paste.heal" keys={keys} change={change} />
      </div>
      <p>{t('pasteHint')}</p>
    </Sheet>
  )
}
/** Keys that belong to a gesture on the photo rather than to a command. */
export const canvasHelp = [
  ['help.space', 'help.hand'],
  ['X / Enter / Esc', 'help.crop'],
  ['help.cropNudgeKeys', 'help.cropNudge'],
  ['help.cropDragKeys', 'help.cropDrag'],
  ['help.surveyKeys', 'help.survey'],
  ['help.dragOutKeys', 'share.drag-out'],
]
function Help({ edit = false }: { edit?: boolean }) {
  const [record, listen] = useState('')
  const overrides = useUI((s) => s.state.shortcutOverrides)
  const issue = useUI((s) => s.state.shortcutIssue)
  const row = ([key, id]: string[], scope = '', slot = shortcutSlots[scope + key]) => {
    return (
      <div className="row" key={slot || key}>
        <span className="grow">{t(/^fineTune\./.test(id) ? 'command.' + id : id)}</span>
        {edit && slot ? (
          <>
            <button data-slot={slot} onClick={() => listen(slot)} onBlur={() => listen('')}
              onKeyDown={(e) => {
                if (composing(e.nativeEvent) || record !== slot || ['Alt', 'Control', 'Shift', 'Meta'].includes(e.key)) return
                e.stopPropagation()
                e.preventDefault()
                listen('')
                if (e.key === 'Escape') return
                const modifiers = +e.ctrlKey + 2 * +e.shiftKey + 4 * +e.altKey + 16 * +e.metaKey
                command({ type: 'shortcut', slot, binding: { key: e.key.toLowerCase(), modifiers } })
              }}>
              {record === slot ? t('shortcut.record') : key ? keyTitle(key) : t('shortcut.none')}
            </button>
            {!!overrides[slot]?.key && <B label={t('shortcut.reset')} onClick={() => command({ type: 'shortcut', slot })} />}
          </>
        ) : <kbd>{keyTitle(key)}</kbd>}
      </div>
    )
  }
  return (
    <>
      {edit && (
        <div data-feature="settings.shortcuts" className={'row ' + s.shortcutBar}>
          <strong className="grow">{t('settings.shortcuts')}</strong>
          {!!issue && !record && <span role="alert" className="danger">{studioText(issue)}</span>}
          <B label={t('shortcut.resetAll')} disabled={!Object.keys(overrides).length}
            onClick={() => command({ type: 'shortcut', resetAll: true })} />
        </div>
      )}
      <div className={s.help}>{Object.entries(shortcuts).map((item) => row(item))}
        {edit && Object.entries(keyless).map(([slot, id]) => row(['', id], '', slot))}
      </div>
      <h2>{t('edit.speed-edit')}</h2>
      <p className="dim">{t('speedEdit.help')}</p>
      <div className={s.help}>
        {Object.entries(speedEditKeys).map(([key, id]) => row([key, 'inspector.' + id], 'hold:'))}
      </div>
      <h2>{t('help.lightbox')}</h2>
      <div className={s.help}>
        {Object.entries(lightboxKeys).map((item) => row(item, 'lightbox:'))}
        <div className="row">
          <kbd>{t('key.Space')}</kbd>
          <span>{t('help.loupe')}</span>
        </div>
      </div>
      <h2>{t('edit.printer-keys') + ' · ' + t('printer.third')}</h2>
      <div className={s.help}>
        {Object.entries(printerKeys).map(([key, id]) => (
          <div className="row" key={id}>
            <span className="grow">{t('command.' + id)}</span>
            <kbd>{keyTitle(key)}</kbd>
          </div>
        ))}
      </div>
      <h2>{t('help.canvas')}</h2>
      <div className={s.help}>
        {canvasHelp.map(([keys, id]) => (
          <div className="row" key={id}>
            <kbd>{keys.includes('.') ? t(keys) : keys}</kbd>
            <span>{t(id)}</span>
          </div>
        ))}
      </div>
    </>
  )
}
/** Author and copyright of every exported file. */
function Signature() {
  const p = useUI((s) => s.state.preferences)
  const [author, setAuthor] = useState(p.exportAuthor ?? ''),
    [copyright, setCopyright] = useState(p.exportCopyright ?? '')
  const set = (values: Partial<Preferences>) => void command({ type: 'preferences', values })
  return (
    <section className={s.signature} aria-label={t('settings.signature')}>
      <strong>{t('settings.signature')}</strong>
      <label className="row">
        {t('settings.author')}
        <input
          data-feature="settings.author"
          type="text"
          className="grow"
          maxLength={200}
          value={author}
          onChange={(e) => {
            setAuthor(e.target.value)
            set({ exportAuthor: e.target.value })
          }}
        />
      </label>
      <label className="row">
        {t('settings.copyright')}
        <input
          data-feature="settings.copyright"
          type="text"
          className="grow"
          maxLength={200}
          placeholder={t('settings.copyrightExample')}
          value={copyright}
          onChange={(e) => {
            setCopyright(e.target.value)
            set({ exportCopyright: e.target.value })
          }}
        />
      </label>
      <small>{t('settings.signatureHint')}</small>
    </section>
  )
}
function RollHistorySheet() {
  const draft = useUI((s) => s.state.rollHistory)
  if (!draft) return null
  const cancel = () => void command({ type: 'rollHistory', action: 'close' })
  const apply = () => {
    if (draft.canRestore) void command({ type: 'rollHistory', action: 'restore' })
  }
  return (
    <Sheet title={draft.name} close={cancel} onEnter={apply} width={490} footer={
      <>
        <B primary label={t('history.restore')} disabled={!draft.canRestore} onClick={apply} />
        <B label={t('cancel')} onClick={cancel} />
      </>
    }>
      <div className="stack">
        <p>{t('history.help')}</p>
        {!!draft.dates.length && <Pick label={t('history.date')} value={String(draft.selected ?? '')}
          options={['', ...draft.dates.map(String)]} format={(v) => v ? date(Number(v)) : t('history.choose')}
          change={(v) => { if (v) void command({ type: 'rollHistory', action: 'inspect', date: Number(v) }) }} />}
        <div role="status">
          {draft.busy ? <progress aria-label={t('history.reading')} /> : !draft.dates.length ? t('history.empty')
            : draft.unreadable ? t('history.damaged') : draft.changed !== undefined ? t('history.count', draft.changed)
              : draft.selected !== undefined ? t('history.absent') : null}
          {draft.locked > 0 && <p>{t('history.locked', draft.locked)}</p>}
          {!!draft.missingLooks.length && <p className="warn">{t('history.missing', draft.missingLooks.join(', '))}</p>}
        </div>
      </div>
    </Sheet>
  )
}

function ArchiveSettings() {
  const a = useUI((s) => s.state.archive)
  return (
    <div data-feature="settings.archive" className="stack">
      <strong>{t('settings.archive')}</strong>
      <small>{t('archive.help')}</small>
      {a.folder && <div className="row">
        <span className="grow cut" title={a.folder}>{a.folder}</span>
        {a.last && <small>{t('settings.backup')} · {date(a.last)}</small>}
      </div>}
      {a.sameVolume && <small className="warn">{t('archive.same')}</small>}
      {a.overdue && <small role="status" className="warn">{t('archive.overdue')}</small>}
      {a.busy || a.pending ? (
        <div className="wrap">
          {a.busy && <progress aria-label={t('archive.busy')} />}
          <span role="status" className="grow">{t(a.busy ? 'archive.busy' : 'archive.pending')}</span>
          <B label={t(a.pending ? 'archive.discard' : 'archive.cancel')} onClick={() => execute('archive.cancel')} />
        </div>
      ) : (
        <>
          <div className="row">
            <B label={t('archive.choose')} disabled={!can('archive.now')} onClick={() => command({ type: 'archive', action: 'choose' })} />
            {a.folder && <>
              <B label={t('archive.now')} disabled={!can('archive.now')} onClick={() => execute('archive.now')} />
              <B label={t('archive.stop')} onClick={() => command({ type: 'archive', action: 'stop' })} />
            </>}
          </div>
          {!can('archive.now') && <small>{t('archive.readOnly')}</small>}
          <div className="row">
            <B label={t('archive.restore')} disabled={!can('archive.restore')} onClick={() => execute('archive.restore')} />
          </div>
        </>
      )}
    </div>
  )
}

/** Another language needs a restart, which waits for running work. */
function LanguageSetting() {
  const chosen = useUI((s) => s.state.preferences.language ?? 'system'),
    changed = useUI((s) => !!s.startLanguage && s.startLanguage !== chosen),
    busy = useUI((s) => s.state.restartBlocked ?? (!!s.state.batch || activeJobs())),
    [restarting, restart] = useState(false)
  useEffect(() => {
    if (!restarting || (changed && busy)) return
    restart(false)
    if (changed) quit('restart')
  }, [restarting, changed, busy])
  return <>
    <Pick
      data-feature="settings.language"
      value={chosen}
      options={['system', 'zh-Hans', 'zh-Hant', 'en', 'ja'] as const}
      format={(k) => t('language.' + k)}
      change={(language: InterfaceLanguage) => void command({ type: 'preferences', values: { language } })}
    />
    {changed && <>
      <small role="status">{t(restarting ? 'language.restartBusy' : 'language.restart')}</small>
      <B label={t(restarting ? 'cancel' : 'language.restartButton')} onClick={() => restart(!restarting)} />
    </>}
  </>
}

function Settings() {
  const [tab, select] = useState('settings.general'),
    state = useUI((s) => s.state),
    p = state.preferences
  const roll = state.rolls.find((r) => !r.removedAt && r.id === state.selectedRollID) ?? state.rolls.find((r) => !r.removedAt)
  // Windows asks for more than the setting does.
  const systemText = useUI((s) => textScale(s) > textScale({ ...s, systemText: 1 }))
  const set = (values: Partial<Preferences>) => command({ type: 'preferences', values })
  return (
    <Sheet title={t('shell.settings')} width={tab === 'settings.help' ? 820 : 580} close={close}
      footer={tab === 'settings.general' ? <Done /> : undefined}>
      <Tabs
        label="shell.settings"
        options={['settings.general', 'settings.export', 'settings.help']}
        value={tab}
        change={select}
      />
      {tab === 'settings.general' ? (
        <div data-feature="settings.general" className={s.settings}>
          <Pick
            data-feature="settings.appearance"
            value={p.appearance}
            options={['dark', 'light', 'system', 'contrast'] as const}
            change={(appearance) => set({ appearance })}
          />
          <Pick
            data-feature="settings.text-size"
            value={p.textSize ?? 'standard'}
            options={['standard', 'large', 'larger'] as const}
            format={(k) => t('text.' + k)}
            change={(textSize) => set({ textSize })}
          />
          {systemText && <small>{t('text.system')}</small>}
          <LanguageSetting />
          <Check
            data-feature="settings.advance"
            value={p.autoAdvance}
            change={(autoAdvance) => set({ autoAdvance })}
          />
          <Pick
            data-feature="settings.quality"
            value={p.previewQuality}
            options={['standard', 'high', 'maximum'] as const}
            change={(previewQuality) => set({ previewQuality })}
          />
          {/* jnl-feature: softproof.preview */}
          {(() => {
            const proof = p.softProof,
              intent = proof?.intent ?? 1
            return (
              <section data-feature="softproof.preview" aria-label={t('softProof.title')} className="stack">
                <strong>{t('softProof.title')}</strong>
                <div className="row" style={{ flexWrap: 'wrap' }}>
                  <Check
                    label={t('softProof.enable')}
                    value={proof?.enabled === true}
                    disabled={!proof?.available}
                    title={!proof?.available ? t('softProof.profile.missing') : undefined}
                    change={(enabled) => void command({ type: 'preferences', values: { softProof: { enabled, intent, gamutWarning: proof?.gamutWarning ?? false } } })}
                  />
                  <B  label={t('softProof.choose')} onClick={() => void command({ type: 'preferences', values: { pickSoftProof: true } })} />
                </div>
                <small>{proof?.profileName ?? t('softProof.profile.none')}</small>
                <Pick
                  label={t('softProof.intent')}
                  value={String(intent)}
                  options={['0', '1', '2', '3']}
                  format={(value) => t('softProof.intent.' + ({ '0': 'perceptual', '1': 'relative', '2': 'saturation', '3': 'absolute' }[value] ?? 'relative'))}
                  change={(value) => void command({ type: 'preferences', values: { softProof: { enabled: proof?.enabled ?? false, intent: Number(value) as 0 | 1 | 2 | 3, gamutWarning: proof?.gamutWarning ?? false } } })}
                />
                <Check
                  label={t('softProof.gamutWarning')}
                  value={proof?.gamutWarning === true}
                  disabled={!proof?.available}
                  change={(gamutWarning) => void command({ type: 'preferences', values: { softProof: { enabled: proof?.enabled ?? false, intent, gamutWarning } } })}
                />
                <small>{t('softProof.gamutHint')}</small>
                {proof?.error && <small role="status" className="warn">{t(proof.error)}</small>}
              </section>
            )
          })()}
          <Check
            data-feature="settings.strip"
            value={p.showsFilmstrip}
            change={(showsFilmstrip) => set({ showsFilmstrip })}
          />
          <Check
            data-feature="settings.preset-preview"
            value={p.presetPreview !== false}
            change={(presetPreview) => set({ presetPreview })}
          />
          <hr />
          <Check
            data-feature="settings.convert-imports"
            value={!!p.convertsImports}
            change={(convertsImports) => set({ convertsImports })}
          />
          <Check
            data-feature="settings.auto-balance"
            value={p.balancesColour !== false}
            change={(balancesColour) => set({ balancesColour })}
          />
          <Check
            data-feature="settings.auto-headroom"
            value={p.keepsQuietScenes !== false}
            change={(keepsQuietScenes) => set({ keepsQuietScenes })}
          />
          <small>{t('settings.development.hint')}</small>
          <hr />
          <Check data-feature="settings.notify" value={p.notifies !== false} change={(notifies) => set({ notifies })} />
          <small>{t('settings.notify.hint')}</small>
          <hr />
          <div className="row">
            <strong>{t('settings.library')}</strong>
            <span style={{ userSelect: 'text' }} className="grow">
              {displayPath(state.libraryFolderURL)}
            </span>
            <B
              data-feature="settings.library"
              label={t('show')}
              onClick={() => execute('settings.library')}
            />
          </div>
          <div data-feature="settings.backup" className="row">
            {t('settings.backup')}
            <small className="end">{state.backupDate ? date(state.backupDate) : t('never')}</small>
          </div>
          {roll && <div className="row">
            <span className="grow cut">{roll.name}</span>
            <B data-feature="library.history" disabled={!!state.batch || !!state.protection || !!get().importing}
              onClick={() => command({ type: 'rollHistory', action: 'open', rollID: roll.id })} />
          </div>}
          <p>
            <Info20Regular />
            {t('history.keep')}
          </p>
          <ArchiveSettings />
          <LibraryCheckSettings />
        </div>
      ) : tab === 'settings.export' ? (
        <div className="stack" data-feature="settings.export">
          <Signature />
          <div className={s.settings}>
            <Pick
              data-feature="settings.drag-out"
              value={p.dragOut ?? 'share'}
              options={['share', 'recipe'] as const}
              format={(v) => t('dragOut.' + v)}
              change={(dragOut) => set({ dragOut })}
            />
            <small>{t('settings.dragOutHint')}</small>
            <div className="row">
              {t('settings.editor')}
              <span className="end cut">{p.editor ?? t('settings.editorNone')}</span>
              <B data-feature="settings.editor" label={t('choose')} onClick={() => command({ type: 'chooseEditor' })} />
            </div>
            <small>{t('settings.editorHint')}</small>
          </div>
          <Recipe settings />
        </div>
      ) : (
        <div data-feature="settings.help">
          <Help edit />
        </div>
      )}
    </Sheet>
  )
}
function WhatsNew() {
  const notes = useUI((s) => s.state.releaseNotes)
  const close = () => command({ type: 'closeNotes' })
  if (!notes) return null
  return (
    <Sheet data-feature="shell.whats-new" title={t('shell.whats-new') + ' · ' + notes.version} close={close}
      onEnter={close} footer={<B primary label={t('done')} onClick={close} />}>
      <div className={s.notes}>
        {notes.lines.map((line, i) =>
          line.startsWith('- ') ? <p key={i} data-item>{line.slice(2)}</p> : i ? <h3 key={i}>{line}</h3> : <p key={i}>{line}</p>
        )}
      </div>
    </Sheet>
  )
}
function RenameFiles() {
  const draft = useUI((s) => s.state.renameDraft)
  const [template, set] = useState(draft?.template ?? '')
  if (!draft) return null
  const close = () => command({ type: 'renameFiles', action: 'close' })
  const preview = (template: string) => {
    set(template)
    command({ type: 'renameFiles', action: 'preview', template })
  }
  const enabled = draft.canApply && template === draft.template
  const apply = () => {
    if (enabled) command({ type: 'renameFiles', action: 'apply', template })
  }
  return (
    <Sheet data-feature="photo.rename" title={t('photo.rename')} close={close} onEnter={apply} width={560}
      footer={<><B primary label={t('photo.rename')} onClick={apply} disabled={!enabled} /><B label={t('cancel')} onClick={close} /></>}>
      <label className="row">
        {t('export.template')}
        <input type="text" className="grow" autoFocus maxLength={160} value={template} onChange={(e) => preview(e.target.value)} />
      </label>
      <div className="wrap">
        {tokens.map((key) => (
          <B key={key} label={t('token.' + key)} title={'{' + key + '}'} onClick={() => preview(appendToken(template, key))} />
        ))}
      </div>
      <div className={s.names}>
        {draft.rows.map((row) => (
          <div key={row.id}>
            <span className="cut" title={row.before}>{row.before}</span>→<span className="cut" title={row.after}>{row.after}</span>
          </div>
        ))}
      </div>
      {draft.conflict && <p role="alert" className="danger">{t('rename.conflict')}</p>}
      <small>{draft.offline > 0 && t('rename.offline', draft.offline)}</small>
    </Sheet>
  )
}
type Found = { group: PaletteGroup; rank: number; command?: Listed; place?: PalettePlace }
const paletteIcons = {
  roll: <VideoClip20Regular />, album: <Options20Regular />, preset: <Color20Regular />, stock: <Tag20Regular />, keyword: <Tag20Regular />,
}
const groupOrder: PaletteGroup[] = ['recentPlaces', 'recentCommands', 'commands', 'rolls', 'albums', 'presets', 'stocks', 'keywords']
/** What cannot be taken back in one glance is never offered as recent. */
const forgets = (name: string) => /trash|delete|remove|empty/.test(name)

function Palette() {
  const [query, search] = useState(get().paletteText ?? ''),
    [index, select] = useState(0),
    [found, setFound] = useState<PaletteResults & { text?: string }>({ places: [], recentCommands: [] }),
    waits = useRef(false),
    list = useRef<HTMLDivElement>(null),
    text = query.trim(),
    way = (x: Listed) => x.path.map((id) => t(id)).join(' › ')
  useEffect(() => {
    let live = true
    void client.invoke('studio.palette', { text: text.slice(0, 200) }).then((r) => live && setFound({ ...r, text }), () => {})
    return () => { live = false }
  }, [text])
  useEffect(() => ui({ paletteText: undefined }), [])
  const possible = allCommands.filter((x) => x.name !== 'palette' && can(x.name))
  const near = useUI((s) => s.state.nearCropFormat)
  const albums = useUI((s) => s.state.photoAlbums)
  const choices = can('inspector.frame.ratio') ? cropChoices(near) : []
  const match = (name: string) => choices.find((o) => name === 'cropRatio.' + o.id)
  const title = (x: Listed) => {
    const option = match(x.name)
    const album = albums.find((o) => x.name === 'toggleAlbum.' + o.id)
    if (album) return t(album.holds ? 'album.take-from' : 'album.add-to', album.name)
    return option ? cropTitle(option.id, near) : rowLabel(x.row)
  }
  possible.push(...choices.map((o) => ({ name: 'cropRatio.' + o.id, row: {}, path: ['menu.develop', 'menu.ratio'] })))
  if (can('album.toggle')) possible.push(...albums.map((x) => ({ name: 'toggleAlbum.' + x.id, row: {}, path: ['menu.photo', 'menu.photoAlbums'] })))
  const places = found.places.filter((p) => (p.group === 'recentPlaces') === !text)
    .map((place): Found => ({ group: place.group, rank: place.rank, place }))
  let rows: Found[]
  if (text) {
    rows = [...places, ...possible.flatMap((command): Found[] => {
      const value = rank(text, title(command), [way(command)])
      return value === undefined ? [] : [{ group: 'commands', rank: value, command }]
    })]
    // The group with the best match comes first.
    // A film is written on the roll, so it never comes before what only opens.
    const best = (g: PaletteGroup) => g === 'stocks' ? Infinity : Math.min(...rows.filter((r) => r.group === g).map((r) => r.rank))
    const bests = new Map(groupOrder.map((g) => [g, best(g)]))
    rows.sort((a, b) => a.group === b.group ? a.rank - b.rank :
      Math.sign(bests.get(a.group)! - bests.get(b.group)!) ||
      groupOrder.indexOf(a.group) - groupOrder.indexOf(b.group))
  } else {
    const recent = found.recentCommands.flatMap((name) => possible.find((x) => x.name === name && !forgets(name)) ?? [])
    rows = [
      ...places,
      ...recent.slice(0, 5).map((command): Found => ({ group: 'recentCommands', rank: 0, command })),
      ...possible.map((command): Found => ({ group: 'commands', rank: 0, command })),
    ]
  }
  useLayoutEffect(() => {
    const el = list.current?.querySelector('[aria-selected=true]')
    // The first row brings the title of its group along.
    ;(index ? el : el?.previousElementSibling)?.scrollIntoView({ block: 'nearest' })
  }, [index])
  function go(row?: Found) {
    if (!row || row.place?.refusal) return
    close()
    if (row.place) {
      void command({ type: 'openPlace', target: row.place.target, id: row.place.id })
      return
    }
    const k = row.command!.name
    const option = match(k)
    if (option) return cropTo(option.id)
    if (k.startsWith('toggleAlbum.')) return void command({ type: 'photoAlbum', action: 'toggle', id: k.slice(12) })
    void command({ type: 'preferences', values: { recentCommand: k } })
    // Picker commands expose their choices through the appropriate inspector tab.
    if (['contact.rating', 'contact.label', 'preset.choose', 'inspector.frame.ratio'].includes(k)) {
      if (get().photoOnly) showPane('inspector')
      ui({
        inspector: true,
        tab: k === 'preset.choose' ? 'develop' : k === 'inspector.frame.ratio' ? 'frame' : 'info',
      })
      requestAnimationFrame(() => {
        const key = k.replace('contact.', 'inspector.info.')
        const el = document.querySelector<HTMLElement>('aside [data-feature="' + key + '"]')
        el?.scrollIntoView({ block: 'nearest' })
        ;(el?.querySelector('button') ?? el)?.focus()
      })
      return
    }
    execute(k)
  }
  // Return may come before the answer to the last letter.
  const isCurrent = found.text === text
  useEffect(() => {
    if (isCurrent && waits.current) go(rows[index])
    waits.current = false
  }, [found])
  return (
    <Sheet title={t('palette')} close={close} width={580} onEnter={() => (isCurrent ? go(rows[index]) : (waits.current = true))}>
      <label className={s.find} data-feature="shell.palette">
        <Search20Regular />
        <input
          autoFocus
          type="search"
          aria-controls="palette-rows"
          aria-activedescendant={rows[index] && 'palette-' + index}
          aria-label={t('palette')}
          placeholder={t('palette.prompt')}
          value={query}
          onChange={(e) => {
            search(e.target.value)
            select(0)
            waits.current = false
          }}
          onKeyDown={(e) => {
            if (!composing(e.nativeEvent) && rows.length && ['ArrowDown', 'ArrowUp'].includes(e.key)) {
              e.preventDefault()
              select(Math.min(rows.length - 1, Math.max(0, index + (e.key === 'ArrowDown' ? 1 : -1))))
            }
          }}
        />
      </label>
      <ScrollViewer className={s.found}>
        {!rows.length && <p role="status">{t('palette.none')}</p>}
        <div ref={list} className={s.results} id="palette-rows" role="listbox" data-feature="shell.palette-places" aria-label={t('palette')}>
          {[...new Set(rows.map((r) => r.group))].map((group) => (
            <div key={group} role="group" aria-label={t('palette.' + group)} data-group={group}>
              <strong aria-hidden>{t('palette.' + group)}</strong>
              {rows.map((row, i) => {
                if (row.group !== group) return
                const { command: x, place } = row,
                  key = x && keyOf(x.name),
                  refusal = place?.refusal && studioText(place.refusal)
                return (
                  <button
                    key={x?.name ?? place!.target + place!.id}
                    type="button"
                    role="option"
                    id={'palette-' + i}
                    className="ghost"
                    aria-selected={i === index}
                    aria-disabled={!!refusal}
                    onClick={() => go(row)}
                    onContextMenu={(e) => {
                      if (place?.target !== 'keyword') return
                      e.preventDefault()
                      void command({ type: 'words', action: 'renamePrompt', old: place.id })
                    }}
                  >
                    {x ? <WindowConsole20Regular /> : paletteIcons[place!.target]}
                    <span className="cut">{x ? title(x) : place!.title}</span>
                    <small className="cut">{x ? way(x) : refusal || place!.detail}</small>
                    {key && <kbd className="end">{key}</kbd>}
                  </button>
                )
              })}
            </div>
          ))}
        </div>
      </ScrollViewer>
    </Sheet>
  )
}
function Recover() {
  const recover = (mode: 'new' | 'backup' | 'readonly') => {
    void command({ type: 'recover', mode })
    close()
  }
  return (
    <Sheet
      data-feature="protection.recover"
      title={t('protection.recover')}
      close={() => recover('readonly')}
    >
      <p>{t('damaged')}</p>
      {get().state.recoveryBackupDate && (
        <B primary data-feature="protection.backup" onClick={() => recover('backup')}>
          {t('protection.backup')} · {date(get().state.recoveryBackupDate!)}
        </B>
      )}
      <B
        data-feature="protection.new"
        onClick={() => confirmAction(t('protection.new'), () => recover('new'), t('safe'))}
      />
      <B data-feature="protection.later" onClick={() => recover('readonly')} />
    </Sheet>
  )
}
function Restart() {
  const busy = useUI((s) => s.state.restartBlocked ?? (!!s.state.batch || activeJobs()))
  return (
    <Sheet
      title={t('update.restart')}
      close={close}
      footer={
        <>
          <B
            primary
            disabled={busy}
            label={t('update.restart')}
            onClick={() => {
              void command({ type: 'restartUpdate' })
              close()
            }}
          />
          <Cancel />
        </>
      }
    >
      <p>{t(busy ? 'update.restartBusy' : 'update.readyMessage')}</p>
    </Sheet>
  )
}
export function Sheets() {
  const name = useUI((s) => s.sheet)
  switch (name) {
    case 'export':
      return <Recipe />
    case 'contact':
      return <ContactSheet />
    case 'photoPrint':
      return <PhotoPrint />
    case 'recipe':
      return <Recipes />
    case 'printMap':
      return <PrintMap />
    case 'log':
      return <FrameLog />
    case 'album':
      return <Album />
    case 'web':
      return <WebAlbum />
    case 'level':
      return <Level />
    case 'copyCheck':
      return <CopyCheckPanel />
    case 'lightCheck':
      return <LightCheckPanel />
    case 'whiteSource':
      return <WhiteSource />
    case 'fixedDust':
      return <FixedDust />
    case 'retakes':
      return <Retakes />
    case 'scanRigs':
      return <ScanRigs />
    case 'match':
      return <Match />
    case 'tether':
      return <Tether />
    case 'whatsNew':
      return <WhatsNew />
    case 'renameFiles':
      return <RenameFiles />
    case 'filmStock':
      return <FilmStock />
    case 'rollHistory':
      return <RollHistorySheet />
    case 'threeLight':
      return <ThreeLight />
    case 'exposureBracket':
      return <ExposureBracket />
    case 'newPhotos':
      return <NewPhotos />
    case 'movePhotos':
      return <MoveRoll />
    case 'yearbook':
      return <Yearbook />
    case 'queue':
      return <Queue />
    case 'failures':
      return <Failures />
    case 'settings':
      return <Settings />
    case 'selective':
      return <Paste />
    case 'help':
      return (
        <Sheet title={t('shell.help')} width={830} close={close}>
          <Help />
        </Sheet>
      )
    case 'split':
      return <Split />
    case 'recover':
      return <Recover />
    case 'palette':
      return <Palette />
    case 'restart':
      return <Restart />
    case 'about':
      return (
        <Sheet title={t('shell.about')} close={close}>
          <div className="row">
            <img width="80" src="./icon.png" alt="" />
            <div>
              <h1>{t('app')}</h1>
              <p>
                {get().state.version} · {t(get().state.enabledCommands ? 'windows' : 'demo')}
              </p>
            </div>
          </div>
          <p>{t('notices')}</p>
          <Done />
        </Sheet>
      )
  }
}
export function Prompt() {
  const prompt = useUI((s) => s.prompt),
    error = useUI((s) => s.error),
    [text, set] = useState(prompt?.name ?? '')
  const leads = !!prompt?.alternativeLabel || !!prompt?.duplicates
  useEffect(() => {
    // The dialog begins at its close button. Of three ways, Enter takes the
    // one that is marked.
    if (leads) document.querySelector<HTMLElement>('dialog[open] footer button')?.focus()
  }, [leads])
  if (!prompt) return null
  // A failed save during quit can send both a prompt and a write error.
  // Keep the cause visible with the decision and dismiss them together.
  const dismiss = () => {
    ui({ prompt: undefined, error: undefined })
    prompt.cancel?.()
  }
  const cancelImport = () => {
    ui({ prompt: undefined, error: undefined })
    void command({ type: 'cancelImport' })
  }
  const submit = () => {
    if (prompt.name !== undefined && !text.trim()) return
    ui({ prompt: undefined, error: undefined })
    prompt.accept(text.trim())
  }
  const alternative = prompt.alternativeLabel ? () => {
    ui({ prompt: undefined, error: undefined })
    prompt.alternative?.()
  } : undefined
  return (
    <Sheet
      title={prompt.title}
      close={prompt.duplicates ? cancelImport : dismiss}
      width={prompt.candidates?.length ? (alternative ? 670 : 560) : prompt.card ? 540 : 440}
      onEnter={prompt.duplicates ? alternative ?? dismiss : submit}
      footer={prompt.duplicates ? (
        <>
          {alternative && <B primary data-feature="shell.duplicates-trash" label={prompt.alternativeLabel} onClick={alternative} />}
          <B primary={!alternative} data-feature="shell.duplicates" label={prompt.cancelLabel} onClick={dismiss} />
          <B label={prompt.confirmLabel} onClick={submit} />
          <B data-feature="shell.cancel-import" label={t('shell.cancel-import')} onClick={cancelImport} />
        </>
      ) : (
        <>
          <B
            primary
            disabled={prompt.name !== undefined && !text.trim()}
            label={prompt.confirmLabel || t('confirm')}
            onClick={submit}
          />
          {alternative && <B data-feature="shell.import-folders" label={prompt.alternativeLabel} onClick={alternative} />}
          <B label={prompt.cancelLabel || t('cancel')} onClick={dismiss} />
        </>
      )}
    >
      {error && (
        <div role="alert" className={'row danger ' + s.cause}>
          <DismissCircle20Filled />
          <span>{error}</span>
        </div>
      )}
      {prompt.card
        ? <p data-feature="shell.card-import" style={{ overflowWrap: 'anywhere' }}>{prompt.message}</p>
        : prompt.message && <p>{prompt.message}</p>}
      {!!prompt.candidates?.length && (
        <section data-feature="shell.import-review">
          <p>{t('import.matches')}</p>
          <ul aria-label={t('import.matches')} className={s.candidates} tabIndex={0}>
            {prompt.candidates.map((path, index) => <li key={index}>{path}</li>)}
          </ul>
        </section>
      )}
      {prompt.name !== undefined && (
        <input
          autoFocus
          type="text"
          aria-label={prompt.title}
          value={text}
          onChange={(e) => set(e.target.value)}
        />
      )}
    </Sheet>
  )
}
