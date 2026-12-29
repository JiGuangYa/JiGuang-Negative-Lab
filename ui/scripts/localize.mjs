import { readFileSync, writeFileSync } from 'node:fs'
import { macTable, macTexts } from '../../scripts/lib/localization.mjs'
const messages = {}
for (const lang of ['zh-Hans', 'en', 'zh-Hant', 'ja']) {
  const source = readFileSync('../Support/Localization/' + lang + '.lproj/Localizable.strings', 'utf8')
  const entries = {}
  const extra = source.replace(
    /\/\*[\s\S]*?\*\/|^\s*\/\/.*$|("(?:\\.|[^"\\])*")\s*=\s*("(?:\\.|[^"\\])*")\s*;/gm,
    (_, key, value) => {
      if (key) {
        const id = JSON.parse(key)
        if (id in entries) throw Error('Duplicate ' + id)
        entries[id] = JSON.parse(value)
      }
      return ''
    },
  )
  if (extra.trim()) throw Error('Invalid strings syntax ' + extra.slice(0, 120))
  messages[lang] = entries
}
for (const lang of Object.values(messages))
  for (const other of Object.values(messages))
    for (const key in other)
      if (!lang[key] || (lang[key].match(/%@/g) || []).length !== (other[key].match(/%@/g) || []).length)
        throw Error('Missing or mismatched ' + key)
// Use the same source catalog as native Studio. Restrict it to the shared
// module and keep its namespace separate from keyed messages and user data.
const sources = new Set(macTexts().filter(({ place }) => place.startsWith('Sources/JNLStudio/')).map(({ text }) => text))
for (const [lang, entries] of Object.entries(messages)) {
  const translated = macTable(lang).entries
  for (const source of sources) {
    const value = lang === 'zh-Hans' ? source : translated.get(source)
    if (value) entries['source.' + source] = value
  }
}
writeFileSync('src/messages.json', JSON.stringify(messages))
