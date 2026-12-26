import type { Methods, Events, PixelRequest } from './generated/studio'
export type Request = {
  v: 1
  kind: 'request'
  id: string
  method: keyof Methods
  params: Methods[keyof Methods][0]
}
export type EventMessage = { v: 1; kind: 'event'; event: keyof Events; payload: Events[keyof Events] }
export type Pixels = Pick<PixelRequest, 'purpose' | 'revision'> & {
  v: 1
  kind: 'pixels'
  bufferId: string
  width: number
  height: number
  rowBytes: number
  format: 'rgba8' | 'rgba16f'
  colorSpace: 'srgb' | 'display-p3'
}
type Response = { v: 1; kind: 'response'; id: string } & (
  | { ok: true; result: unknown }
  | { ok: false; error: { message: string; code: string; details?: unknown } }
)
export type Receive = (msg: Response | EventMessage | Pixels, data?: ArrayBuffer) => void
export interface Transport {
  start(receive: Receive, fail: (error: Error) => void): void
  send(msg: Request | EventMessage): void
}
export function binaryFrame(data: ArrayBuffer, receive: Receive) {
  const length = new DataView(data).getUint32(0, true)
  const header = JSON.parse(new TextDecoder().decode(new Uint8Array(data, 4, length)))
  if (header.kind !== 'pixels' || header.v !== 1) throw Error('Invalid pixel frame')
  receive(header, data.slice(length + 4))
}
export function upload(canvas: HTMLCanvasElement, frame: Pixels, data: ArrayBuffer) {
  const { width, height, format, colorSpace, rowBytes } = frame
  const stride = width * (format === 'rgba8' ? 4 : 8)
  if (
    ![width, height, rowBytes].every(Number.isSafeInteger) ||
    width <= 0 ||
    height <= 0 ||
    rowBytes < stride ||
    rowBytes * height > data.byteLength
  )
    throw Error('Invalid pixel dimensions')
  let bytes = new Uint8Array(data, 0, rowBytes * height)
  if (stride !== rowBytes) {
    const packed = new Uint8Array(stride * height)
    for (let i = 0; i < height; i++)
      packed.set(bytes.subarray(i * rowBytes, i * rowBytes + stride), i * stride)
    bytes = packed
  }
  if (canvas.width !== width) canvas.width = width
  if (canvas.height !== height) canvas.height = height
  const ctx = canvas.getContext('2d', { colorSpace })
  if (!ctx) throw Error('Canvas unavailable')
  const pixels =
    format === 'rgba8'
      ? new ImageData(new Uint8ClampedArray(bytes.buffer, 0, stride * height), width, height, { colorSpace })
      : new (ImageData as unknown as new (
          pixels: Float16Array,
          w: number,
          h: number,
          options: { colorSpace: string; pixelFormat: string },
        ) => ImageData)(new Float16Array(bytes.buffer, 0, (stride * height) / 2), width, height, {
          colorSpace,
          pixelFormat: 'rgba-float16',
        })
  ctx.putImageData(pixels, 0, 0)
}
export class Client {
  private pending = new Map<string, { resolve: (r: unknown) => void; reject: (e: Error) => void }>()
  private handlers = new Map<string, Set<(p: never) => void>>()
  private frames = new Map<
    string,
    {
      id: string
      revision: number
      download?: AbortController
      bufferId?: string
      draw: (p: Pixels, b: ArrayBuffer) => void
      reject: (e: Error) => void
    }
  >()
  private revision = 0
  private urlFallback = false
  private active = new Set<string>()
  private waiting = new Map<string, () => void>()
  usePixelURLs(enabled: boolean) {
    this.urlFallback = enabled
  }
  private pump() {
    // Leave capacity for in-flight cancellation and prioritize the canvas
    // over a scrolling contact sheet. Shared buffers never enter this queue.
    while (this.active.size < 6 && this.waiting.size) {
      const [id, start] = this.waiting.entries().next().value!
      this.waiting.delete(id)
      this.active.add(id)
      start()
    }
  }
  private finish(id: string) {
    if (this.active.delete(id)) this.pump()
  }
  private release(bufferId: string) {
    this.emit('ui.releasePixels', { bufferId })
  }
  constructor(
    private transport: Transport,
    private report: (error: Error) => void,
  ) {
    transport.start(this.receive, (error) => {
      this.pending.forEach((p) => p.reject(error))
      this.pending.clear()
      this.waiting.clear()
      this.active.clear()
      this.frames.forEach((p) => {
        p.download?.abort()
        p.reject(error)
      })
      this.frames.clear()
      report(error)
    })
  }
  private receive: Receive = (message, data) => {
    if (message.v !== 1) return this.report(Error('Unsupported bridge version'))
    if (message.kind === 'response') {
      const p = this.pending.get(message.id)
      this.pending.delete(message.id)
      if (message.ok) p?.resolve(message.result)
      else p?.reject(Object.assign(Error(message.error.message), message.error))
    } else if (message.kind === 'event') {
      this.handlers.get(message.event)?.forEach((cb) => cb(message.payload as never))
    } else {
      const f = this.frames.get(message.purpose)
      if (f?.revision !== message.revision) {
        if (!data) this.release(message.bufferId)
        return
      }
      if (!data) {
        f.bufferId = message.bufferId
        f.download = new AbortController()
        fetch('https://pixels.jnl.local/' + encodeURIComponent(message.bufferId), {
          signal: f.download.signal,
        })
          .then((r) => {
            if (!r.ok) throw Error(r.statusText)
            return r.arrayBuffer()
          })
          .then((b) => this.receive(message, b))
          .catch((error) => {
            if (this.frames.get(message.purpose) !== f) return
            this.release(message.bufferId)
            this.frames.delete(message.purpose)
            this.finish(f.id)
            f.reject(error)
          })
        return
      }
      this.frames.delete(message.purpose)
      this.finish(f.id)
      try {
        f.draw(message, data)
      } catch (error) {
        f.reject(error as Error)
      }
    }
  }
  on<K extends keyof Events>(event: K, cb: (payload: Events[K]) => void) {
    const set = this.handlers.get(event) ?? new Set()
    set.add(cb)
    this.handlers.set(event, set)
    return () => {
      set.delete(cb)
      if (!set.size && this.handlers.get(event) === set) this.handlers.delete(event)
    }
  }
  emit<K extends keyof Events>(event: K, payload: Events[K]) {
    this.transport.send({ v: 1, kind: 'event', event, payload })
  }
  invoke<M extends keyof Methods>(
    method: M,
    params: Methods[M][0],
    id: string = crypto.randomUUID(),
  ): Promise<Methods[M][1]> {
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (r: unknown) => void, reject })
      try {
        this.transport.send({ v: 1, kind: 'request', method, params, id })
      } catch (e) {
        this.pending.delete(id)
        reject(e)
      }
    })
  }
  preview(
    params: Omit<PixelRequest, 'revision'>,
    draw: (p: Pixels, b: ArrayBuffer) => void,
    reject = this.report,
  ) {
    const { purpose } = params,
      id = crypto.randomUUID(),
      revision = ++this.revision
    const cancel = () => {
      const old = this.frames.get(purpose)
      if (!old) return
      this.frames.delete(purpose)
      if (this.waiting.delete(old.id)) return
      if (old.bufferId) this.release(old.bufferId)
      old.download?.abort()
      this.pending.get(old.id)?.resolve(undefined)
      this.pending.delete(old.id)
      this.invoke('studio.cancel', { id: old.id }).catch(this.report).finally(() => this.finish(old.id))
    }
    cancel()
    this.frames.set(purpose, { id, revision, draw, reject })
    const start = () => this.invoke('studio.preview', { ...params, revision }, id).catch((error) => {
      this.finish(id)
      if (this.frames.get(purpose)?.id === id) {
        this.frames.delete(purpose)
        // A replacement or undo can retire an asset before the next
        // coalesced state unmounts its tile. Still surface render errors.
        if (error.code !== 'cancelled') reject(error)
      }
    })
    // Shared buffers are cheap to hand over, but the decode and canvas work
    // behind a scrolling contact sheet still is not. Keep thumbnail work in
    // the same six-request lane as URL fallback so leafing through a large
    // library cannot create one in-flight frame per visible cell.
    if (this.urlFallback || /^(thumb|presetThumb)/.test(purpose)) {
      if (/^(thumb|presetThumb)/.test(purpose)) this.waiting.set(id, start)
      else this.waiting = new Map([[id, start], ...this.waiting])
      this.pump()
    } else void start()
    return () => {
      if (this.frames.get(purpose)?.id === id) cancel()
    }
  }
}
