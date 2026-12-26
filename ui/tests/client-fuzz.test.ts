import { expect, test, vi } from 'vitest'
import { Client, type Receive, type Request, type Transport } from '../src/bridge/client'

function harness() {
  let receive!: Receive
  const requests: Request[] = []
  const transport: Transport = {
    start: (next) => {
      receive = next
    },
    send: (message) => {
      if (message.kind === 'request') requests.push(message)
    },
  }
  const client = new Client(transport, vi.fn())
  return { client, requests, deliver: (message: Parameters<Receive>[0]) => receive(message) }
}

test('answers 10,000 reordered requests and releases every pending entry', async () => {
  const { client, requests, deliver } = harness()
  const calls = Array.from({ length: 10_000 }, (_, index) =>
    client.invoke('studio.state', {}, `00000000-0000-4000-8000-${index.toString(16).padStart(12, '0')}`),
  )

  for (const request of [...requests].reverse()) {
    deliver({ v: 1, kind: 'response', id: request.id, ok: true, result: {} })
  }
  await expect(Promise.all(calls)).resolves.toHaveLength(10_000)
  const internals = client as unknown as { pending: Map<string, unknown> }
  expect(internals.pending.size).toBe(0)
})

test('removes event sets after 10,000 subscribe and unsubscribe cycles', () => {
  const { client, deliver } = harness()
  const calls = vi.fn()

  for (let index = 0; index < 10_000; index++) {
    const stop = client.on('studio.state', calls)
    stop()
  }

  deliver({ v: 1, kind: 'event', event: 'studio.state', payload: {} })
  expect(calls).not.toHaveBeenCalled()
  const internals = client as unknown as { handlers: Map<string, unknown> }
  expect(internals.handlers.size).toBe(0)
})

test('cancels a shuffled stream of previews without leaving requests behind', async () => {
  let receive!: Receive
  const requests: Request[] = []
  const transport: Transport = {
    start: (next) => {
      receive = next
    },
    send: (message) => {
      if (message.kind !== 'request') return
      requests.push(message)
      if (message.method === 'studio.cancel') {
        queueMicrotask(() => receive({ v: 1, kind: 'response', id: message.id, ok: true, result: null }))
      }
    },
  }
  const client = new Client(transport, vi.fn())
  const stops: (() => void)[] = []
  for (let index = 0; index < 256; index++) {
    const purpose = `thumb${index % 7}`
    const stop = client.preview(
      { assetID: 'asset', renderRevision: 1, purpose, maxDimension: 64, original: false },
      vi.fn(),
      vi.fn(),
    )
    stops.push(stop)
    if (index % 3 === 0) stop()
  }
  for (const stop of stops.reverse()) stop()
  await new Promise<void>((resolve) => setTimeout(resolve, 0))

  const internals = client as unknown as {
    pending: Map<string, unknown>
    frames: Map<string, unknown>
    waiting: Map<string, unknown>
    active: Set<string>
  }
  expect(requests.some((request) => request.method === 'studio.cancel')).toBe(true)
  expect(internals.pending.size).toBe(0)
  expect(internals.frames.size).toBe(0)
  expect(internals.waiting.size).toBe(0)
  expect(internals.active.size).toBe(0)
})
