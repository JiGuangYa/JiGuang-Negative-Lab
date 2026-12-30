import { language, t } from './i18n'
import { get, ui, sheet, command, fail, notice } from './store'
import { allCommands, can, rowLabel, showPane } from './commands'
import { guidePanels } from './bridge/generated/spec'

/** As in GuideDocument.swift, which reads the Markdown. */
export interface GuideRun { text: string; style?: 'strong' | 'code'; link?: string }
export interface GuideBlock { kind: 'paragraph' | 'bullets' | 'numbers' | 'table'; rows: GuideRun[][][] }
export interface GuideSection { id: string; title: string; blocks: GuideBlock[] }
export interface GuideChapter { id: string; title: string; sections: GuideSection[] }
export interface GuideMatch { chapter: string; section: GuideSection; excerpt: string }

let loaded: Promise<GuideChapter[]> | undefined
/** Read when it is opened first, so that the window does not wait for it. */
export const loadGuide = () =>
  (loaded ??= import('./bridge/generated/guide.json').then((m) => {
    const chapters = m.default as unknown as Record<string, GuideChapter[]>
    const local = chapters[language]
    if (language === 'en' || language === 'zh-Hans') return local
    const base = language === 'zh-Hant' ? chapters['zh-Hans'] : chapters.en
    return base.map((chapter) => local.find((c) => c.id === chapter.id) ?? chapter)
  }))

const folded = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').normalize('NFC').toLowerCase()
const plain = (block: GuideBlock) => block.rows.map((row) => row.map((cell) => cell.map((r) => r.text).join('')).join(' · '))

/** The same as Guide.search in Swift. */
export function searchGuide(query: string, chapters: GuideChapter[]): GuideMatch[] {
  const words = folded(query).split(/\s+/).filter(Boolean)
  if (!words.length) return []
  const titled: GuideMatch[] = [], others: GuideMatch[] = []
  for (const chapter of chapters)
    for (const section of chapter.sections) {
      const title = folded(chapter.title + ' ' + section.title), lines = section.blocks.flatMap(plain)
      const text = folded(lines.join(' '))
      if (!words.every((w) => title.includes(w) || text.includes(w))) continue
      const excerpt = lines.find((line) => words.some((w) => folded(line).includes(w))) ?? lines[0] ?? ''
      ;(words.some((w) => folded(section.title).includes(w)) ? titled : others).push({ chapter: chapter.title, section, excerpt })
    }
  return [...titled, ...others]
}

export function placeOf(topic: string, chapters: GuideChapter[]) {
  for (const chapter of chapters) {
    if (chapter.id === topic) return { chapter, section: chapter.sections[0] }
    const section = chapter.sections.find((x) => x.id === topic)
    if (section) return { chapter, section }
  }
}

/** Opens the manual, at a topic or where it was left. */
export const openGuide = (topic?: string) => ui({ guide: true, guideTopic: topic ?? get().guideTopic })

/** Brings what a link means into view. It changes no photo: a command is
    looked up in the palette, where Enter runs it. */
export function followGuide(link: string) {
  const [kind, id = ''] = link.replace(/^app:/, '').split('/')
  ui({ guide: undefined })
  if (get().state.lightbox) void command({ type: 'lightbox', action: 'close' })
  if (kind === 'settings') return sheet('settings')
  if (kind === 'command') {
    if (id === 'shortcuts') return sheet('help')
    if (id === 'palette') return sheet('palette')
    const found = allCommands.filter((x) => x.row.command === id || x.row.roll === id)
    const row = found.find((x) => can(x.name))
    if (row) return ui({ sheet: 'palette', paletteText: rowLabel(row.row) })
    notice(t('studio.guideUnavailable', found[0] ? rowLabel(found[0].row) : id))
    // The studio may know more.
    if (get().state.enabledCommands && found[0]?.row.command) void command({ type: 'explain', action: id })
    return
  }
  const panel = guidePanels[id]
  if (!panel) return
  if (get().photoOnly) showPane('inspector')
  const folds = get().state.preferences.foldedSections ?? []
  if (panel.section && folds.includes(panel.section as never))
    void command({ type: 'preferences', values: { foldedSections: folds.filter((x) => x !== panel.section) } }).catch(fail)
  ui({ inspector: true, tab: panel.tab as 'develop', tool: 'none' })
  let tries = 0
  // The page of the inspector is drawn next.
  const show = () => {
    const el = document.querySelector<HTMLElement>('[data-panel="' + id + '"]')
    if (!el) return ++tries < 20 && void requestAnimationFrame(show)
    el.scrollIntoView({ block: 'start' })
    el.dataset.shown = 'true'
    el.tabIndex = -1
    el.focus({ preventScroll: true })
    setTimeout(() => delete el.dataset.shown, 1800)
  }
  requestAnimationFrame(show)
}
