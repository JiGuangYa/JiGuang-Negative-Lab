import './design/glass.css'
import { readableAccent } from './design/accent'
import { createRoot } from 'react-dom/client'
import { useEffect, useLayoutEffect } from 'react'
import { execute } from './commands'
import { Workspace, quit } from './Workspace'
import { language, t } from './i18n'
import { command, connect, receive, ui, useUI, fail, client } from './store'
import { Client, type Transport } from './bridge/client'
import { socket, webview } from './bridge/transports'
import { mock } from './mock/studio'

const q = new URLSearchParams(location.search),
  host = window.chrome?.webview,
  root = document.documentElement
root.lang = language
document.title = t('app')
root.dataset.host = String(!!host)
const react = createRoot(document.getElementById('root')!)
let hostAccent = ''
let dark = matchMedia('(prefers-color-scheme: dark)').matches,
  contrast = false
async function start() {
  const port = Number(q.get('port'))
  if (host) {
    let studio: Transport | undefined
    const native = webview(host)
    let demo = q.get('mock') === '1'
    let startDemo: () => Transport
    const transport: Transport = {
      start(receive, fail) {
        native.start(receive, fail)
        startDemo = () => {
          const local = mock(q)
          local.start(receive, fail)
          return local
        }
      },
      send(m) {
        if (
          demo &&
          m.kind === 'request' &&
          !['studio.hello', 'host.badge', 'host.setTheme', 'host.close'].includes(m.method)
        ) {
          studio ??= startDemo()
          studio.send(m)
        } else native.send(m)
      },
    }
    const c = new Client(transport, fail)
    if (!demo) {
      const hello = await c.invoke('studio.hello', {})
      c.usePixelURLs(hello.capabilities.pixelURL && !hello.capabilities.sharedBuffers)
      demo = !hello.capabilities.studio
    }
    connect(c)
  } else connect(new Client(port && !q.has('mock') ? socket(port) : mock(q), fail))
  const files = ({ paths }: { paths: string[] }) => {
    void command({ type: 'import', paths })
  }
  client.on('host.openRequested', files)
  client.on('host.filesDropped', files)
  client.on('host.closeRequested', quit)
  client.on('host.themeChanged', (e) => {
    dark = e.dark
    contrast = !!e.highContrast
    hostAccent = e.accent ?? ''
    root.dataset.motion = e.reducedMotion ? 'off' : 'on'
    root.dataset.transparency = e.reducedTransparency ? 'off' : 'on'
    theme()
  })
  const state = await client.invoke('studio.state', {})
  receive(state)
  // Only the explicitly requested simulator accepts QA presentation
  // scenarios. No desktop automation or access to a real Studio is needed.
  if (q.get('mock') === '1') {
    if (q.has('zoom')) execute('preview.zoom')
    if (q.has('color')) ui({ tab: 'color' })
    if (q.has('crop')) execute('inspector.frame.crop')
    if (q.has('mask')) execute('inspector.local.add')
    if (q.has('palette')) execute('palette')
    if (q.has('split') && state.filteredAssets[6]) {
      await command({ type: 'select', mode: 'single', id: state.filteredAssets[6] })
      execute('inspector.frame.split')
    }
    if (q.has('queue')) {
      await command({
        type: 'export',
        ids: state.filteredAssets.slice(0, 4),
        folder: state.exportDestinationFolder,
        recipe: state.exportRecipe,
      })
      execute('queue.show')
    }
    if (q.has('settings')) execute('shell.settings')
    if (q.has('export')) execute('export.setup')
  }
  react.render(<App />)
}
function theme() {
  const mode = root.dataset.mode
  root.dataset.theme = contrast ? 'contrast' : mode === 'system' ? (dark ? 'dark' : 'light') : mode
  const accent = readableAccent(hostAccent, root.dataset.theme === 'light')
  if (accent) root.style.setProperty('--host', accent)
  else root.style.removeProperty('--host')
}
function App() {
  const mode = useUI((s) => s.state.preferences.appearance)
  useLayoutEffect(() => {
    root.dataset.mode = mode
    theme()
    const mq = matchMedia('(prefers-color-scheme: dark)')
    const update = () => {
      dark = mq.matches
      theme()
    }
    mq.addEventListener('change', update)
    if (host) void client.invoke('host.setTheme', { mode: mode === 'contrast' ? 'dark' : mode }).catch(fail)
    return () => mq.removeEventListener('change', update)
  }, [mode])
  useEffect(() => {
    requestAnimationFrame(() => requestAnimationFrame(() => client.emit('ui.ready', {})))
  }, [])
  return <Workspace />
}
start().catch((e) =>
  react.render(
    <main role="alert">
      <h1>{t('workspace.alert')}</h1>
      <p>{String(e)}</p>
    </main>,
  ),
)
