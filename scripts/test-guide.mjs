import { execFileSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const guide = root + 'docs/guide/'
const files = readdirSync(guide)
const zh = files.filter((file) => file.endsWith('.zh-Hans.md') && !file.startsWith('README'))
const en = files.filter((file) => file.endsWith('.en.md') && !file.startsWith('README'))
if (zh.length < 20 || en.length !== zh.length) throw Error(`Expected paired guide chapters, found ${zh.length}/${en.length}`)
for (const file of zh) {
  const stem = file.slice(0, -'.zh-Hans.md'.length)
  const counterpart = `${stem}.en.md`
  if (!files.includes(counterpart)) throw Error(`Missing English chapter for ${file}`)
  for (const path of [guide + file, guide + counterpart]) {
    const text = readFileSync(path, 'utf8')
    if (!/^# .+/m.test(text) || text.length < 100) throw Error(`Chapter is too short or has no heading: ${path}`)
  }
}
const requiredZh = ['去色罩', '片基', '灰平衡', '冲印台', '黑白', '反转片', '灰尘', '胶卷', '拍摄记录', '相簿', '导出方案', '接触印样', '联机翻拍', '备份', '快捷键', '照片不对劲']
const requiredEn = ['negative', 'film base', 'grey balance', 'printer', 'black and white', 'slides', 'dust', 'rolls', 'film records', 'albums', 'export recipes', 'contact sheets', 'tethered', 'backup', 'keyboard', 'Something looks wrong']
const allZh = zh.map((file) => readFileSync(guide + file, 'utf8')).join('\n')
const allEn = en.map((file) => readFileSync(guide + file, 'utf8')).join('\n').toLowerCase()
for (const phrase of requiredZh) if (!allZh.includes(phrase)) throw Error(`Missing Chinese guide topic: ${phrase}`)
for (const phrase of requiredEn) if (!allEn.includes(phrase.toLowerCase())) throw Error(`Missing English guide topic: ${phrase}`)
execFileSync(process.execPath, [root + 'scripts/generate-guide-tables.mjs', '--check'], { cwd: root, stdio: 'inherit' })
console.log(`guide ok: ${zh.length} bilingual chapters and generated tables are current`)
