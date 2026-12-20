import type { FullResult, Reporter, TestCase, TestResult } from '@playwright/test/reporter'
import { readFileSync } from 'node:fs'

const inventory: { id: string }[] = JSON.parse(
  readFileSync(new URL('../../parity/features.json', import.meta.url), 'utf8'),
)

export default class FeatureCoverage implements Reporter {
  private seen = new Set<string>()

  onTestEnd(_test: TestCase, result: TestResult) {
    if (result.status !== 'passed') return
    for (const a of result.attachments) {
      if (a.name !== 'features' || !a.body) continue
      for (const id of JSON.parse(a.body.toString())) this.seen.add(id)
    }
  }

  async onEnd(result: FullResult) {
    const missing = inventory.map((f) => f.id).filter((id) => !this.seen.has(id))
    console.log(
      `${process.platform === 'win32' ? 'Windows' : 'Devhost'} DOM coverage ${inventory.length - missing.length}/${inventory.length}`,
    )
    if (missing.length) {
      console.error('Unreached features', missing.join(', '))
      if (result.status === 'passed') return { status: 'failed' as const }
    }
  }
}
