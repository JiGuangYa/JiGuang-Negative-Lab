import { useEffect, useRef, useState } from 'react'
import { ChevronLeft20Regular, ChevronRight20Regular } from '@fluentui/react-icons'
import { B, Pick, Sheet, Slider } from './design/Controls'
import { printFits, printMargin } from './bridge/generated/spec'
import type { PhotoPrintCommand, PhotoPrintSettings } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { studioText, t } from './i18n'
import { FrameSequence } from './FrameSequence'
import { client, command, get, useUI } from './store'
import s from './PhotoPrint.module.css'

const run = (action: PhotoPrintCommand['action'], settings?: PhotoPrintSettings) => void command({ type: 'photoPrint', action, settings })

/** The selected photos on printer paper, one to a page. */
export function PhotoPrint() {
  const session = useUI((s) => s.state.photoPrint)
  const [d, change] = useState(() => get().state.photoPrintSettings),
    [turned, turn] = useState(0)
  if (!session) return null
  if (session.sequence) return <FrameSequence key={session.sequence.token} draft={session.sequence} printed={session.printed} />
  const reason = session.sequenceBlock && studioText(session.sequenceBlock)
  const page = Math.min(turned, session.count - 1),
    printing = session.printed !== undefined
  const print = () => {
    if (!printing) run('print', d)
  }
  const close = () => run('close', d)
  return (
    <Sheet
      data-feature="photoprint.show"
      title={t('photoprint.show')}
      width={760}
      close={close}
      onEnter={print}
      footer={
        printing ? (
          <>
            <progress
              className="grow"
              data-feature="photoprint.progress"
              aria-label={t('photoprint.progress', session.printed!, session.count)}
              max={session.count}
              value={session.printed}
            />
            <span className={s.count}>{t('photoprint.progress', session.printed!, session.count)}</span>
            <B data-feature="photoprint.cancel" label={t('cancel')} onClick={() => run('cancel')} />
          </>
        ) : (
          <>
            <span className={'grow ' + s.count}>{t(session.count === 1 ? 'onePage' : 'pages', session.count)}</span>
            <B data-feature="photoprint.print" primary onClick={print} />
            <B label={t('cancel')} onClick={close} />
          </>
        )
      }
    >
      <div className={s.photos}>
        <div>
          <Preview settings={d} page={page} width={session.width} height={session.height} />
          <div className={'row ' + s.pages} data-feature="photoprint.page">
            <B icon={<ChevronLeft20Regular />} label={t('previousPage')} disabled={page === 0} onClick={() => turn(page - 1)} />
            <span>{t('pageOf', page + 1, session.count)}</span>
            <B
              icon={<ChevronRight20Regular />}
              label={t('nextPage')}
              disabled={page === session.count - 1}
              onClick={() => turn(page + 1)}
            />
          </div>
        </div>
        <fieldset className={s.controls} disabled={printing}>
          <B data-feature="sequence.compose" disabled={!!reason} title={reason} onClick={() => run('compose')} />
          {reason && <p>{reason}</p>}
          <Pick
            data-feature="photoprint.fit"
            value={d.fit}
            options={printFits}
            format={(v) => t('photoprint.fit.' + v)}
            change={(fit) => change({ ...d, fit })}
          />
          {d.fit === 'fill' && <p>{t('photoprint.fillHint')}</p>}
          <Slider
            data-feature="photoprint.margin"
            label={t('photoprint.margin') + ' (mm)'}
            value={d.margin}
            range={printMargin}
            reset={5}
            change={(margin) => change({ ...d, margin: Math.round(margin) })}
          />
          <span className="row">
            <span className="grow">{t('photoprint.paper')}</span>
            {session.paper}
          </span>
          {(session.offline.length > 0 || session.undeveloped.length > 0) && (
            <div className={s.left} data-feature="photoprint.left">
              {session.offline.length > 0 && <span>{t('photoprint.offline', session.offline.join(', '))}</span>}
              {session.undeveloped.length > 0 && <span>{t('photoprint.undeveloped', session.undeveloped.join(', '))}</span>}
            </div>
          )}
          <hr />
          <p>{t('photoprint.hint')}</p>
          <p>{t('photoprint.colour')}</p>
        </fieldset>
      </div>
    </Sheet>
  )
}

function Preview({ settings, page, width, height }: { settings: PhotoPrintSettings; page: number; width: number; height: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [failed, setFailed] = useState(false)
  const first = useUI((s) => s.state.selectedAssetID)
  useEffect(() => {
    if (!first) return
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        {
          assetID: first,
          renderRevision: 0,
          original: false,
          maxDimension: Math.min(1600, Math.round(380 * devicePixelRatio)),
          purpose: 'photoPrint',
          photoPrint: settings,
          page,
        },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          setFailed(false)
        },
        () => setFailed(true),
      )
    }, 40)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [first, settings, page])
  return (
    <div className={s.preview} data-feature="photoprint.preview">
      <canvas ref={canvas} hidden={failed} style={{ aspectRatio: width / height }} aria-label={t('photoprint.preview')} />
      {failed && <span>{t('unavailable')}</span>}
    </div>
  )
}
