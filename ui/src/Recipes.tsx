import { useEffect, useRef, useState } from 'react'
import { CheckmarkCircle20Filled, QrCode24Regular, Warning24Regular } from '@fluentui/react-icons'
import { B, Check, Sheet } from './design/Controls'
import type { RecipeCommand, RecipeState } from './bridge/generated/studio'
import { upload } from './bridge/client'
import { studioText, t } from './i18n'
import { client, command, fail, sheet, useUI } from './store'
import s from './Recipes.module.css'

const run = (action: RecipeCommand['action'], values: Partial<RecipeCommand> = {}) =>
  void command({ type: 'recipe', action, ...values })

/** Hands a look to somebody else as a card, or tries one that was received. */
export function Recipes() {
  const recipe = useUI((s) => s.state.recipe)
  if (!recipe) return null
  return recipe.mode === 'share' ? <Share recipe={recipe} /> : <Open recipe={recipe} />
}

function close() {
  run('close')
  sheet()
}

function Share({ recipe }: { recipe: RecipeState }) {
  // Typing must not wait for the state to come back.
  const [name, setName] = useState(recipe.name),
    [note, setNote] = useState(recipe.note),
    // Notices stay behind the panel, so the button answers itself.
    [copied, setCopied] = useState(false)
  useEffect(() => {
    if (!copied) return
    const timer = window.setTimeout(() => setCopied(false), 2000)
    return () => clearTimeout(timer)
  }, [copied])
  const save = () => !recipe.isBusy && run('save', { name, note })
  const copy = () =>
    navigator.clipboard
      .writeText(recipe.link!)
      .then(() => {
        setCopied(true)
        run('copied')
      })
      .catch(fail)
  return (
    <Sheet
      data-feature="recipe.share"
      title={t('recipe.share')}
      width={880}
      close={close}
      onEnter={save}
      footer={
        <>
          {recipe.file && (
            <span className={'row grow ' + s.done}>
              <CheckmarkCircle20Filled className="good" />
              <span className="cut" data-tip={recipe.file}>
                {recipe.file.split(/[\\/]/).pop()}
              </span>
              <B data-feature="recipe.reveal" onClick={() => run('reveal')} />
            </span>
          )}
          <B
            data-feature="recipe.copy"
            label={t(copied ? 'recipeCopied' : 'recipe.copy')}
            disabled={!recipe.link}
            onClick={copy}
          />
          <B data-feature="recipe.save" primary={!recipe.file} disabled={recipe.isBusy} onClick={save} />
          <B primary={!!recipe.file} label={t(recipe.file ? 'done' : 'cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.share}>
        <div data-feature="recipe.card">
          <Picture recipe={recipe} picture="card" />
        </div>
        <div className={s.side}>
          <label className="row">
            {t('recipe.name')}
            <input
              data-feature="recipe.name"
              type="text"
              className="grow"
              maxLength={60}
              value={name}
              onChange={(e) => {
                setName(e.target.value)
                run('edit', { name: e.target.value })
              }}
            />
          </label>
          <label className="row">
            {t('recipe.note')}
            <input
              data-feature="recipe.note"
              type="text"
              className="grow"
              maxLength={120}
              placeholder={t('recipeNoteHint')}
              value={note}
              onChange={(e) => {
                setNote(e.target.value)
                run('edit', { note: e.target.value })
              }}
            />
          </label>
          {recipe.rollStock && (
            <Check
              data-feature="recipe.film"
              label={t('recipe.film') + ' · ' + recipe.rollStock}
              value={recipe.includesFilmStock}
              change={(includesFilmStock) => run('edit', { includesFilmStock })}
            />
          )}
          <Values recipe={recipe} />
          <small>{t('recipePrivate')}</small>
          {recipe.values.some((v) => v.title[0].key === 'inspector.lut') && <small>{t('recipeLookShared')}</small>}
        </div>
      </div>
    </Sheet>
  )
}

function Open({ recipe }: { recipe: RecipeState }) {
  const [text, setText] = useState('')
  const count = useUI((s) => s.state.selectedAssetIDs.length)
  const look = recipe.values.find((v) => v.title[0].key === 'inspector.lut')
  const apply = () => recipe.canApply && run('apply')
  return (
    <Sheet
      data-feature="recipe.open"
      title={t('recipe.open')}
      width={880}
      close={close}
      onEnter={apply}
      footer={
        <>
          {recipe.preset && (
            <span className={'row grow ' + s.done}>
              <CheckmarkCircle20Filled className="good" />
              <span className="cut">{t('recipeSaved', recipe.preset)}</span>
            </span>
          )}
          <B data-feature="recipe.preset" disabled={!recipe.isRead || !!recipe.preset} onClick={() => run('preset')} />
          <B
            data-feature="recipe.apply"
            primary
            disabled={!recipe.canApply}
            label={count > 1 ? t('recipeApplyMany', count) : t('recipe.apply')}
            onClick={apply}
          />
          <B label={t(recipe.preset ? 'done' : 'cancel')} onClick={close} />
        </>
      }
    >
      <div className="row">
        <input
          data-feature="recipe.link"
          type="text"
          className="grow"
          spellCheck={false}
          aria-label={t('recipe.link')}
          placeholder={t('recipePaste')}
          disabled={recipe.isBusy}
          value={text}
          onChange={(e) => {
            setText(e.target.value)
            run('read', { text: e.target.value })
          }}
        />
        <B
          data-feature="recipe.file"
          disabled={recipe.isBusy}
          onClick={() => {
            setText('')
            run('choose')
          }}
        />
      </div>
      {recipe.isRead ? (
        <div className={s.open}>
          {recipe.assetID ? (
            <div className={s.pair} data-feature="recipe.preview">
              {(['before', 'after'] as const).map((picture) => (
                <figure key={picture}>
                  <Picture recipe={recipe} picture={picture} />
                  <figcaption>{t(picture === 'before' ? 'recipeBefore' : 'recipeAfter')}</figcaption>
                </figure>
              ))}
            </div>
          ) : (
            <p className={s.empty}>{t('recipeNoPhoto')}</p>
          )}
          <div className={s.side}>
            <div>
              <strong>{recipe.name || t('recipe.untitled')}</strong>
              {recipe.filmStock && <small>{recipe.filmStock}</small>}
              {recipe.note && <p>{recipe.note}</p>}
            </div>
            {recipe.isForAnotherFilm && (
              <small className="warn">{t('recipeOtherFilm', recipe.filmStock, recipe.rollStock)}</small>
            )}
            {recipe.lacksColorLook && look && (
              <small className="warn">{t('recipeLookMissing', studioText(look.value))}</small>
            )}
            <Values recipe={recipe} />
          </div>
        </div>
      ) : (
        <div className={s.empty} role="status">
          {recipe.failure ? <Warning24Regular /> : <QrCode24Regular />}
          <p>{recipe.failure ? studioText(recipe.failure) : t('recipeIntro')}</p>
        </div>
      )}
    </Sheet>
  )
}

function Values({ recipe }: { recipe: RecipeState }) {
  return (
    <dl className={s.values} data-feature="recipe.values" aria-label={t('recipe.values')}>
      {recipe.values.map(({ title, value }, i) => (
        <div key={i}>
          <dt>{studioText(title)}</dt>
          <dd>{studioText(value)}</dd>
        </div>
      ))}
      {!recipe.values.length && <small>{t('recipeNone')}</small>}
    </dl>
  )
}

function Picture({ recipe, picture }: { recipe: RecipeState; picture: 'card' | 'before' | 'after' }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [state, setState] = useState<'waiting' | 'shown' | 'failed'>('waiting')
  // The current photo stays the same while recipes are tried on it.
  const revision = picture === 'before' ? 0 : recipe.revision
  useEffect(() => {
    if (!recipe.assetID) return
    let cancel: (() => void) | undefined
    const timer = window.setTimeout(() => {
      cancel = client.preview(
        {
          assetID: recipe.assetID!,
          renderRevision: 0,
          original: false,
          maxDimension: Math.min(1600, Math.round((picture === 'card' ? 560 : 420) * devicePixelRatio)),
          purpose: 'recipe.' + picture,
          recipe: picture,
        },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          setState('shown')
        },
        () => setState((old) => (old === 'shown' ? old : 'failed')),
      )
    }, 120)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [recipe.assetID, picture, revision])
  return (
    <div className={s.picture}>
      <canvas ref={canvas} hidden={state !== 'shown'} aria-label={t(picture === 'card' ? 'recipe.card' : 'recipe.preview')} />
      {state === 'failed' && <span>{t('unavailable')}</span>}
    </div>
  )
}
