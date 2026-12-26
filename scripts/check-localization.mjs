#!/usr/bin/env node
// Checks that every interface table is complete and really translated, and that
// the Mac app has a translation for every Chinese text in its code.
// What is missing is printed as lines that can be translated and pasted in one go.
import { readdirSync } from 'node:fs'
import { join } from 'node:path'
import { han, languages, macTable, macTexts, quote, root, shape, source, table } from './lib/localization.mjs'

const problems = [], missing = new Map()
const add = (file, line) => missing.set(file, [...(missing.get(file) ?? []), line])
const tables = Object.fromEntries(languages.map((language) => [language, table(language)]))
const chinese = tables[source].entries, english = tables.en.entries

const placeholders = (text) => {
  let next = 0
  return [...text.matchAll(/%(?:(\d+)\$)?(@|lld|[+]?[\d.]*[df]|%)|\{\w+\}/g)]
    .map((match) => match[2] && match[2] !== '%' ? `${match[1] ?? ++next}${match[2]}` : match[0]).sort().join(' ')
}
// Characters that exist only in Simplified Chinese, not in Traditional Chinese or Japanese.
const simplified = /[们这个为从对时没选择导图库预设显胶复删转换调节详细关闭开启应该请轻输权边样纸级华产业务东车马鸟鱼页顶项须题颜风飞饭馆驱验骤网线组织终经结给统维绿缩编罗职联肤节荐营虚补装见观规视览觉订认议记讲许论评识词译试话询误说读谁课调谈谱贝负责败账货质购贴费赛赞赶跃轨软载较辅辆达迁过运还进远违连迟适递邮释里针钟钮钢铁铅银锁错键镜长门问间闻阅队阶际陆险随隐难韩响顺顾领频额]/u
const notTraditional = new Set([...'个里制只后面台松干系准范向困斗谷沖'])
const notJapanese = new Set([...'个里制只后面台松干系准范向困谷与写点来数当学会体国真将'])
const untranslated = (language, text, zh, en) => {
  if (language === 'zh-Hant') return [...text].find((char) => simplified.test(char) && !notTraditional.has(char))
  if (language === 'ja') {
    const wrong = [...text].find((char) => simplified.test(char) && !notJapanese.has(char))
    if (wrong) return wrong
    if (text === zh && [...zh].filter((char) => han.test(char)).length > 4) return 'Chinese text'
  }
  if (language === 'en' && han.test(text)) return 'Chinese text'
  // Names and units stay as they are; a sentence does not.
  if (language !== 'en' && en !== undefined && text === en && han.test(zh) && (text.match(/\p{L}{3,}/gu) ?? []).length > 1) return 'English text'
}

for (const language of languages) {
  const { entries, errors } = tables[language], file = `${language}.lproj/Localizable.strings`
  problems.push(...errors.map((error) => `${file}: ${error}`))
  for (const [key, zh] of chinese) {
    const text = entries.get(key)
    if (!text) { add(file, `${quote(key)} = ""; /* ${zh.replaceAll('*/', '* /')} | ${english.get(key) ?? ''} */`); continue }
    if (placeholders(text) !== placeholders(zh)) problems.push(`${file}: ${key} has placeholders "${placeholders(text)}" instead of "${placeholders(zh)}"`)
    if (language === source || key.startsWith('language.') || key.startsWith('windows.language.')) continue
    const reason = untranslated(language, text, zh, english.get(key))
    if (reason) problems.push(`${file}: ${key} is not translated (${reason}): ${text}`)
  }
  for (const key of entries.keys()) if (!chinese.has(key)) {
    if (language === 'en') add(`${source}.lproj/Localizable.strings`, `${quote(key)} = ""; /* ${entries.get(key)} */`)
    else problems.push(`${file}: ${key} is not in the ${source} table`)
  }
}

// The Mac app looks its own text up by the Chinese in the code.
const texts = macTexts()
for (const language of languages.filter((language) => language !== source)) {
  const file = `${language}.lproj/Source.strings`
  const own = table(language, 'Source')
  problems.push(...own.errors.map((error) => `${file}: ${error}`))
  for (const [zh, text] of own.entries) {
    if (placeholders(text) !== placeholders(zh)) problems.push(`${file}: "${zh}" has other placeholders than "${text}"`)
    const reason = text ? untranslated(language, text, zh) : 'empty'
    if (reason) problems.push(`${file}: "${zh}" is not translated (${reason}): ${text}`)
  }
  const { entries, conflicts } = macTable(language)
  const known = new Set([...entries.keys()].map(shape)), seen = new Set()
  for (const { text: key, place } of texts) {
    if (seen.has(key)) continue
    seen.add(key)
    if (!known.has(key)) add(file, `${quote(key)} = ""; /* ${place} */`)
    else if (conflicts.has(key)) add(file, `${quote(key)} = ""; /* ${place}, one of: ${[...new Set(conflicts.get(key))].join(' | ')} */`)
  }
  const used = new Set(seen)
  for (const zh of own.entries.keys()) if (!used.has(shape(zh))) problems.push(`${file}: "${zh}" is not used any more`)
}

const folders = readdirSync(join(root, 'Support/Localization')).filter((name) => name.endsWith('.lproj')).map((name) => name.slice(0, -6))
for (const language of folders.filter((name) => !languages.includes(name))) problems.push(`${language}.lproj is not listed in scripts/lib/localization.mjs`)

if (problems.length) console.error(problems.join('\n') + '\n')
for (const [file, lines] of missing) console.error(`Missing in Support/Localization/${file}:\n${lines.join('\n')}\n`)
if (problems.length || missing.size) {
  if ([...missing.keys()].some((file) => file.endsWith('Source.strings')))
    console.error('In Source.strings a number is %lld when the text is a SwiftUI literal, and %@ inside L10n.text.')
  process.exitCode = 1
} else console.log(`Localization OK: ${languages.map((language) => `${language} ${tables[language].entries.size}`).join(', ')}; ${new Set(texts.map(({ text }) => text)).size} Mac texts`)
