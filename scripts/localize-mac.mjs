#!/usr/bin/env node
// usage: localize-mac.mjs <Resources folder of the app> [folder with *.stringsdata]
// Adds every translation under its Simplified Chinese source to the tables of the
// Mac app, so SwiftUI literals and L10n.text find it. With the compiler's string
// data it also says which SwiftUI texts would stay Chinese.
import { readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { han, languages, macTable, quote, source } from './lib/localization.mjs'

const [resources, compiled] = process.argv.slice(2)
if (!resources) throw Error('usage: localize-mac.mjs <Resources> [stringsdata folder]')
const used = new Set()
if (compiled) for (const file of readdirSync(compiled, { recursive: true }).map(String).filter((file) => file.endsWith('.stringsdata'))) {
  const data = JSON.parse(readFileSync(join(compiled, file), 'utf8'))
  if (!/\/Sources\/JNLApp\//.test(data.source)) continue
  for (const entries of Object.values(data.tables ?? {})) for (const { key } of entries) if (han.test(key)) used.add(key)
}
for (const language of languages) {
  const folder = join(resources, language + '.lproj'), path = join(folder, 'Localizable.strings')
  if (language === source) continue
  const { entries } = macTable(language)
  const lines = [...entries].map(([chinese, text]) => `${quote(chinese)} = ${quote(text)};`)
  writeFileSync(path, readFileSync(path, 'utf8').trimEnd() + '\n\n/* By Simplified Chinese source, added by scripts/localize-mac.mjs */\n' + lines.join('\n') + '\n')
  rmSync(join(folder, 'Source.strings'), { force: true })
  const open = [...used].filter((key) => !entries.has(key))
  if (open.length) console.error(`warning: ${language} has no Mac text for:\n${open.map(quote).join('\n')}`)
}
