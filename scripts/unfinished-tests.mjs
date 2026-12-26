// Names the tests of a run that began and never ended, from the file written by
// swift test --event-stream-output-path. On Windows the ordinary output of a
// run that hangs is lost, because it only arrives when the process ends.
import { existsSync, readFileSync } from 'node:fs'

const file = process.argv[2]
if (!file || !existsSync(file)) {
  console.log('No test events were recorded.')
  process.exit(0)
}
const open = new Map()
let ended = 0
for (const line of readFileSync(file, 'utf8').split('\n')) {
  let event
  try {
    event = JSON.parse(line)
  } catch {
    continue
  }
  const { kind, testID } = event.payload ?? {}
  if (event.kind !== 'event' || !testID) continue
  if (kind === 'testStarted') open.set(testID, event.payload.instant?.since1970 ?? 0)
  if (kind === 'testEnded' || kind === 'testSkipped') {
    open.delete(testID)
    ended += 1
  }
}
console.log(`${ended} tests and suites ended, ${open.size} did not:`)
for (const [id, start] of [...open].sort((a, b) => a[1] - b[1])) console.log(`  ${id}`)
