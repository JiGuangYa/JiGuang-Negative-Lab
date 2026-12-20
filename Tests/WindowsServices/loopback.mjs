import { createServer } from 'node:http'
import { readFileSync, existsSync, writeFileSync } from 'node:fs'
import { spawn } from 'node:child_process'
import { join } from 'node:path'
import { once } from 'node:events'
import { makeFeed } from '../../packaging/windows/feed.mjs'

const [installer, probe, installed, build, work, action = 'stage'] = process.argv.slice(2)
if (!existsSync(installed) || !existsSync(installer)) throw Error('Install the earlier test package first')
const { manifest, key } = makeFeed(installer, join(work, 'feed'), { test: true, notes: '本地测试' })
const data = readFileSync(join(work, 'feed', manifest.archive))
let mode, interrupted, resumed
const server = createServer((request, response) => {
  if (request.url === '/update.json') {
    const entry = JSON.parse(readFileSync(join(work, 'feed', 'update.json')))
    if (mode === 'bad-sha') entry.sha256 = '0'.repeat(64)
    if (mode === 'bad-signature') entry.signature = Buffer.alloc(64).toString('base64')
    response.end(JSON.stringify(entry))
  } else if (request.url === '/' + manifest.archive) {
    const start = Number(request.headers.range?.match(/^bytes=(\d+)-$/)?.[1] || 0)
    response.setHeader('Content-Length', data.length - start)
    if (start) {
      response.statusCode = 206
      response.setHeader('Content-Range', 'bytes ' + start + '-' + (data.length - 1) + '/' + data.length)
      resumed = true
    }
    if (!interrupted) {
      interrupted = true
      response.write(data.subarray(0, 262144), () => setTimeout(() => response.destroy(), 100))
    } else response.end(data.subarray(start))
  } else { response.writeHead(404); response.end() }
})
server.listen(0, '127.0.0.1')
await once(server, 'listening')
try {
  // On CI the installed and staged PE versions match, so restartToUpdate
  // correctly takes the already-superseded path. Test pre-launch tamper
  // rejection during the two-version console lifecycle instead.
  const cases = ['bad-sha', 'bad-signature']
  if (action === 'install') cases.push('tamper')
  for (mode of [...cases, action]) {
    interrupted = resumed = false
    let active
    if (mode === 'install') {
      active = spawn(installed, ['--self-test'], { windowsHide: true, stdio: 'ignore' })
      await once(active, 'spawn')
    }
    const child = spawn(probe, [String(server.address().port), key, installed, build, work, mode],
      { stdio: 'inherit', windowsHide: true })
    const completed = once(child, 'exit')
    if (active) {
      const old = once(active, 'exit')
      while (!existsSync(join(work, 'quit-requested')) && child.exitCode === null && active.exitCode === null)
        await new Promise(resolve => setTimeout(resolve, 50))
      const overlapping = active.exitCode === null && child.exitCode === null
      const [oldCode] = await old
      writeFileSync(join(work, 'closed'), '')
      if (!overlapping || oldCode !== 0) throw Error('Old app overlap=' + overlapping + ', exit=' + oldCode)
      console.log('Old app was running at update launch and shut down cleanly')
    }
    const [code] = await completed
    if (code !== 0 || !resumed) throw Error('Update ' + mode + ' failed, exit=' + code + ' resumed=' + resumed)
    console.log('Loopback', mode, 'passed with HTTP 206 resume')
  }
} finally { server.close() }
