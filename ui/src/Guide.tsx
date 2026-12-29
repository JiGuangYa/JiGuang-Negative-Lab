import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { QuestionCircle16Regular, Search16Regular } from '@fluentui/react-icons'
import { Sheet } from './design/Controls'
import { ScrollViewer } from './design/ScrollViewer'
import { t } from './i18n'
import { get, ui, useUI } from './store'
import { followGuide, loadGuide, openGuide, placeOf, searchGuide, type GuideBlock, type GuideChapter, type GuideRun } from './manual'
import s from './Guide.module.css'

/** The question mark beside a group of controls or in a sheet. A link and not
    a button, so that a disabled group leaves it usable. */
export function GuideLink({ topic }: { topic: string }) {
  return (
    <a
      href={'#' + topic}
      role="button"
      className={s.mark}
      data-feature="guide.help"
      data-topic={topic}
      data-tip={t('guide.help')}
      aria-label={t('guide.help')}
      onClick={(e) => {
        e.preventDefault()
        openGuide(topic)
      }}
      onKeyDown={(e) => {
        if (e.key !== ' ' && e.key !== 'Enter') return
        e.preventDefault()
        e.stopPropagation()
        openGuide(topic)
      }}
    >
      <QuestionCircle16Regular aria-hidden />
    </a>
  )
}

function Runs({ runs, follow }: { runs: GuideRun[]; follow: (link: string) => void }) {
  return runs.map((run, i) =>
    run.link ? (
      <button key={i} type="button" className={s.link} data-link={run.link}
        title={run.link.startsWith('app:') ? t('guide.show') : undefined} onClick={() => follow(run.link!)}>
        {run.text}
      </button>
    ) : run.style === 'code' ? <kbd key={i}>{run.text}</kbd>
      : run.style === 'strong' ? <strong key={i}>{run.text}</strong>
        : <span key={i}>{run.text}</span>,
  )
}

function Block({ block, follow }: { block: GuideBlock; follow: (link: string) => void }) {
  const cell = (runs: GuideRun[]) => <Runs runs={runs} follow={follow} />
  if (block.kind === 'paragraph') return <p>{cell(block.rows[0][0])}</p>
  if (block.kind !== 'table') {
    const List = block.kind === 'numbers' ? 'ol' : 'ul'
    return <List>{block.rows.map((row, i) => <li key={i}>{cell(row[0])}</li>)}</List>
  }
  // The keys of the other platform would only be in the way.
  const shown = (_: unknown, i: number) => block.rows[0][i]?.map((r) => r.text).join('') !== 'macOS'
  const [head, ...rows] = block.rows.map((row) => row.filter(shown))
  return (
    <table>
      <thead><tr>{head.map((c, i) => <th key={i} scope="col">{cell(c)}</th>)}</tr></thead>
      <tbody>{rows.map((row, i) => <tr key={i}>{row.map((c, j) => <td key={j}>{cell(c)}</td>)}</tr>)}</tbody>
    </table>
  )
}

/** The manual, from docs/guide. Text only: nothing in it can run or load. */
export function Guide() {
  const [chapters, setChapters] = useState<GuideChapter[]>([]),
    [query, search] = useState(''),
    [warned, warn] = useState(false)
  const topic = useUI((x) => x.guideTopic) ?? '00-start-here'
  const page = useRef<HTMLDivElement>(null)
  useEffect(() => {
    let live = true
    void loadGuide().then((c) => live && setChapters(c))
    return () => { live = false }
  }, [])
  const place = placeOf(topic, chapters) ?? (topic === '00-start-here' ? placeOf('00-start-here', chapters) : undefined)
  const matches = searchGuide(query, chapters), searching = !!query.trim()
  const open = (guideTopic: string) => ui({ guideTopic })
  const [jump, setJump] = useState(0)
  useLayoutEffect(() => {
    const el = page.current
    if (!el || !place) return
    const target = el.querySelector<HTMLElement>('[data-topic="' + place.section.id + '"]')
    el.scrollTop = target && place.section !== place.chapter.sections[0] ? target.offsetTop - 16 : 0
  }, [place?.section, jump])
  const go = (id: string) => {
    open(id)
    setJump((n) => n + 1)
  }
  function follow(link: string) {
    if (link.startsWith('topic:')) return go(link.slice(6))
    // What it leads to lies under the sheet that is open.
    if (get().sheet || get().prompt) return warn(true)
    followGuide(link)
  }
  return (
    <Sheet title={t('shell.guide')} width={940} data-feature="shell.guide" close={() => ui({ guide: undefined })}>
      <div className={s.guide}>
        <div className={s.side}>
          <label className={s.search}>
            <Search16Regular aria-hidden />
            <input type="search" data-feature="guide.search" value={query} placeholder={t('guide.search')} aria-label={t('guide.search')}
              onChange={(e) => search(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && matches[0]) go(matches[0].section.id)
                // The first Escape empties the field, the next closes the guide.
                if (e.key === 'Escape' && query) {
                  e.preventDefault()
                  e.stopPropagation()
                  search('')
                }
              }} />
          </label>
          <ScrollViewer className={s.list}>
            <nav aria-label={t(searching ? 'guide.results' : 'guide.chapters')} data-feature="guide.chapters">
              {searching
                ? matches.map((m) => (
                  <button key={m.section.id} type="button" className={s.row} aria-current={m.section === place?.section} onClick={() => go(m.section.id)}>
                    <span>{m.section.title}</span>
                    <small>{m.excerpt}</small>
                  </button>
                ))
                : chapters.map((c) => (
                  <button key={c.id} type="button" className={s.row} aria-current={c === place?.chapter} onClick={() => go(c.id)}>
                    <span>{c.title}</span>
                  </button>
                ))}
              {searching && !matches.length && (
                <div role="status" className={s.none}>
                  <strong>{t('guide.none')}</strong>
                  <p>{t('guide.noneHint')}</p>
                </div>
              )}
            </nav>
          </ScrollViewer>
        </div>
        <div className={s.main}>
          {warned && <p role="alert" className={s.warning}>{t('guide.sheetFirst')}</p>}
          <ScrollViewer className={s.page} viewport={page} tabIndex={0}>
            <article data-feature="guide.show">
              {place?.chapter.sections.map((section, i) => (
                <section key={section.id} data-topic={section.id}>
                  {section.id === 'command-line' ? <h3 data-feature="automation.cli">{section.title}</h3>
                    : section.id === 'shortcuts-export' ? <h3 data-feature="automation.shortcuts-export">{section.title}</h3>
                    : i ? <h3>{section.title}</h3> : <h2>{section.title}</h2>}
                  {section.blocks.map((b, j) => <Block key={j} block={b} follow={follow} />)}
                </section>
              ))}
              {!place && <div role="status" className={s.none}>
                <strong>{t('guide.missing')}</strong>
                <p>{t('guide.missingHint')}</p>
              </div>}
            </article>
          </ScrollViewer>
        </div>
      </div>
    </Sheet>
  )
}
