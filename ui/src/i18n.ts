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
