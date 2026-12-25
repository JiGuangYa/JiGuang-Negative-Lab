import { useState } from 'react'
import { B, EditableCombo, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { t } from './i18n'
import type { FilmStockFamily } from './bridge/generated/studio'

const families: FilmStockFamily[] = ['colorNegative', 'blackAndWhiteNegative']
/** Any film, also one that is not in the list. */
export function FilmStock() {
  const draft = useUI((s) => s.state.stockDraft),
    films = useUI((s) => s.state.filmStocks)
  const [name, set] = useState(draft?.name ?? ''),
    [chosen, choose] = useState<FilmStockFamily>(draft?.family ?? 'colorNegative')
  if (!draft) return null
  const text = name.trim().toLowerCase(),
    known = films.find((film) => film.name.toLowerCase() === text)
  const family = known?.isBuiltIn ? known.family! : chosen
  const close = () => command({ type: 'filmStock', action: 'close' })
  const apply = () => command({ type: 'filmStock', action: 'apply', name, family })
  return (
    <Sheet
      title={t('inspector.develop.stock')}
      close={close}
      onEnter={apply}
      width={440}
      footer={
        <>
          <B primary label={t('film.set')} onClick={apply} />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <p className="cut" title={draft.rollName}>{draft.rollName}</p>
      <EditableCombo
        data-feature="library.stock"
        label={t('film.name')}
        placeholder={t('film.name')}
        maxLength={120}
        value={name}
        options={films.map((film) => film.name)}
        change={(value) => {
          set(value)
          const film = films.find((x) => x.name.toLowerCase() === value.trim().toLowerCase())
          if (film?.family) choose(film.family)
        }}
      />
      <div role="radiogroup" aria-label={t('film.kind')} className="row" style={{ gap: 24 }}>
        {families.map((value) => (
          <label key={value} className="row">
            <input type="radio" name="family" checked={family === value} disabled={known?.isBuiltIn} onChange={() => choose(value)} />
            {t('film.' + value)}
          </label>
        ))}
      </div>
      <small>{t('film.hint')}</small>
    </Sheet>
  )
}
