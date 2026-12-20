import { binaryFrame, type Transport } from './client'
interface WebView {
  postMessage(message: unknown): void
  addEventListener(type: 'message', cb: (event: MessageEvent) => void): void
  addEventListener(
    type: 'sharedbufferreceived',
    cb: (event: { additionalData: unknown; getBuffer(): ArrayBuffer }) => void,
  ): void
  releaseBuffer(buffer: ArrayBuffer): void
}
declare global {
  interface Window {
    chrome?: { webview?: WebView }
  }
}
function parse(value: unknown) {
  return typeof value === 'string' ? JSON.parse(value) : value
}
export function webview(host: WebView): Transport {
  return {
    send: (m) => host.postMessage(m),
    start(receive, fail) {
      host.addEventListener('message', (event) => {
        try {
          receive(parse(event.data))
        } catch (e) {
          fail(e as Error)
        }
      })
      host.addEventListener('sharedbufferreceived', (event) => {
        const buffer = event.getBuffer()
        try {
          receive(parse(event.additionalData), buffer)
        } catch (e) {
          fail(e as Error)
        } finally {
          host.releaseBuffer(buffer)
        }
      })
    },
  }
}
export function socket(port: number): Transport {
  const ws = new WebSocket('ws://127.0.0.1:' + port + '/bridge')
  ws.binaryType = 'arraybuffer'
  const queue: string[] = []
  return {
    send(m) {
      if (ws.readyState === WebSocket.CONNECTING) queue.push(JSON.stringify(m))
      else if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(m))
      else throw Error('Bridge closed')
    },
    start(receive, fail) {
      ws.onopen = () => queue.splice(0).forEach((msg) => ws.send(msg))
      ws.onclose = () => fail(Error('Studio disconnected'))
      ws.onmessage = ({ data }) => {
        try {
          if (typeof data === 'string') receive(JSON.parse(data))
          else binaryFrame(data, receive)
        } catch (e) {
          fail(e as Error)
        }
      }
    },
  }
}
