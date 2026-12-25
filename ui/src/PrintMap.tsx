import { useEffect, useRef, useState } from 'react'
import { CheckmarkCircle20Filled } from '@fluentui/react-icons'
import { B, Pick, Sheet } from './design/Controls'
import { printMapFormats, printMapSeconds } from './bridge/generated/spec'
import type { PrintMapCommand, PrintMapSettings, PrintMapState } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { studioText, t } from './i18n'
import { client, command, sheet, useUI } from './store'
import s from './PrintMap.module.css'

const run = (action: PrintMapCommand['action'], settings?: PrintMapSettings) =>
  void command({ type: 'printMap', action, settings })
function close() {
  run('close')
  sheet()
}

/** Where to dodge and burn under an enlarger, with the times. */
export function PrintMap() {
  const page = useUI((s) => s.state.printMap),
    settings = useUI((s) => s.state.printMapSettings)
  // Typing must not wait for the state to come back.
  const [typed, type] = useState<string>()
  if (!page) return null
  const edit = (values: Partial<PrintMapSettings>) => run('edit', { ...settings, ...values })
  const write = (text: string) => {
    type(text)
    const seconds = Number(text)
    if (text.trim() && seconds >= printMapSeconds[0] && seconds <= printMapSeconds[1]) edit({ seconds })
  }
  const save = () => !page.isBusy && run('save')
  return (
    <Sheet
      data-feature="printmap.show"
      title={t('printmap.show')}
      width={840}
      close={close}
      onEnter={save}
      footer={
        <>
          {page.file && (
            <span className={'row grow ' + s.done}>
              <CheckmarkCircle20Filled className="good" />
              <span className="cut" data-tip={page.file}>
                {page.file.split(/[\\/]/).pop()}
              </span>
              <B data-feature="printmap.reveal" onClick={() => run('reveal')} />
            </span>
          )}
          <B data-feature="printmap.save" primary={!page.file} disabled={page.isBusy} onClick={save} />
          <B primary={!!page.file} label={t(page.file ? 'done' : 'cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.map}>
        <Preview page={page} />
        <div className={s.side}>
          <label className="row">
            <span className="grow">{t('printmap.seconds')}</span>
            <input
              data-feature="printmap.seconds"
              type="number"
              min={printMapSeconds[0]}
              max={printMapSeconds[1]}
              step="any"
              disabled={page.isBusy}
              value={typed ?? String(settings.seconds)}
              onChange={(e) => write(e.target.value)}
              onBlur={() => type(undefined)}
            />
          </label>
          <Pick
            data-feature="printmap.format"
            value={settings.format}
            options={printMapFormats}
            format={(v) => v.toUpperCase()}
            disabled={page.isBusy}
            change={(format) => edit({ format })}
          />
          <h2 id="printmap-areas">{t('printmap.areas')}</h2>
          <ol data-feature="printmap.areas" aria-labelledby="printmap-areas">
            {page.lines.map((line, i) => (
              <li key={i}>
                <b aria-hidden>{i + 1}</b>
                <span>{studioText(line.action)}</span>
                <span className={s.time}>{studioText(line.time)}</span>
              </li>
            ))}
          </ol>
          <small>
            <strong>{t('printmap.start')}</strong>
            {t('printmap.stop')}
            {t('printmap.note')}
          </small>
        </div>
      </div>
    </Sheet>
  )
}

function Preview({ page }: { page: PrintMapState }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [state, setState] = useState<'waiting' | 'shown' | 'failed'>('waiting')
  useEffect(() => {
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        {
          assetID: page.assetID,
          renderRevision: 0,
          original: false,
          maxDimension: Math.min(1600, Math.round(600 * devicePixelRatio)),
          purpose: 'printMap',
          printMap: true,
        },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          setState('shown')
        },
        () => setState((old) => (old === 'shown' ? old : 'failed')),
      )
    }, 80)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [page.assetID, page.revision])
  return (
    <div className={s.preview} data-feature="printmap.preview">
      <canvas ref={canvas} hidden={state !== 'shown'} role="img" aria-label={t('printmap.preview')} />
      {state === 'failed' && <span>{t('unavailable')}</span>}
    </div>
  )
}
