import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { Checkmark16Regular, ChevronDown16Regular } from '@fluentui/react-icons'
import { client, command, current, get, ui, useUI } from './store'
import { presetText, t } from './i18n'
import { B, below, Menu, type Position } from './design/Controls'
import { upload } from './bridge/client'
import { CastLayer } from './CastBadge'
import { quality } from './bridge/generated/spec'
import type { DevelopmentPreset, FilmAsset } from './bridge/generated/studio'
import s from './PresetPicker.module.css'

/** A pointer on its way through the list starts nothing. */
const rest = 90
const look = (id?: string) => {
  const { presetPreview, state } = get()
  if (presetPreview?.applied) return
  const next = state.preferences.presetPreview === false ? undefined : id
  if (presetPreview?.id !== next) ui({ presetPreview: next ? { id: next } : undefined })
}

/** The presets with a small picture of the photo in front. The pointer or the
 * arrow keys show one on the photo; a click or Enter uses it. */
export function PresetPicker() {
  const presets = useUI((s) => s.state.developmentPresets),
    active = useUI((s) => s.state.activeDevelopmentPresetID),
    a = useUI(current),
    [point, open] = useState<Position>(),
    list = useRef<HTMLDivElement>(null),
    walking = useRef(false)
  const chosen = presets.find((p) => p.id === active)
  const close = () => {
    look()
    open(undefined)
  }
  useEffect(() => () => look(), [])
  useEffect(() => {
    look()
    open(undefined)
  }, [a?.id])
  useLayoutEffect(() => {
    if (point) list.current?.querySelector<HTMLElement>('[aria-pressed=true]')?.focus()
  }, [point])
  const groups = [
    ['preset.builtIn', presets.filter((p) => p.isBuiltIn)],
    ['preset.custom', presets.filter((p) => !p.isBuiltIn)],
  ] as const
  return (
    <>
      <B
        data-feature="preset.choose"
        className={s.open}
        label={t('preset.choose') + (chosen ? ': ' + presetText(chosen) : '')}
        aria-haspopup="true"
        aria-expanded={!!point}
        onClick={(e) => (point ? close() : open(below(e.currentTarget)))}
      >
        <span className="cut grow">{chosen ? presetText(chosen) : t('choose')}</span>
        <ChevronDown16Regular />
      </B>
      {point && a && (
        <Menu point={point} close={close} label={t('preset.preview')} data-feature="preset.preview">
          <div
            ref={list}
            className={s.list}
            onPointerLeave={() => look()}
            onKeyDown={() => {
              walking.current = true
              // The menu moves the focus while this key is handled.
              setTimeout(() => (walking.current = false))
            }}
          >
            {groups.map(([title, items]) => (
              <div key={title} role="group" aria-label={t(title)}>
                <small className={s.heading}>{t(title)}</small>
                {!items.length && <small className={s.none}>{t('preset.none')}</small>}
                {items.map((p) => (
                  <button
                    key={p.id}
                    type="button"
                    data-preset={p.id}
                    aria-pressed={p.id === active}
                    onFocus={() => walking.current && look(p.id)}
                    // A list that scrolls under a resting pointer is not a choice.
                    onPointerMove={(e) => {
                      if (e.pointerType !== 'mouse' || (!e.movementX && !e.movementY)) return
                      if (document.activeElement !== e.currentTarget) e.currentTarget.focus({ preventScroll: true })
                      look(p.id)
                    }}
                    onClick={() => {
                      const { presetPreview, presetShown } = get()
                      // Without a picture there is nothing to keep.
                      ui({ presetPreview: presetPreview?.id === p.id && presetShown === p.id ? { id: p.id, applied: true } : undefined })
                      void command({ type: 'preset', action: 'apply', id: p.id })
                    }}
                  >
                    <Small a={a} preset={p} />
                    <span className={s.text}>
                      <span className="cut">{presetText(p)}</span>
                      <small className="cut">{presetText(p, true)}</small>
                    </span>
                    {p.id === active && <Checkmark16Regular />}
                  </button>
                ))}
              </div>
            ))}
          </div>
        </Menu>
      )}
    </>
  )
}
function Small({ a, preset }: { a: FilmAsset; preset: DevelopmentPreset }) {
  const canvas = useRef<HTMLCanvasElement>(null),
    [near, come] = useState(false),
    renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  // A long list draws only what is in view.
  useEffect(() => {
    const seen = new IntersectionObserver((all) => all.some((e) => e.isIntersecting) && come(true))
    seen.observe(canvas.current!)
    return () => seen.disconnect()
  }, [])
  useEffect(() => {
    if (!near) return
    return client.preview(
      { assetID: a.id, renderRevision, original: false, purpose: 'presetThumb' + preset.id, maxDimension: 160, reference: 'preset:' + preset.id },
      (header, buffer) => {
        if (!canvas.current) return
        upload(canvas.current, header, buffer)
        canvas.current.dataset.ready = 'true'
      },
      () => undefined,
    )
  }, [near, a.id, renderRevision, preset.id, preset.updatedAt])
  return <canvas ref={canvas} className={s.small} aria-hidden />
}

/** The preset that is looked at, over the photo it would change. */
export function PresetOverlay({ a }: { a: FilmAsset }) {
  const canvas = useRef<HTMLCanvasElement>(null),
    preview = useUI((s) => s.presetPreview),
    shown = useUI((s) => s.presetShown),
    q = useUI((s) => s.state.preferences.previewQuality),
    renderRevision = useUI((s) => s.state.renderRevisions[a.id]),
    id = preview?.id,
    applied = !!preview?.applied
  const [version, uploaded] = useState(0)
  useEffect(() => () => ui({ presetShown: undefined }), [])
  useEffect(() => {
    if (!id) return ui({ presetShown: undefined })
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      // A preset that changes nothing draws nothing either.
      if (applied) return ui({ presetPreview: undefined })
      cancel = client.preview(
        { assetID: a.id, renderRevision: get().state.renderRevisions[a.id], original: false, purpose: 'preset', maxDimension: quality[q], reference: 'preset:' + id },
        (header, buffer) => {
          if (!canvas.current) return
          upload(canvas.current, header, buffer)
          uploaded((n) => n + 1)
          ui({ presetShown: id })
        },
        () => ui({ presetShown: undefined }),
      )
    }, applied ? 2000 : rest)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [id, applied, a.id, q, applied ? 0 : renderRevision])
  return (
    <>
      <canvas ref={canvas} className={s.overlay} hidden={!id || !shown} data-preset-shown={id && shown} />
      <CastLayer source={canvas} version={id && shown && version} className={s.overlay} />
    </>
  )
}
export function PresetName() {
  const preset = useUI((s) => s.presetPreview && s.state.developmentPresets.find((p) => p.id === s.presetShown))
  return preset ? <span className="floating" data-feature="preset.preview">{t('preset.previewing')} · {presetText(preset)}</span> : null
}
