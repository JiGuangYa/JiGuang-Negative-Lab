import { useEffect, useRef } from 'react'
import { Delete20Regular } from '@fluentui/react-icons'
import { maskKinds, maskPartLimit } from './bridge/generated/spec'
import type { FilmAsset, MaskComponent, NormalizedPoint, RadialLocalAdjustment } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { client, get, revise, ui, useUI } from './store'
import { B, Check, Pick, Slider } from './design/Controls'
import { t } from './i18n'

export const parts = (entry: RadialLocalAdjustment): MaskComponent[] =>
  entry.components?.length ? entry.components : [{
    kind: 'radial', subtract: false, shape: entry.mask, end: { x: 0.5, y: 0.2 },
    sample: { red: 0.5, green: 0.5, blue: 0.5 }, tolerance: 0.25,
  }]

export function editPart(id: string, index: number, change: Partial<MaskComponent>, group?: string) {
  revise('localAdjustments', (all) => all?.map((entry) => {
    if (entry.id !== id) return entry
    const components = parts(entry).map((part, i) => i === index ? { ...part, ...change } : part)
    return !entry.components && components[0].kind === 'radial'
      ? { ...entry, mask: components[0].shape } : { ...entry, components }
  }), group)
}

export function MaskControls({ entry }: { entry: RadialLocalAdjustment }) {
  const all = parts(entry)
  const index = useUI((s) => Math.min(s.maskPart ?? 0, all.length - 1))
  const active = useUI((s) => s.tool === 'radialMask' && !!s.maskOverlay)
  const part = all[index]
  function update(patch: Partial<RadialLocalAdjustment>, group?: string) {
    revise('localAdjustments', (items) => items?.map((m) => m.id === entry.id ? { ...m, ...patch } : m), group)
  }
  const select = (maskPart: number) => ui({ tool: 'radialMask', mask: entry.id, maskPart })
  const add = (subtract: boolean) => {
    const shape = { ...entry.mask, radiusX: 0.12, radiusY: 0.16 }
    update({ components: [...all, { ...parts({ ...entry, components: undefined })[0], shape, subtract }] })
    select(all.length)
  }
  return (
    <>
      <div className="row">
        <Check data-feature="inspector.local.overlay" value={active} change={(maskOverlay) => {
          select(index)
          ui({ maskOverlay })
        }} />
        <Check label={t('mask.invert')} value={!!entry.inverted} change={(inverted) => update({ inverted })} />
      </div>
      <Slider label={t('mask.amount')} value={entry.amount ?? 1} reset={1} change={(amount, g) => update({ amount }, g)} />
      <div className="row">
        <B label={t('mask.add')} disabled={all.length >= maskPartLimit} onClick={() => add(false)} />
        <B label={t('mask.subtract')} disabled={all.length >= maskPartLimit} onClick={() => add(true)} />
        <B label={t('mask.remove')} icon={<Delete20Regular />} disabled={all.length === 1} onClick={() => {
          const components = all.filter((_, i) => i !== index)
          components[0] = { ...components[0], subtract: false }
          update({ components })
          select(Math.min(index, components.length - 1))
        }} />
      </div>
      <Pick data-feature="inspector.local.components" value={String(index)} options={all.map((_, i) => String(i))}
        format={(k) => (all[+k].subtract ? '− ' : '+ ') + (+k + 1) + ' · ' + t('mask.' + all[+k].kind)}
        change={(k) => select(+k)} />
      <Pick label={t('mask.kind')} options={maskKinds} value={part.kind} format={(k) => t('mask.' + k)}
        change={(kind) => { select(index); editPart(entry.id, index, { kind }) }} />
      {(part.kind === 'color' || part.kind === 'luminance') && (
        <>
          <div className="row">
            <span data-sample="" style={{ width: 14, height: 14, borderRadius: 7, background: 'rgb(' +
              [part.sample.red, part.sample.green, part.sample.blue].map((v) => v * 255).join(' ') + ')' }} />
            <small>{t('mask.pick')}</small>
          </div>
          <Slider label={t('mask.range')} value={part.tolerance} range={[0.01, 1, 0.01]} reset={0.25}
            change={(tolerance, g) => editPart(entry.id, index, { tolerance }, g)} />
        </>
      )}
    </>
  )
}

export function MaskTint({ a }: { a: FilmAsset }) {
  const ref = useRef<HTMLCanvasElement>(null)
  const id = useUI((s) => s.mask)
  const maskID = a.adjustments.localAdjustments?.find((m) => m.id === id)?.id ?? a.adjustments.localAdjustments?.[0]?.id
  const renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  useEffect(() => {
    if (!maskID) return
    return client.preview({ assetID: a.id, maskID, renderRevision, purpose: 'maskCoverage', original: false, maxDimension: 512 },
      (header, buffer) => {
        const canvas = ref.current!
        upload(canvas, header, buffer)
        const ctx = canvas.getContext('2d')!
        const image = ctx.getImageData(0, 0, canvas.width, canvas.height)
        for (let i = 0; i < image.data.length; i += 4) {
          image.data[i + 3] = image.data[i] * 0.55
          image.data[i] = 255
          image.data[i + 1] = image.data[i + 2] = 0
        }
        ctx.putImageData(image, 0, 0)
      })
  }, [a.id, maskID, renderRevision])
  return <canvas ref={ref} data-mask-tint="" style={{ pointerEvents: 'none' }} />
}

export function sampleMask(a: FilmAsset, id: string, index: number, p: NormalizedPoint) {
  const renderRevision = get().state.renderRevisions[a.id]
  client.preview({ assetID: a.id, maskID: id, renderRevision, purpose: 'maskSource', original: false, maxDimension: 512 },
    (header, buffer) => {
      const s = get()
      if (s.tool !== 'radialMask' || s.state.selectedAssetID !== a.id || s.mask !== id ||
          s.state.renderRevisions[a.id] !== renderRevision || (s.maskPart ?? 0) !== index) return
      const canvas = document.createElement('canvas')
      upload(canvas, header, buffer)
      const rgb = canvas.getContext('2d')!.getImageData(Math.min(canvas.width - 1, p.x * canvas.width),
        Math.min(canvas.height - 1, p.y * canvas.height), 1, 1).data
      editPart(id, index, { sample: { red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255 } })
    })
}
