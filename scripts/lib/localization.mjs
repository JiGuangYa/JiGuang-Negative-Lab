// Reads the interface tables and finds the Mac interface text in the Swift code.
// Shared by check-localization.mjs and localize-mac.mjs.
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

export const root = fileURLToPath(new URL('../../', import.meta.url))
/** The language the interface is written in. */
export const source = 'zh-Hans'
export const languages = ['zh-Hans', 'en', 'zh-Hant', 'ja']
export const han = /\p{Script=Han}/u

const escapes = { n: '\n', t: '\t', r: '\r' }
export const unescape = (text) => text.replace(/\\(?:U([0-9a-fA-F]{4})|(.))/gs, (_, code, char) =>
  code ? String.fromCharCode(parseInt(code, 16)) : escapes[char] ?? char)
export const quote = (text) => '"' + text.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n').replace(/\t/g, '\\t') + '"'

export function parseStrings(text) {
  const entries = new Map(), errors = []
  const pattern = /\s*(?:\/\*.*?\*\/|\/\/[^\n]*|"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;)/gsy
  let end = 0, match
  while ((match = pattern.exec(text))) {
    end = pattern.lastIndex
    if (match[1] === undefined) continue
    const key = unescape(match[1])
    if (entries.has(key)) errors.push(`duplicate key ${key}`)
    entries.set(key, unescape(match[2]))
  }
  const rest = text.slice(end).trim()
  if (rest) errors.push(`invalid syntax near ${rest.slice(0, 80)}`)
  return { entries, errors }
}

export function table(language, name = 'Localizable') {
  const path = join(root, 'Support/Localization', language + '.lproj', name + '.strings')
  return existsSync(path) ? parseStrings(readFileSync(path, 'utf8')) : { entries: new Map(), errors: [`missing file ${path.slice(root.length)}`] }
}

/** The Mac table of a language: text under its Chinese source, on top of the keyed table. */
export function macTable(language) {
  const base = table(source).entries, translated = table(language).entries
  const result = new Map(), conflicts = new Map()
  for (const [key, chinese] of base) {
    const text = translated.get(key)
    if (text === undefined || !han.test(chinese)) continue
    if (result.has(chinese) && result.get(chinese) !== text) conflicts.set(chinese, [...(conflicts.get(chinese) ?? [result.get(chinese)]), text])
    else result.set(chinese, text)
  }
  for (const [chinese, text] of table(language, 'Source').entries) {
    result.set(chinese, text)
    conflicts.delete(chinese)
  }
  return { entries: result, conflicts }
}

/** String literals of a Swift file, comments skipped, interpolations kept as written. */
export function swiftLiterals(text) {
  const found = []
  const skipInterpolation = (at) => {
    let depth = 1
    while (at < text.length && depth) {
      if (text[at] === '"') at = literal(at).end
      else {
        if (text[at] === '(') depth++
        if (text[at] === ')') depth--
        at++
      }
    }
    return at
  }
  const literal = (start) => {
    let at = start + 1
    while (at < text.length && text[at] !== '"') {
      if (text[at] === '\\') at = text[at + 1] === '(' ? skipInterpolation(at + 2) : at + 2
      else at++
    }
    return { text: text.slice(start + 1, at), end: at + 1 }
  }
  for (let at = 0; at < text.length;) {
    if (text.startsWith('//', at)) at = (text.indexOf('\n', at) + 1) || text.length
    else if (text.startsWith('/*', at)) at = (text.indexOf('*/', at) + 2) || text.length
    else if (text.startsWith('"""', at)) at = text.indexOf('"""', at + 3) + 3
    else if (text[at] === '"') {
      const { text: value, end } = literal(at)
      found.push({ value, start: at, end })
      at = end
    } else at++
  }
  return found
}

/** `已选择 %lld 张` and `已选择 %@ 张` are the same text. */
export const shape = (text) => text.replace(/%(?:\d+\$)?(?:lld|@)/g, '%@').replace(/%%/g, '%')

/** The text of a literal as the tables know it: `已选择 \(count) 张` becomes `已选择 %@ 张`. */
function shapeOfLiteral(text) {
  let result = ''
  for (let at = 0; at < text.length;) {
    if (text.startsWith('\\(', at)) {
      let depth = 1
      at += 2
      while (at < text.length && depth) {
        if (text[at] === '(') depth++
        if (text[at] === ')') depth--
        at++
      }
      result += '%@'
    } else result += text[at++]
  }
  return shape(unescape(result))
}

// The manual brings its own languages. Text that is read from files or typed by people, or that never reaches the interface.
const parsers = /(?:Guide\/Guide|Guide\/GuideText|Models\/LibrarySearch|Services\/SourceRelinking|JNLCore\/FrameLog|JNLCore\/FrameRecord|JNLCore\/ProcessingRecord|JNLCore\/InterfaceLanguage|JNLCore\/WebAlbum|JNLCore\/CubeLUT)\.swift$/
const ignored = [
  /^(?:未知相机|未知镜头)$/, // stored in libraries; shown through L10n.text
  /^关键词:/, // search syntax
  /-帧\\\(/, // stored name of a frame
  /^\\\([^)]*\) \\\([^)]*\) · \\\(L10n/,
]
const byKey = /(?:fallback:\s*|\b\w+\((?:\w+: )?"[\w.+-]*",\s*|\bkey \+ "[\w.]+", fallback \+ |" : "[\w.]+", |\?\? "[\w.]+", )$/
const colours = /^\s*case "\w+",/

/** Chinese text the Mac app looks up by itself: [{ text, place }], text as `shape` writes it. Keyed text is left out. */
export function macTexts() {
  const texts = []
  for (const folder of ['Sources/JNLApp', 'Sources/JNLStudio', 'Sources/JNLCore']) {
    const files = readdirSync(join(root, folder), { recursive: true }).map(String).filter((file) => file.endsWith('.swift')).sort()
    for (const file of files) {
      const path = join(folder, file).replaceAll('\\', '/')
      if (parsers.test(path)) continue
      const text = readFileSync(join(root, path), 'utf8')
      for (const { value, start } of swiftLiterals(text)) {
        if (!han.test(value) || ignored.some((pattern) => pattern.test(value))) continue
        const before = text.slice(text.lastIndexOf('\n', start - 1) + 1, start)
        if (byKey.test(before) && !/L10n\.text\(\s*$/.test(before) || colours.test(before)) continue
        texts.push({ text: shapeOfLiteral(value), place: `${path}:${text.slice(0, start).split('\n').length}` })
      }
    }
  }
  return texts
}
