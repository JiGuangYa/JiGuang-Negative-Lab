// Run on both machines. Validate existing caches too, before using any sample.
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const cache = fileURLToPath(new URL('../.fixture-cache/e/', import.meta.url))
const inputs = JSON.parse(readFileSync(new URL('raw.json', import.meta.url), 'utf8'))
mkdirSync(cache, { recursive: true })
for (const { name, url, sha256, camera } of inputs) {
  const target = join(cache, name)
  const checksum = path => createHash('sha256').update(readFileSync(path)).digest('hex')
  if (!existsSync(target)) {
    const part = target + '.' + process.pid + '.part'
    try {
      execFileSync(process.platform === 'win32' ? 'curl.exe' : 'curl',
        ['--proto', '=https', '--fail', '--location', '--retry', '3', '--output', part, url], { stdio: 'inherit' })
      if (checksum(part) !== sha256) throw Error('Invalid download for ' + name)
      renameSync(part, target)
    } finally { rmSync(part, { force: true }) }
  }
  if (checksum(target) !== sha256) throw Error('Invalid cached file ' + target)
  console.log(camera, name, sha256)
}
