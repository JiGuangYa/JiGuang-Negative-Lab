import { useState } from 'react'
import { DataBarVertical20Regular, Table20Regular } from '@fluentui/react-icons'
import { B, Pick, Sheet } from './design/Controls'
import type { Yearbook as Book, YearbookBar, YearbookKind, YearbookSection } from './bridge/generated/studio'
import { language, t } from './i18n'
import { command, sheet, useUI } from './store'
import s from './Yearbook.module.css'

const locale = language === 'en' ? 'en' : 'zh-Hans'
const number = new Intl.NumberFormat(locale)
const month = (n: string, style: 'short' | 'long' = 'short') =>
  language === 'en' ? new Date(2024, +n - 1, 1).toLocaleDateString('en', { month: style }) : style === 'long' ? n + ' 月' : n
const count = (n: number, one: string, many: string) => t(n === 1 ? one : many, number.format(n))
const photos = (n: number) => count(n, 'frame', 'frames')
const detail = (bar: YearbookBar) =>
  [photos(bar.photos), count(bar.rolls, 'yearbook.oneRoll', 'yearbook.rollCount'), t('yearbook.kept', number.format(bar.keepers))].join(' · ')
const name = (kind: YearbookKind, bar: YearbookBar) =>
  bar.isRest ? t('yearbook.rest') : kind === 'rating' ? '★'.repeat(+bar.label) : bar.label
const albums: readonly YearbookKind[] = ['stock', 'camera', 'lens', 'rating']

/** What was shot in a year, on which film and with which camera. */
export function Yearbook() {
  const book = useUI((s) => s.state.yearbook)
  const [table, showTable] = useState(false)
  if (!book) return null
  const close = () => {
    void command({ type: 'yearbook', action: 'close' })
    sheet()
  }
  const busiest = book.timeline.reduce((a, b) => (b.photos > a.photos ? b : a)),
    period = (bar: YearbookBar) => (book.isMonthly ? month(bar.label, 'long') : bar.label)
  return (
    <Sheet
      title={t('yearbook.show')}
      width={980}
      close={close}
      footer={
        <>
          <span className="grow">{book.undated > 0 && t('yearbook.undated', number.format(book.undated))}</span>
          <B primary data-feature="yearbook.close" label={t('done')} onClick={close} />
        </>
      }
    >
      <div className={s.book}>
        <div className="row">
          <Pick
            compact
            data-feature="yearbook.year"
            options={['', ...book.years.map(String)]}
            format={(y) => y || t('yearbook.all')}
            value={book.year ? String(book.year) : ''}
            change={(y) => command({ type: 'yearbook', action: 'open', year: y ? +y : undefined })}
          />
          <span className="grow" />
          <B
            data-feature="yearbook.table"
            icon={table ? <DataBarVertical20Regular /> : <Table20Regular />}
            active={table}
            onClick={() => showTable(!table)}
          />
        </div>
        <dl data-feature="yearbook.summary" className={s.tiles}>
          <Tile label={t('yearbook.rolls')} value={number.format(book.rolls)} />
          <Tile label={t('yearbook.photos')} value={number.format(book.photos)} />
          <Tile
            label={t('yearbook.keepers')}
            value={number.format(book.keepers)}
            note={t('yearbook.share', Math.round((book.keepers / Math.max(1, book.photos)) * 100))}
          />
          <Tile label={t(book.isMonthly ? 'yearbook.month' : 'yearbook.busiest')} value={period(busiest)} note={photos(busiest.photos)} />
        </dl>
        {table ? (
          <Table book={book} period={period} />
        ) : (
          <>
            <Timeline bars={book.timeline} period={period} short={(bar) => (book.isMonthly ? month(bar.label) : bar.label)} isMonthly={book.isMonthly} />
            <div className={s.cards} data-feature="yearbook.sections">
              {[0, 1].map((column) => (
                <div key={column}>
                  {book.sections.filter((_, i) => i % 2 === column).map((section) => (
                    <Card key={section.kind} {...section} />
                  ))}
                </div>
              ))}
            </div>
          </>
        )}
      </div>
    </Sheet>
  )
}

const Tile = ({ label, value, note }: { label: string; value: string; note?: string }) => (
  <div>
    <dt>{label}</dt>
    <dd>
      {value}
      {note && <small>{note}</small>}
    </dd>
  </div>
)

function Timeline({ bars, period, short, isMonthly }: {
  bars: YearbookBar[]
  period: (bar: YearbookBar) => string
  short: (bar: YearbookBar) => string
  isMonthly: boolean
}) {
  const highest = Math.max(1, ...bars.map((b) => b.photos)),
    every = Math.ceil(bars.length / 16)
  return (
    <section data-feature="yearbook.timeline" className={s.timeline}>
      <h2>{t(isMonthly ? 'yearbook.monthly' : 'yearbook.yearly')}</h2>
      <div role="list">
        {bars.map((bar, i) => {
          const column = (
            <>
              <span className={s.top}>{bar.photos === highest && number.format(bar.photos)}</span>
              <span className={s.plot}>
                <i style={{ height: (bar.photos / highest) * 100 + '%' }} />
              </span>
              <small>{i % every === 0 && short(bar)}</small>
            </>
          )
          const props = { 'data-tip': period(bar) + ' · ' + detail(bar), 'aria-label': period(bar) + ', ' + detail(bar) }
          // A year leads to its months.
          return isMonthly || !bar.photos ? (
            <div key={bar.label} role="listitem" tabIndex={-1} {...props}>{column}</div>
          ) : (
            <div key={bar.label} role="listitem">
              <button type="button" {...props} onClick={() => command({ type: 'yearbook', action: 'open', year: +bar.label })}>
                {column}
              </button>
            </div>
          )
        })}
      </div>
    </section>
  )
}

function Card({ kind, bars, unknown }: YearbookSection) {
  const highest = Math.max(...bars.map((b) => b.photos))
  return (
    <section>
      <h2>{t('yearbook.' + kind)}</h2>
      {bars.map((bar) => (
        <Bar key={bar.isRest + bar.label} kind={kind} bar={bar} share={bar.photos / highest} />
      ))}
      {unknown > 0 && <small>{t(kind === 'rating' ? 'yearbook.unrated' : 'yearbook.unknown', number.format(unknown))}</small>}
    </section>
  )
}

function Bar({ kind, bar, share }: { kind: YearbookKind; bar: YearbookBar; share: number }) {
  const label = name(kind, bar),
    row = (
      <>
        <span className="cut">{label}</span>
        <span className={s.track}>
          <i data-rest={bar.isRest} style={{ width: share * 100 + '%' }} />
        </span>
        <b>{number.format(bar.photos)}</b>
      </>
    ),
    props = { className: s.bar, 'aria-label': label + ', ' + detail(bar) }
  return bar.isRest || !albums.includes(kind) ? (
    <div {...props} data-tip={label + ' · ' + detail(bar)}>{row}</div>
  ) : (
    <button
      type="button"
      {...props}
      data-feature="yearbook.album"
      data-tip={label + ' · ' + detail(bar) + '\n' + t('yearbook.album')}
      onClick={() => command({ type: 'yearbook', action: 'album', kind, label: bar.label })}
    >
      {row}
    </button>
  )
}

function Table({ book, period }: { book: Book; period: (bar: YearbookBar) => string }) {
  const groups = [
    { title: t(book.isMonthly ? 'yearbook.monthly' : 'yearbook.yearly'), rows: book.timeline.map((bar) => [period(bar), bar] as const) },
    ...book.sections.map(({ kind, bars }) => ({
      title: t('yearbook.' + kind),
      rows: bars.map((bar) => [name(kind, bar), bar] as const),
    })),
  ]
  return (
    <table className={s.table}>
      <thead>
        <tr>
          <th />
          <th scope="col">{t('yearbook.photos')}</th>
          <th scope="col">{t('yearbook.rolls')}</th>
          <th scope="col">{t('yearbook.keepers')}</th>
        </tr>
      </thead>
      {groups.map(({ title, rows }) => (
        <tbody key={title}>
          <tr>
            <th scope="rowgroup" colSpan={4}>{title}</th>
          </tr>
          {rows.map(([label, bar]) => (
            <tr key={label}>
              <th scope="row">{label}</th>
              <td>{number.format(bar.photos)}</td>
              <td>{number.format(bar.rolls)}</td>
              <td>{number.format(bar.keepers)}</td>
            </tr>
          ))}
        </tbody>
      ))}
    </table>
  )
}
