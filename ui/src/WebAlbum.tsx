import { useEffect, useRef, useState } from 'react'
import { CheckmarkCircle20Filled } from '@fluentui/react-icons'
import { B, Check, Pick, Sheet } from './design/Controls'
import { webCaptions, webLongEdges, webPackagings, webStyles } from './bridge/generated/spec'
import type { FilmAsset, WebAlbumRecipe } from './bridge/generated/studio'
import { t } from './i18n'
import { Thumbnail } from './Library'
import { command, get, sheet, useUI } from './store'
import s from './WebAlbum.module.css'

/** An album for the browser: the page on the left, what goes into it on the right. */
export function WebAlbum() {
  const session = useUI((s) => s.state.webAlbum)
  const [d, change] = useState(() => get().state.webAlbumRecipe),
    [title, setTitle] = useState(session?.title ?? ''),
    [note, setNote] = useState('')
  const update = (values: Partial<WebAlbumRecipe>) => change({ ...d, ...values })
  // Remember the settings without an album having been written.
  const close = () => {
    void command({ type: 'webAlbum', action: 'close', recipe: d })
    sheet()
  }
  if (!session) return null
  const writing = session.written !== undefined,
    file = session.file && session.file.replace(/[\\/]index\.html$/, '').split(/[\\/]/).pop()
  const write = () => {
    if (!writing) void command({ type: 'webAlbum', action: 'write', recipe: d, title, note })
  }
  return (
    <Sheet
      data-feature="webalbum.show"
      title={t('webalbum.show')}
      width={980}
      close={close}
      footer={
        writing ? (
          <>
            <progress className="grow" data-feature="webalbum.progress" aria-label={t('webalbum.progress')} max={session.count} value={session.written} />
            <span className={s.count}>
              {session.written} / {session.count}
            </span>
            <B data-feature="webalbum.cancel" onClick={() => command({ type: 'webAlbum', action: 'cancel' })}>
              {t('cancel')}
            </B>
          </>
        ) : (
          <>
            {file && (
              <span className={'row grow ' + s.saved}>
                <CheckmarkCircle20Filled className="good" />
                <span className="cut" data-tip={session.file}>{file}</span>
                <B data-feature="webalbum.reveal" onClick={() => command({ type: 'webAlbum', action: 'reveal' })} />
              </span>
            )}
            <B data-feature="webalbum.save" primary={!file} onClick={write} />
            <B primary={!!file} label={t(file ? 'done' : 'cancel')} onClick={close} />
          </>
        )
      }
    >
      <div className={s.album}>
        <div className={s.page} data-style={d.style} data-feature="webalbum.preview" aria-label={t('webalbum.preview')} role="img">
          <header>
            <h1>{title || '\u00a0'}</h1>
            {session.details && <p className={s.details}>{session.details}</p>}
            {note && <p className={s.note}>{note}</p>}
          </header>
          <Wall ids={session.photos} />
          {session.count > session.photos.length && <p className={s.details}>{t('webalbum.more', session.count - session.photos.length)}</p>}
        </div>
        <fieldset className={s.controls} disabled={writing}>
          <label>
            <span>{t('webalbum.title')}</span>
            <input data-feature="webalbum.title" maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} />
          </label>
          <label>
            <span>{t('webalbum.note')}</span>
            <textarea
              data-feature="webalbum.note"
              rows={3}
              maxLength={2000}
              placeholder={t('webalbum.noteHint')}
              value={note}
              onChange={(e) => setNote(e.target.value)}
            />
          </label>
          <Pick
            data-feature="webalbum.style"
            value={d.style}
            options={webStyles}
            format={(v) => t('webStyle.' + v)}
            change={(style) => update({ style })}
          />
          <hr />
          <span>{t('webalbum.captions')}</span>
          <div className={s.texts} data-feature="webalbum.captions">
            {webCaptions.map((k) => (
              <Check
                box
                key={k}
                data-feature={'webCaption.' + k}
                value={d.captions.includes(k)}
                change={(on) => update({ captions: webCaptions.filter((v) => (v === k ? on : d.captions.includes(v))) })}
              />
            ))}
          </div>
          <hr />
          <Pick
            data-feature="webalbum.packaging"
            value={d.packaging}
            options={webPackagings}
            format={(v) => t('webPackaging.' + v)}
            change={(packaging) => update({ packaging })}
          />
          <Pick
            data-feature="webalbum.size"
            value={String(d.longEdge)}
            options={webLongEdges.map(String)}
            format={(v) => v + ' px'}
            change={(v) => update({ longEdge: +v })}
          />
          <p>{t(d.packaging === 'folder' ? 'webalbum.folderHint' : 'webalbum.fileHint')}</p>
          {session.leftOut > 0 && <p>{t('webalbum.leftOut', session.leftOut)}</p>}
        </fieldset>
      </div>
    </Sheet>
  )
}

/** Rows of one height that fill the width. The shapes come with the pictures. */
function Wall({ ids }: { ids: string[] }) {
  const rolls = useUI((s) => s.state.rolls)
  const photos = rolls.flatMap((r) => r.assets)
  return (
    <div className={s.wall}>
      {ids.map((id) => {
        const photo = photos.find((a) => a.id === id)
        return photo && <Photo key={id} photo={photo} />
      })}
    </div>
  )
}

function Photo({ photo }: { photo: FilmAsset }) {
  const frame = useRef<HTMLSpanElement>(null)
  const [shape, setShape] = useState(1.5)
  useEffect(() => {
    const canvas = frame.current!.querySelector('canvas')!
    // The canvas takes the size of its picture when it arrives.
    const observer = new MutationObserver(() => canvas.width > 0 && canvas.height > 0 && setShape(canvas.width / canvas.height))
    observer.observe(canvas, { attributes: true, attributeFilter: ['width', 'height', 'data-ready'] })
    return () => observer.disconnect()
  }, [])
  return (
    <span ref={frame} style={{ flex: `${shape * 100} 1 ${shape * 104}px`, aspectRatio: shape }}>
      <Thumbnail a={photo} slot="web" width={320} />
    </span>
  )
}
