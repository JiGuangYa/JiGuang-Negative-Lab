import { readFileSync, readdirSync, existsSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
process.chdir(fileURLToPath(new URL('../', import.meta.url)))
const args = new Set(process.argv.slice(2))
const strict = args.has('--strict'),
  windowsOnly = args.has('--windows-only')
const features = JSON.parse(readFileSync('parity/features.json', 'utf8'))
if (!Array.isArray(features) || !features.length) throw Error('Expected a nonempty feature array')
const files = new Map()
function read(path) {
  if (!files.has(path)) files.set(path, readFileSync(path, 'utf8'))
  return files.get(path)
}
function* walk(dir, re) {
  if (!existsSync(dir)) return
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const path = dir + '/' + entry.name
    if (entry.isDirectory()) yield* walk(path, re)
    else if (re.test(path)) yield path
  }
}
const ids = new Set(),
  errors = [],
  gaps = []
for (const f of features) {
  if (!/^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$/.test(f.id) || ids.has(f.id) || !f.id.startsWith(f.area + '.'))
    errors.push('Invalid or duplicate id: ' + f.id)
  ids.add(f.id)
  for (const key of [
    'titleZh',
    'titleEn',
    'area',
    'mac',
    ...('windowsEquivalent' in f ? ['windowsEquivalent'] : []),
  ])
    if (typeof f[key] !== 'string' || !f[key].trim()) errors.push(f.id + ' missing ' + key)
  if (!Array.isArray(f.tests) || !f.tests.length) gaps.push(f.id + ' missing tests')
  else
    for (const test of f.tests) {
      if (
        !/^(ui\/(e2e|e2e-real|src|tests)\/|Tests\/)[\w./-]+$/.test(test) ||
        test.includes('..') ||
        !existsSync(test) ||
        !/\b(test|it|describe)\s*[(.]|@Test/.test(read(test))
      )
        gaps.push(f.id + ' missing test ' + test)
    }
}
for (const platform of ['windows', 'mac']) {
  const win = platform === 'windows'
  const markers = new Map()
  const pattern = win
    ? /\bdata-feature\s*=\s*["']([^"']+)["']/g
    : /\.jnlFeature\(\s*"([^"]+)"\s*\)|\/\/\s*jnl-feature:\s*(\S+)/g
  for (const path of walk(win ? 'ui/src' : 'Sources/JNLApp', win ? /\.[jt]sx?$/ : /\.swift$/)) {
    if (/\.(spec|test)\./.test(path)) continue
    const content = win ? read(path).replace(/\/\*[\s\S]*?\*\/|^\s*\/\/.*$/gm, '') : read(path)
    for (const m of content.matchAll(pattern)) {
      const id = m[1] || m[2]
      if (!ids.has(id)) errors.push(path + ' unknown ' + id)
      if (!markers.has(id)) markers.set(id, new Set())
      markers.get(id).add(path)
    }
  }
  let covered = 0
  for (const f of features) {
    const [path, symbol] = (f[platform] || '').split('#')
    const valid =
      path.startsWith(win ? 'ui/src/' : 'Sources/JNLApp/') &&
      !path.includes('..') &&
      existsSync(path) &&
      symbol &&
      read(path).includes(symbol)
    if (!valid || !markers.get(f.id)?.has(path)) {
      if (win || !windowsOnly || !valid)
        gaps.push(f.id + ' missing ' + platform + (valid ? ' marker' : ' implementation') + ' ' + path)
    } else covered++
  }
  console.log(platform + ' ' + covered + '/' + ids.size)
}
if (args.has('--report') || strict) for (const issue of gaps) console.warn(issue)
for (const issue of errors) console.error(issue)
if (errors.length || (strict && gaps.length)) process.exitCode = 1
