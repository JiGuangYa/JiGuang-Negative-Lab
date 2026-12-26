import { readFileSync, writeFileSync } from 'node:fs'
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
writeFileSync('src/messages.json', JSON.stringify(messages))
