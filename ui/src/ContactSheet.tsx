import { useEffect, useRef, useState } from 'react'
import { GuideLink } from './Guide'
import { CheckmarkCircle20Filled, ChevronLeft20Regular, ChevronRight20Regular } from '@fluentui/react-icons'
import { B, Check, Pick, Sheet } from './design/Controls'
import {
  contactFormats,
  contactGrid,
  contactLayouts,
  contactPage,
  contactPapers,
  contactResolutions,
  contactSizes,
  contactTexts,
} from './bridge/generated/spec'
import type { ContactSheetRecipe } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { studioText, t } from './i18n'
import { client, command, get, sheet, useUI } from './store'
import s from './ContactSheet.module.css'

/** Prints the selection or the whole roll on darkroom paper. */
export function ContactSheet() {
  const session = useUI((s) => s.state.contactSheet)
  const [d, change] = useState(() => get().state.contactSheetRecipe),
    [turned, turn] = useState(0)
  const update = (values: Partial<ContactSheetRecipe>) => change({ ...d, ...values })
  // Remember the settings without a sheet having been printed.
  const latest = useRef(d)
  latest.current = d
  const close = () => {
    void command({ type: 'contactSheet', action: 'close', recipe: latest.current })
    sheet()
  }
  if (!session) return null
  const [columns, rows] = contactGrid[d.layout],
    pages = Math.max(1, Math.ceil(session.count / (columns * rows))),
    page = Math.min(turned, pages - 1),
    printing = session.printed !== undefined,
    file = session.files[0]
  const print = () => {
    if (!printing) void command({ type: 'contactSheet', action: 'print', recipe: d })
  }
  const send = () => void command({ type: 'contactSheet', action: 'send', recipe: d })
  const done = !!file || !!session.sent
  return (
    <Sheet
      data-feature="print.sheet"
      extra={<GuideLink topic="contact-sheet" />}
      title={t('print.sheet')}
      width={840}
      close={close}
      onEnter={print}
      footer={
        printing ? (
          <>
            <progress
              className="grow"
              data-feature="print.progress"
              aria-label={t('print.progress')}
              max={session.count}
              value={session.printed}
            />
            <span className={s.count}>
              {session.printed} / {session.count}
            </span>
            <B data-feature="print.cancel" onClick={() => command({ type: 'contactSheet', action: 'cancel' })}>
              {t('cancel')}
            </B>
          </>
        ) : (
          <>
            {file && (
              <span className={'row grow ' + s.saved}>
                <CheckmarkCircle20Filled className="good" />
                <span className="cut" data-tip={file}>
                  {file.split(/[\\/]/).pop()}
                </span>
                <B
                  data-feature="print.reveal"
                  onClick={() => command({ type: 'contactSheet', action: 'reveal' })}
                />
              </span>
            )}
            {session.sent && (
              <span className={'row grow ' + s.saved} data-feature="print.sent">
                <CheckmarkCircle20Filled className="good" />
                <span>{studioText(session.sent)}</span>
              </span>
            )}
            <B data-feature="print.send" onClick={send} />
            <B data-feature="print.save" primary={!done} onClick={print} />
            <B primary={done} label={t(done ? 'done' : 'cancel')} onClick={close} />
          </>
        )
      }
    >
      <div className={s.contact}>
        <div className={s.stage}>
          <Preview recipe={d} page={page} />
          <div className={'row ' + s.pages} data-feature="print.page">
            <B
              icon={<ChevronLeft20Regular />}
              label={t('previousPage')}
              disabled={page === 0}
              onClick={() => turn(page - 1)}
            />
            <span>{t('pageOf', page + 1, pages)}</span>
            <B
              icon={<ChevronRight20Regular />}
              label={t('nextPage')}
              disabled={page === pages - 1}
              onClick={() => turn(page + 1)}
            />
          </div>
        </div>
        <fieldset className={s.controls} disabled={printing}>
          <Pick
            data-feature="print.layout"
            value={d.layout}
            options={contactLayouts}
            format={(v) => t('contactLayout.' + v)}
            change={(layout) => update({ layout })}
          />
          <Pick
            data-feature="print.size"
            value={d.size}
            options={contactSizes}
            format={(v) => t('contactSize.' + v)}
            change={(size) => update({ size })}
          />
          <div className="row" role="radiogroup" aria-label={t('print.paper')} data-feature="print.paper">
            <span className="grow">{t('print.paper')}</span>
            {contactPapers.map((paper) => (
              <B
                key={paper}
                role="radio"
                aria-checked={d.paper === paper}
                className={s.swatch}
                data-paper={paper}
                title={t('contactPaper.' + paper)}
                onClick={() => update({ paper })}
              />
            ))}
          </div>
          <Check data-feature="print.film" value={d.showsFilm} change={(showsFilm) => update({ showsFilm })} />
          <hr />
          <span>{t('print.texts')}</span>
          <div className={s.texts} data-feature="print.texts">
            {contactTexts.map((k) => (
              <Check
                box
                key={k}
                data-feature={'contactText.' + k}
                value={d.annotations.includes(k)}
                change={(on) =>
                  update({ annotations: contactTexts.filter((v) => (v === k ? on : d.annotations.includes(v))) })
                }
              />
            ))}
          </div>
          <hr />
          <Pick
            data-feature="print.format"
            value={d.format}
            options={contactFormats}
            format={(v) => v.toUpperCase()}
            change={(format) => update({ format })}
          />
          <Pick
            data-feature="print.resolution"
            value={String(d.pixelsPerInch)}
            options={contactResolutions.map(String)}
            format={(v) => t('ppi', v)}
            change={(v) => update({ pixelsPerInch: +v })}
          />
          <p>
            {t(session.count === 1 ? 'frame' : 'frames', session.count)} · {t(pages === 1 ? 'onePage' : 'pages', pages)}
            {pages > 1 && d.format !== 'pdf' && ' · ' + t('onePerPage')}
          </p>
          <p>{t('print.sendHint')}</p>
        </fieldset>
      </div>
    </Sheet>
  )
}

function Preview({ recipe, page }: { recipe: ContactSheetRecipe; page: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [failed, setFailed] = useState(false)
  // Pictures arrive one by one. Each revision redraws the page with them.
  const revision = useUI((s) => s.state.contactSheet?.revision),
    first = useUI((s) => s.state.filteredAssets[0] ?? s.state.rolls.find((r) => r.assets.length)?.assets[0].id)
  const [w, h] = contactPage[recipe.size]
  useEffect(() => {
    if (!first) return
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        {
          assetID: first,
          renderRevision: 0,
          original: false,
          maxDimension: Math.min(1600, Math.round(520 * devicePixelRatio)),
          purpose: 'contactSheet',
          contactSheet: recipe,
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
  }, [first, recipe, page, revision])
  return (
    <div className={s.preview} data-feature="print.preview">
      <canvas ref={canvas} hidden={failed} style={{ aspectRatio: w / h }} aria-label={t('print.preview')} />
      {failed && <span>{t('unavailable')}</span>}
    </div>
  )
}
