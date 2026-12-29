import type { StudioPhrase, DevelopmentPreset, FilmStripTemplate } from './bridge/generated/studio'
import { presetKeys, stripFormats } from './bridge/generated/spec'
import messages from './messages.json' with { type: 'json' }
export type Language = keyof typeof messages
export const language: Language =
  (new URLSearchParams(globalThis.location?.search).get('lang') ?? '') in messages
    ? (new URLSearchParams(globalThis.location.search).get('lang') as Language)
    : 'zh-Hans'
/** For dates and numbers. */
export const locale = { 'zh-Hans': 'zh-CN', en: 'en-GB', 'zh-Hant': 'zh-TW', ja: 'ja-JP' }[language]
export function translate(lang: Language, id: string, ...values: (string | number)[]) {
  const dict: Record<string, string> = messages[lang]
  const value = dict['windows.' + id] ?? dict[id]
  if (!value) throw Error('Missing localization ' + id)
  let i = 0
  return value.replace(/%@/g, () => String(values[i++]))
}
export const t = translate.bind(null, language)

export function studioText(parts: StudioPhrase[], lang = language) {
  return parts.map(({key, arguments: values, argumentKeys}) => {
    const args = values.map((value, i) => {
      const id = argumentKeys?.[i]
      return id ? translate(lang, id) : value
    })
    // English singular variants use the typed counts, never the formatted text.
    if (lang === 'en') {
      const [frames, presets] = args
      if (key === 'studio.removeLUTText') {
        if (frames === '1' && presets === '0') return translate(lang, 'studio.oneFrameOnly')
        if (frames === '1' && presets === '1') return translate(lang, 'studio.oneLut')
        if (frames === '1') return translate(lang, 'studio.oneLutFrame', presets)
        if (presets === '1') return translate(lang, 'studio.oneLutPreset', frames)
      }
      if (frames === '1') {
        if (key === 'studio.emptyText') return translate(lang, 'studio.oneTrash')
        if (key === 'studio.removeRollText') return translate(lang, 'studio.oneRoll')
        if (key === 'studio.infrared') return translate(lang, 'studio.oneRepair')
        if (key === 'studio.visible') return translate(lang, 'studio.oneProposal')
      }
    }
    return translate(lang, key, ...args)
  }).join('')
}

/** The native summary is retained for scripts. The page chooses its own
 * language for Studio messages, and the mock already formats its own text. */
export function toolSummary(tool: { summary: string; summaryParts?: StudioPhrase[] } | undefined, lang = language) {
  return tool?.summaryParts ? studioText(tool.summaryParts, lang) : tool?.summary
}

export function presetText(preset: DevelopmentPreset, detail = false) {
  const key = preset.isBuiltIn && (presetKeys as Record<string, string>)[preset.id]
  return key ? t(detail ? key + 'Detail' : key) : detail ? preset.summary : preset.name
}

export function templateText(template: FilmStripTemplate) {
  const format = template.isBuiltIn && (stripFormats as Record<string, string>)[template.id]
  return format ? t('studio.strip', format, template.frames.length) : template.name
}
