import { B, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { language, t } from './i18n'
import s from './NewPhotos.module.css'

const day = (seconds: number) =>
  new Date((seconds + 978307200) * 1000).toLocaleDateString(language === 'en' ? 'en-GB' : 'zh-CN', { dateStyle: 'medium' })

/** Files that joined the folder of a roll since its import. */
export function NewPhotos() {
  const draft = useUI((s) => s.state.newPhotosDraft)
  if (!draft) return null
  const { files, isSearching } = draft
  const leftOut = new Set(draft.leftOut)
  const count = files.length - leftOut.size
  const close = () => void command({ type: 'newPhotos', action: 'close' })
  const add = () => {
    if (!isSearching && count) void command({ type: 'newPhotos', action: 'add' })
  }
  return (
    <Sheet
      title={isSearching ? t('newPhotos.searching') : files.length === 1 ? t('newPhotos.one') : t('newPhotos.found', files.length)}
      close={close}
      onEnter={add}
      width={480}
      footer={
        <>
          {!isSearching && (
            <B primary label={count === 1 ? t('newPhotos.addOne') : t('newPhotos.add', count)} onClick={add} disabled={!count} />
          )}
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.found}>
        <p className="cut">{draft.rollName}</p>
        {isSearching ? (
          <progress aria-label={t('newPhotos.searching')} />
        ) : (
          <>
            <div className={s.files} role="group" aria-label={t('library.new-photos')}>
              {files.map((file) => (
                <label key={file.id} title={file.id}>
                  <input
                    type="checkbox"
                    checked={!leftOut.has(file.id)}
                    onChange={() => void command({ type: 'newPhotos', action: 'toggle', file: file.id })}
                  />
                  <span className="cut grow">{file.name}</span>
                  <small>{day(file.modified)}</small>
                </label>
              ))}
            </div>
            <small>{t('newPhotos.hint')}</small>
          </>
        )}
      </div>
    </Sheet>
  )
}
