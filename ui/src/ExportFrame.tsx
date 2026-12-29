import { useEffect, useRef, useState } from 'react'
import { B, Check, Pick, Slider } from './design/Controls'
import { captions, mattes, ranges, shapes, sheet } from './bridge/generated/spec'
import type { ExportFrame, FilmAsset, FilmRoll, FrameCaptionField } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { t } from './i18n'
import { client, useUI } from './store'
import s from './ExportFrame.module.css'

const value: Record<FrameCaptionField, (a: FilmAsset, r?: FilmRoll) => unknown> = {
  stock: (_, r) => r?.filmStock,
  camera: (_, r) => r?.filmCamera,
  lens: (a, r) => a.record?.lens ?? r?.filmLens,
  exposure: ({ record }) => record?.aperture ?? record?.shutter,
  date: ({ record }) => record?.exposedAt,
  number: () => true,
}

/** Gallery margin of the export recipe, next to a small copy of the finished file. */
export function FrameSettings({
  disabledReason,
  frame,
  change,
  photos,
}: {
  disabledReason?: string
  frame?: ExportFrame
  change: (frame?: ExportFrame) => void
  photos: { a: FilmAsset; r?: FilmRoll }[]
}) {
  // Switching the margin off keeps its settings while the sheet is open.
  const last = useRef(frame ?? sheet)
  const update = (values: Partial<ExportFrame>) => {
    last.current = { ...last.current, ...values }
    change(last.current)
  }
  const missing = frame?.caption.filter((k) => photos.some(({ a, r }) => !value[k](a, r))) ?? []
  return (
    <>
      <Check data-feature="export.frame" disabled={!!disabledReason} title={disabledReason} value={!!frame} change={(on) => change(on ? last.current : undefined)} />
      {frame && (
        <div className={s.frame}>
          {photos[0] && <Preview a={photos[0].a} frame={frame} />}
          <div className={s.controls}>
            <Pick
              data-feature="export.frame.shape"
              value={frame.shape}
              options={shapes}
              format={(v) => t('frameShape.' + v)}
              change={(shape) => update({ shape })}
            />
            <div className="row" role="radiogroup" aria-label={t('export.frame.matte')} data-feature="export.frame.matte">
              <span className="grow">{t('export.frame.matte')}</span>
              {mattes.map((matte) => (
                <B
                  key={matte}
                  role="radio"
                  aria-checked={frame.matte === matte}
                  className={s.swatch}
                  data-matte={matte}
                  title={t('matte.' + matte)}
                  onClick={() => update({ matte })}
                />
              ))}
            </div>
            <Slider
              data-feature="export.frame.margin"
              value={frame.margin}
              range={ranges.margin}
              reset={sheet.margin}
              change={(margin) => update({ margin })}
            />
            <div className={s.captions} data-feature="export.frame.caption">
              {captions.map((k) => (
                <Check
                  box
                  key={k}
                  data-feature={'frameCaption.' + k}
                  value={frame.caption.includes(k)}
                  change={(on) => update({ caption: captions.filter((c) => (c === k ? on : frame.caption.includes(c))) })}
                />
              ))}
            </div>
            {!!missing.length && (
              <p>{t('frameMissing', missing.map((k) => t('frameCaption.' + k)).join(t('listSeparator')))}</p>
            )}
          </div>
        </div>
      )}
    </>
  )
}

function Preview({ a, frame }: { a: FilmAsset; frame: ExportFrame }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [failed, setFailed] = useState(false)
  const renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  useEffect(() => {
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        { assetID: a.id, renderRevision, original: false, maxDimension: 640, purpose: 'exportFrame', frame },
        (h, b) => {
          upload(canvas.current!, h, b)
          setFailed(false)
        },
        () => setFailed(true),
      )
    }, 60)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [a.id, renderRevision, frame])
  return (
    <div className={s.preview} data-feature="export.frame.preview">
      <canvas ref={canvas} hidden={failed} aria-label={t('export.frame.preview')} />
      {failed && <span>{t('unavailable')}</span>}
    </div>
  )
}
