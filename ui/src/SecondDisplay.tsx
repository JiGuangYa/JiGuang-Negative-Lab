import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Dismiss20Regular, Heart20Filled, LockClosed20Filled, LockOpen20Regular } from '@fluentui/react-icons'
import { client, command, useAsset, useUI, type UI } from './store'
import { execute } from './commands'
import { inputs, reference, referenceFirst, title } from './comparison'
import { t } from './i18n'
import { upload } from './bridge/client'
import { B, Dot } from './design/Controls'
import { Stars } from './Lightbox'
import { quality, secondDisplayContents } from './bridge/generated/spec'
import s from './SecondDisplay.module.css'

export const secondWindow = 'jnl-second-display'
const close = () => void command({ type: 'secondDisplay', action: 'close' })

/** The photo on another display. The host puts the window there and fills the
 * screen with it. What it shows is drawn from here, so it has the same state. */
export function SecondDisplay() {
  const open = useUI((x) => x.state.secondDisplay.isOpen)
  return open ? <Window /> : null
}

function Window() {
  const [root, set] = useState<HTMLElement>()
  useEffect(() => {
    const view = window.open('', secondWindow, 'popup,width=1280,height=800')
    if (!view) return close()
    let page: Document | undefined
    const dress = () => {
      const from = document.documentElement,
        to = page!.documentElement
      to.lang = from.lang
      to.style.cssText = from.style.cssText
      Object.assign(to.dataset, from.dataset)
    }
    // The host may load its empty page only after the window is there.
    const look = () => {
      if (view.closed) return close()
      if (view.document === page || !view.document.body) return
      page = view.document
      page.title = t('menu.secondDisplay')
      const style = page.createElement('style')
      style.textContent = [...document.styleSheets].flatMap((x) => [...x.cssRules]).map((x) => x.cssText).join('\n')
      page.head.append(style)
      page.body.style.margin = '0'
      dress()
      page.addEventListener('keydown', key)
      page.addEventListener('keyup', key)
      page.addEventListener('contextmenu', (e) => e.preventDefault())
      set(page.body)
    }
    // The keys of the workspace work here, too.
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Escape') return e.type === 'keydown' && close()
      if (['Tab', 'Enter'].includes(e.key) || (e.key === ' ' && page!.activeElement !== page!.body)) return
      const { code, ctrlKey, altKey, shiftKey, metaKey, repeat } = e
      const copy = new KeyboardEvent(e.type, {
        key: e.key, code, ctrlKey, altKey, shiftKey, metaKey, repeat, bubbles: true, cancelable: true,
      })
      if (!document.body.dispatchEvent(copy)) e.preventDefault()
    }
    look()
    const timer = setInterval(look, 200)
    const theme = new MutationObserver(() => page && !view.closed && dress())
    theme.observe(document.documentElement, { attributes: true })
    const leave = () => view.close()
    window.addEventListener('pagehide', leave)
    return () => {
      clearInterval(timer)
      theme.disconnect()
      window.removeEventListener('pagehide', leave)
      view.close()
    }
  }, [])
  return root ? createPortal(<Stage page={root.ownerDocument} />, root) : null
}

const comparisonOf = (x: UI) => x.state.secondDisplay.content === 'comparison' && x.state.secondDisplay.photos.length > 0
/** What the workspace compares, otherwise before and after. */
const compared = (x: UI) => !!x.comparison && !x.state.secondDisplay.isLocked && x.state.selectedSection !== 'trash'
const sides = (x: UI) => {
  if (!comparisonOf(x)) return ''
  const other = compared(x) ? reference(x) : 'original'
  return (compared(x) && !referenceFirst(x) ? ['current', other] : [other, 'current']).join(' ')
}

function Stage({ page }: { page: Document }) {
  const { photos, content, isLocked, details } = useUI((x) => x.state.secondDisplay),
    backdrop = useUI((x) => x.state.lightboxSettings.backdrop),
    pair = useUI(sides)
  const [idle, rest] = useState(false)
  const root = useRef<HTMLDivElement>(null)
  useEffect(() => {
    let timer = 0
    const wake = () => {
      rest(false)
      clearTimeout(timer)
      timer = window.setTimeout(() => {
        if (!root.current?.querySelector('[role=toolbar]:is(:hover, :focus-within)')) rest(true)
      }, 2500)
    }
    wake()
    const events = ['pointermove', 'focusin'] as const
    events.forEach((name) => page.addEventListener(name, wake))
    return () => {
      clearTimeout(timer)
      events.forEach((name) => page.removeEventListener(name, wake))
    }
  }, [page])
  const columns = photos.length < 2 ? 1 : photos.length <= 4 ? 2 : 3
  return (
    <main ref={root} className={'dark ' + s.root} data-idle={idle} data-backdrop={content === 'lightbox' ? backdrop : 'black'}
      aria-label={t('secondDisplay.photo')}>
      {!photos.length ? (
        <p className={s.empty}>{t('secondDisplay.empty')}</p>
      ) : pair ? (
        <div className={s.grid} style={{ gridTemplateColumns: 'repeat(2, minmax(0, 1fr))' }}>
          {pair.split(' ').map((side, slot) => <Side key={slot} id={photos[0]} side={side} slot={slot} />)}
        </div>
      ) : (
        <div className={s.grid} data-several={photos.length > 1} style={{ gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))` }}>
          {photos.map((id, slot) => (
            <figure key={slot}>
              <Picture id={id} slot={slot} edge={photos.length > 1 ? 1600 : undefined} />
              {content === 'lightbox' && <Facts id={id} details={details} />}
            </figure>
          ))}
        </div>
      )}
      <div className={'floating ' + s.bar} role="toolbar" aria-label={t('secondDisplay.content')}>
        {secondDisplayContents.map((name) => (
          <B key={name} className="ghost" label={t('command.secondDisplayContent.' + name)} active={content === name} aria-pressed={content === name}
            onClick={() => command({ type: 'secondDisplay', action: 'content', content: name as typeof content })} />
        ))}
        <i />
        <B className="ghost" label={t(isLocked ? 'secondDisplay.locked' : 'command.secondDisplayLock')} active={isLocked} aria-pressed={isLocked}
          onClick={() => execute('second-display.lock')}>
          {isLocked ? <LockClosed20Filled /> : <LockOpen20Regular />}
          {t(isLocked ? 'secondDisplay.locked' : 'command.secondDisplayLock')}
        </B>
        <B className="icon ghost" label={t('command.secondDisplayClose')} icon={<Dismiss20Regular />} onClick={close} />
      </div>
    </main>
  )
}

function Side({ id, side, slot }: { id: string; side: string; slot: number }) {
  const a = useAsset(id)
  const name = useUI((x) => side !== 'current' ? (side === 'original' ? t('compare.original') : title(x, side))
    : sides(x).includes('photo:') ? a?.filename ?? '' : t('compare.current'))
  return (
    <figure>
      <Picture id={id} side={side} slot={slot} />
      <figcaption>{name}</figcaption>
    </figure>
  )
}

function Facts({ id, details }: { id: string; details?: string[] }) {
  const a = useAsset(id)
  if (!a) return null
  return (
    <figcaption>
      <strong>{a.filename}</strong>
      {a.rating > 0 && <Stars n={a.rating} />}
      {a.colorLabel > 0 && <Dot n={a.colorLabel} />}
      {a.isFavorite && <Heart20Filled className="danger" />}
      {!!details?.length && <span className="cut">{details.join('  ·  ')}</span>}
    </figcaption>
  )
}

/** The last picture stays until the next one is there. */
function Picture({ id, slot, side = 'current', edge }: { id: string; slot: number; side?: string; edge?: number }) {
  const a = useAsset(id),
    canvas = useRef<HTMLCanvasElement>(null),
    shown = useRef('')
  const revision = useUI((x) => x.state.renderRevisions[id]),
    maxDimension = useUI((x) => edge ?? quality[x.state.preferences.previewQuality]),
    offline = useUI((x) => x.state.missingOriginals.includes(id)),
    against = useUI((x) => (compared(x) && side !== 'current' ? inputs(x) : ''))
  const [failed, fail] = useState(false)
  useLayoutEffect(() => {
    if (offline) return
    const input = { assetID: id, renderRevision: revision, original: false, reference: side }
    let sharp = false
    const draw = (...[header, buffer]: Parameters<Parameters<typeof client.preview>[1]>) => {
      if (!canvas.current) return
      upload(canvas.current, header, buffer)
      shown.current = id + side
      fail(false)
    }
    const cancel = client.preview({ ...input, purpose: 'second' + slot, maxDimension }, (header, buffer) => {
      sharp = true
      draw(header, buffer)
    }, () => fail(true))
    let cancelDraft: (() => void) | undefined
    const draft = setTimeout(() => {
      if (sharp || side !== 'current' || shown.current === id + side) return
      cancelDraft = client.preview({ ...input, purpose: 'secondDraft' + slot, draft: true, maxDimension: 320 },
        (header, buffer) => sharp || draw(header, buffer), () => {})
    }, 120)
    return () => {
      clearTimeout(draft)
      cancel()
      cancelDraft?.()
    }
  }, [id, side, slot, revision, maxDimension, offline, against])
  if (offline || (failed && shown.current !== id + side)) return <p className={s.empty} role="alert">{t(offline ? 'preview.offline' : 'unavailable')}</p>
  return <canvas ref={canvas} width={1} height={1} role="img" aria-label={a?.filename} data-second={id + ':' + side} />
}
