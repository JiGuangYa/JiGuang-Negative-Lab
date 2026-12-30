import { useEffect, useRef, useState } from 'react'
import { ChevronDown20Regular, ChevronUp20Regular, ArrowUndo20Regular } from '@fluentui/react-icons'
import { B, Pick, Sheet, Slider } from './design/Controls'
import { formats, spaces, sizes, mattes, printMargin, sequenceBounds, sequenceDefaults } from './bridge/generated/spec'
import type { FrameSequenceSettings, FrameSequenceState, PhotoPrintCommand } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { client, command, get, useUI } from './store'
import { studioText, t } from './i18n'
import s from './FrameSequence.module.css'

/** The order, exact dimensions and pixels all come back from Studio. */
export function FrameSequence({ draft, printed }: { draft: FrameSequenceState; printed?: number }) {
  const { token, revision, order, settings, prepared, preparing, problem } = draft
  const canvas = useRef<HTMLCanvasElement>(null)
  const [shown, show] = useState(-1)
  const [failed, fail] = useState(false)
  const [margin, setMargin] = useState(() => get().state.photoPrintSettings.margin)
  const photos = useUI((s) => s.assets)
  const busy = printed !== undefined || preparing
  const run = (action: PhotoPrintCommand['action'], values?: Partial<PhotoPrintCommand>) =>
    void command({ type: 'photoPrint', action, token, ...values })
  // A second control can change before Studio publishes the first one.
  const pending = useRef(settings)
  const change = (values: Partial<FrameSequenceSettings>, group?: string) => {
    pending.current = { ...pending.current, ...values }
    run('changeSequence', { sequence: pending.current, group })
  }
  useEffect(() => {
    if (!draft.canUndo) pending.current = settings
  }, [draft.canUndo, settings])
  const close = () => run(printed === undefined ? 'close' : 'cancel')
  const progress = t(preparing ? 'sequence.preparing' : 'photoprint.progress', printed ?? prepared, order.length)
  const first = order[0]
  const blocked = !!problem || shown !== revision || failed
  useEffect(() => {
    if (preparing || problem) return
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        {
          assetID: first, sequenceToken: token, renderRevision: revision, original: false, purpose: 'sequence',
          maxDimension: Math.min(sequenceBounds.preview, Math.round(640 * devicePixelRatio)),
        },
        (header, pixels) => {
          if (!canvas.current) return
          upload(canvas.current, header, pixels)
          show(revision)
          fail(false)
        },
        () => fail(true),
      )
    }, 40)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [first, preparing, !!problem, revision, token])

  return (
    <Sheet title={t('sequence.compose')} width={872} close={close}
      footer={busy ? (
        <>
          <progress className="grow" aria-label={progress} value={printed ?? prepared} max={order.length} />
          <span role="status">{progress}</span>
          <B label={t('cancel')} onClick={close} />
        </>
      ) : (
        <>
          <B icon={<ArrowUndo20Regular />} label={t('sequence.undo')} disabled={!draft.canUndo}
            onClick={() => run('undoSequence')} />
          <div className="grow" />
          <B label={t('photoprint.print')} disabled={blocked} onClick={() => run('printSequence', { margin })} />
          <B label={t('sequence.export')} primary disabled={blocked || !!draft.exportBlock}
            onClick={() => run('exportSequence')} />
          <B label={t('cancel')} onClick={close} />
        </>
      )}
    >
      <div className={s.content} onKeyDown={(e) => {
        if (!busy && draft.canUndo && e.ctrlKey && e.key.toLowerCase() === 'z' && !(e.target instanceof HTMLInputElement)) {
          e.preventDefault()
          run('undoSequence')
        }
      }}>
        <div className={s.stage}>
          <div className={s.preview}>
            <canvas ref={canvas} aria-label={t('sequence.preview')} hidden={shown < 0 || failed || !!problem} />
            {failed && <span role="alert">{t('unavailable')}</span>}
            {problem && <span role="alert" data-sequence-failure={problem[0]?.key}>{studioText(problem)}</span>}
            {!failed && !problem && shown !== revision && <progress aria-label={t('sequence.preview')} />}
          </div>
          {draft.width && draft.height && <span role="status">{draft.width} × {draft.height} px</span>}
          <p>{t('sequence.hint')}</p>
          {draft.exportBlock && <span role="alert">{studioText(draft.exportBlock)}</span>}
        </div>
        <fieldset disabled={busy} className={s.controls}>
          <legend>{t('sequence.order')}</legend>
          <ol aria-label={t('sequence.order')} aria-live="polite">
            {order.map((frame, i) => {
              const name = photos.get(frame)?.filename ?? ''
              return (
                <li key={frame} className="row">
                  <span>{i + 1}</span>
                  <span className="grow cut" data-tip={name}>{name}</span>
                  <B icon={<ChevronUp20Regular />} label={t('sequence.earlier', name)}
                    aria-description={t('sequence.position', i + 1, order.length)}
                    disabled={i === 0} onClick={() => run('earlier', { frame })} />
                  <B icon={<ChevronDown20Regular />} label={t('sequence.later', name)}
                    aria-description={t('sequence.position', i + 1, order.length)}
                    disabled={i === order.length - 1} onClick={() => run('later', { frame })} />
                </li>
              )
            })}
          </ol>
          <Pick label={t('sequence.layout')} value={settings.vertical ? 'column' : 'row'}
            options={['row', 'column']} format={(v) => t('sequence.' + v)} change={(v) => change({ vertical: v === 'column' })} />
          <Slider label={t('sequence.gap')} value={settings.gap} range={[0, sequenceBounds.gap, 1]}
            reset={sequenceDefaults.gap} change={(v, group) => change({ gap: Math.round(v) }, group)} />
          <Pick label={t('sequence.background')} value={settings.background} options={mattes}
            format={(v) => t('matte.' + v)} change={(background) => change({ background })} />
          <hr />
          <Pick label={t('export.size')} value={String(settings.longEdge ?? 0)} options={['0', ...sizes.map(String)]}
            format={(v) => v === '0' ? t('full') : t('pixels', v)} change={(v) => change({ longEdge: +v || undefined })} />
          <Pick label={t('export.format')} value={settings.format} options={formats.filter((f) => f !== 'avif')}
            format={(v) => v === 'jpeg' ? 'JPEG' : 'TIFF · ' + t('bitDepth', 16)} change={(format) => change({ format })} />
          <Pick label={t('export.colorspace')} value={settings.colorSpace} options={spaces} change={(colorSpace) => change({ colorSpace })} />
          <Slider label={t('photoprint.margin') + ' (mm)'} range={printMargin} value={margin}
            change={(v) => setMargin(Math.round(v))} />
        </fieldset>
      </div>
    </Sheet>
  )
}
