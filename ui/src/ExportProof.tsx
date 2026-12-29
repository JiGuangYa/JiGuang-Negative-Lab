import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { B, Slider } from './design/Controls'
import { upload } from './bridge/client'
import type { ExportRecipe, ExportProofEstimate, FilmAsset } from './bridge/generated/studio'
import { client, useUI } from './store'
import { locale, t } from './i18n'
import s from './ExportProof.module.css'

const text = (id: string, ...args: (string | number)[]) => t(id === 'title' ? 'export.proof' : 'export.proof.' + id, ...args)
const number = (n: number) => n.toLocaleString(locale)

function Estimate({ value }: { value?: ExportProofEstimate }) {
  if (!value) return <small>{text('unknown')}</small>
  const { files, missing, skipped, rough, sampleSkipped, kilobytes } = value
  const known = files - missing
  return (
    <div className={s.lines}>
      <strong>
        {files > 0 && !known ? text('unknown') : text(known === 1 ? 'one' : 'estimate', number(kilobytes), number(known))}
      </strong>
      {missing > 0 && <small className="warn">{text('partial', missing)}</small>}
      {rough > 0 && <small>{text('rough', rough)}</small>}
      {skipped > 0 && <small>{text('skips', skipped)} {sampleSkipped && text('skipSample')}</small>}
      {known > 1 && <small className="dim">{text('basis')}</small>}
    </div>
  )
}

/** The webview never scales the workspace preview into a JPEG sample. Studio
 * sends a new tile only after both the file and its crop have been decoded. */
export function ExportProof({ recipe, asset }: { recipe: ExportRecipe; asset: FilmAsset }) {
  const [open, setOpen] = useState(false)
  const [x, setX] = useState(50), [y, setY] = useState(50)
  const [drawn, setDrawn] = useState<string>(), [failed, setFailed] = useState<string>()
  const [scale, setScale] = useState(window.devicePixelRatio)
  const canvas = useRef<HTMLCanvasElement>(null)
  const last = useRef<string>(undefined)
  const { exportProof, exportProofBlock: block, exportProofEstimate, renderRevisions, enabledCommands } = useUI((s) => s.state)
  const assetID = asset.id, renderRevision = renderRevisions[assetID]
  // Even A -> B -> A gets a fresh token. Old binary replies and snapshots
  // cannot pair the final draft's labels with the first draft's pixels.
  const token = useMemo(() => open && !block ? crypto.randomUUID().toUpperCase() : undefined,
    [open, block, recipe, x, y, assetID, renderRevision])
  const current = token && exportProof?.token === token ? exportProof : undefined
  const info = current?.info, crop = info?.crop
  const issue = block ?? (token && failed === token ? 'failed' : current?.failure)
  const ready = !!info && drawn === token && !issue
  useLayoutEffect(() => {
    const resize = () => setScale(window.devicePixelRatio)
    const density = window.matchMedia('(resolution: ' + scale + 'dppx)')
    window.addEventListener('resize', resize)
    density.addEventListener('change', resize)
    return () => {
      window.removeEventListener('resize', resize)
      density.removeEventListener('change', resize)
    }
  }, [scale])
  useLayoutEffect(() => () => {
    if (last.current) void client.invoke('studio.command', { type: 'exportProof', token: last.current }).catch(() => {})
  }, [])
  useLayoutEffect(() => {
    const previous = last.current
    last.current = token
    if (!token) {
      if (previous) void client.invoke('studio.command', { type: 'exportProof', token: previous }).catch(() => {})
      return
    }
    void client.invoke('studio.command', { type: 'exportProof', token, assetID, renderRevision, recipe, x: x / 100, y: y / 100 })
      .catch(() => { if (last.current === token) setFailed(token) })
  }, [token])
  useLayoutEffect(() => {
    if (!token || !crop) return
    return client.preview(
      { purpose: 'exportProof', proofToken: token, assetID, renderRevision, maxDimension: Math.max(crop.width, crop.height), original: false },
      (header, bytes) => {
        if (token !== last.current || !canvas.current) return
        if (header.width !== crop.width || header.height !== crop.height) {
          setFailed(token)
          return
        }
        upload(canvas.current, header, bytes)
        setDrawn(token)
      },
      () => setFailed(token),
    )
  }, [token, !!crop])
  const position = crop && text('area', crop.left, crop.top, crop.width, crop.height)
  return (
    <section
      data-feature="export.proof"
      className={s.proof}
      aria-label={text('title')}
      onKeyDown={(e) => {
        // Committing a position must not invoke the sheet's default export.
        if (e.key === 'Enter') e.stopPropagation()
      }}
    >
      <div className="wrap">
        <B label={text(open ? 'stop' : 'title')} aria-expanded={open} disabled={!open && !!block}
          title={block ? text(block) : text('hint')} onClick={() => setOpen(!open)} />
        <span className={s.name}>{asset.filename}</span>
      </div>
      {issue && <small role="status" className="warn">{text(issue)}</small>}
      {open && !issue && (
        <>
          {!enabledCommands && <small className="warn">{text('mock')}</small>}
          <div className={s.stage} aria-busy={!ready}>
            {!ready && <span role="status">{text('working')}</span>}
            {crop && <canvas ref={canvas} role="img" hidden={!ready}
              style={{ width: crop.width / scale, height: crop.height / scale }}
              aria-label={[text('title'), asset.filename, position].join(' · ')} />}
          </div>
          <div className={s.lines} aria-live="polite">
            {ready && info && crop && (
              <>
                <strong>{text('sample', crop.fullWidth, crop.fullHeight, t(info.grayscale ? 'export.gray' : info.colorSpace), number(info.bytes))}</strong>
                <small>{position}</small>
              </>
            )}
          </div>
          <Slider label={text('x')} value={x} range={[0, 100, 0.1]} reset={50} change={setX} />
          <Slider label={text('y')} value={y} range={[0, 100, 0.1]} reset={50} change={setY} />
          {ready && <Estimate value={exportProofEstimate} />}
        </>
      )}
    </section>
  )
}
