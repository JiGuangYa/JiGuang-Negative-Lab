import messages from './messages.json' with { type: 'json' }
export type Language = keyof typeof messages
export const language: Language =
  new URLSearchParams(globalThis.location?.search).get('lang') === 'en' ? 'en' : 'zh-Hans'
export function translate(lang: Language, id: string, ...values: (string | number)[]) {
  const dict: Record<string, string> = messages[lang]
  const value = dict['windows.' + id] ?? dict[id]
  if (!value) throw Error('Missing localization ' + id)
  let i = 0
  return value.replace(/%@/g, () => String(values[i++]))
}
export const t = translate.bind(null, language)

// The Studio bridge currently carries formatted Chinese messages. Match only
// known complete messages, preserving embedded user names and unknown errors.
// Keep the format strings alongside all other copy in the shared tables.
const formats = Object.entries(messages['zh-Hans'])
  .filter(([key]) => key.startsWith('windows.studio.'))
  .map(([key, format]) => {
    const pieces = format.split('%@').map((piece) => piece.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
    return { key, fields: pieces.length - 1, pattern: new RegExp('^' + pieces.join('(.+?)') + '$', 'u') }
  })
  // Exact and singular phrases take precedence over a generic count.
  .sort((a, b) => a.fields - b.fields)

export function studioText(text: string, lang = language) {
  if (lang === 'zh-Hans') return text
  for (const { key, pattern } of formats) {
    const match = text.match(pattern)
    if (match) return translate(lang, key, ...match.slice(1))
  }
  return text
}
