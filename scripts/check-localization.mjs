#!/usr/bin/env node
/**
 * Validate every Localizable.strings table before the bridge or web catalog is
 * generated. The report is deliberately copyable: a missing key is printed as
 * a complete strings-table line that can be pasted into a translator's work.
 */
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const root = new URL('../', import.meta.url).pathname
const languages = ['en', 'zh-Hans', 'zh-Hant', 'ja']
const sourcePath = (language) => join(root, 'Support', 'Localization', language + '.lproj', 'Localizable.strings')
const entryPattern = /^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;\s*$/gm
const parse = (language) => {
  const path = sourcePath(language)
  let text
  try { text = readFileSync(path, 'utf8') } catch { return { path, entries: new Map(), errors: [`missing file ${path}`] } }
  const entries = new Map(), errors = []
  let match, end = 0
  while ((match = entryPattern.exec(text))) {
    if (text.slice(end, match.index).trim() && !/^\/\*/.test(text.slice(end, match.index).trim()))
      errors.push(`${language}: invalid strings syntax near ${text.slice(end, match.index).trim().slice(0, 80)}`)
    end = entryPattern.lastIndex
    const key = JSON.parse('"' + match[1] + '"')
    const value = JSON.parse('"' + match[2] + '"')
    if (entries.has(key)) errors.push(`${language}: duplicate key ${key}`)
    entries.set(key, value)
  }
  if (text.slice(end).trim()) errors.push(`${language}: invalid strings syntax near ${text.slice(end).trim().slice(0, 80)}`)
  return { path, entries, errors }
}

const tables = Object.fromEntries(languages.map((language) => [language, parse(language)]))
const base = tables.en.entries
const issues = languages.flatMap((language) => tables[language].errors)
const placeholderPattern = /%@|%\d+\$[@d]|%[a-zA-Z]|\{[^}]+\}/g
const placeholders = (value) => [...value.matchAll(placeholderPattern)].map((match) => match[0]).sort().join('|')
// Product names and file-format labels are intentionally identical everywhere.
const stable = /^(?:JiGuang Negative Lab|Cube LUT|JSON files?|RAW|JPEG|TIFF|PNG|HEIC|WebP|XMP|EXIF|LUT|Mica|Liquid Glass|WebView2|Microsoft Edge|Evergreen|[A-Z][A-Z0-9 .+/_-]*)$/
for (const language of languages) {
  const table = tables[language].entries
  for (const key of base.keys()) {
    if (!table.has(key)) {
      issues.push(`${language}: missing ${key}`)
      continue
    }
    if (table.get(key) === '') issues.push(`${language}: empty ${key}`)
    if (placeholders(table.get(key)) !== placeholders(base.get(key)))
      issues.push(`${language}: placeholders differ for ${key} (expected ${placeholders(base.get(key)) || 'none'}, got ${placeholders(table.get(key)) || 'none'})`)
    if (language !== 'en' && table.get(key) === base.get(key) && /\p{L}/u.test(base.get(key)) && !stable.test(base.get(key)))
      issues.push(`${language}: still in English for ${key}`)
  }
  for (const key of table.keys()) if (!base.has(key)) issues.push(`${language}: unknown key ${key}`)
}

if (issues.length) {
  console.error(issues.join('\n'))
  const missing = []
  for (const language of languages.filter((value) => value !== 'en')) {
    for (const key of base.keys()) if (!tables[language].entries.has(key)) missing.push(`"${key}" = ""; // ${language}`)
  }
  if (missing.length) {
    console.error('\nCopy these lines into the missing language tables:\n' + missing.join('\n'))
  }
  process.exitCode = 1
} else {
  console.log(`Localization OK: ${languages.map((language) => `${language} (${tables[language].entries.size})`).join(', ')}`)
}

// Keep this check useful when a new .lproj folder is added without updating the
// explicit supported-language list above.
const folders = readdirSync(join(root, 'Support', 'Localization'), { withFileTypes: true })
  .filter((entry) => entry.isDirectory() && entry.name.endsWith('.lproj'))
  .map((entry) => entry.name.replace(/\.lproj$/, ''))
if (folders.some((language) => !languages.includes(language))) {
  console.error('Unsupported localization folders: ' + folders.filter((language) => !languages.includes(language)).join(', '))
  process.exitCode = 1
}
