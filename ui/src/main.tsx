import './design/glass.css'
import {createRoot} from 'react-dom/client'
import {useEffect} from 'react'
import {Workspace,quit} from './Workspace'
import {language,t} from './i18n'
import {command,connect,receive,useUI,fail,client} from './store'
import {Client,type Transport} from './bridge/client'
import {socket,webview} from './bridge/transports'
import {mock} from './mock/studio'

const q=new URLSearchParams(location.search),host=window.chrome?.webview,root=document.documentElement
root.lang=language
root.dataset.host=String(!!host)
const react=createRoot(document.getElementById('root')!)
let dark=matchMedia('(prefers-color-scheme: dark)').matches,contrast=false
async function start(){
 const studio=mock(q)
 const port=Number(q.get('port'))
 let transport:Transport=studio
 if(host){
  const native=webview(host)
  let demo=q.get('mock')==='1'
  transport={start(receive,fail){native.start(receive,fail);studio.start(receive,fail)},send(m){
   if(demo&&m.kind==='request'&&m.method!=='studio.hello'&&m.method!=='host.badge'&&m.method!=='host.setTheme')studio.send(m)
   else native.send(m)
  }}
  const c=new Client(transport,fail)
  if(!demo){const hello=await c.invoke('studio.hello',{});demo=!hello.capabilities.studio}
  connect(c)
 }else connect(new Client(port&&!q.has('mock')?socket(port):transport,fail))
 const files=({paths}:{paths:string[]})=>{void command({type:'import',paths})}
 client.on('host.openRequested',files);client.on('host.filesDropped',files);client.on('host.closeRequested',quit)
 client.on('host.themeChanged',e=>{
  dark=e.dark;contrast=!!e.highContrast
  if(e.accent&&/^#[0-9a-f]{6}$/i.test(e.accent))root.style.setProperty('--host',e.accent)
  root.dataset.motion=e.reducedMotion?'off':'on'
  root.dataset.transparency=e.reducedTransparency?'off':'on'
  theme()
 })
 receive(await client.invoke('studio.state',{}))
 react.render(<App/>)
}
function theme(){
 const mode=root.dataset.mode
 root.dataset.theme=contrast?'contrast':mode==='system'?(dark?'dark':'light'):mode
}
function App(){
 const mode=useUI(s=>s.state.preferences.appearance)
 useEffect(()=>{
  root.dataset.mode=mode;theme()
  const mq=matchMedia('(prefers-color-scheme: dark)')
  const update=()=>{dark=mq.matches;theme()}
  mq.addEventListener('change',update)
  if(host)void client.invoke('host.setTheme',{mode:mode==='contrast'?'dark':mode}).catch(fail)
  return ()=>mq.removeEventListener('change',update)
 },[mode])
 useEffect(()=>{
  requestAnimationFrame(()=>requestAnimationFrame(()=>client.emit('ui.ready',{})))
 },[])
 return <Workspace/>
}
start().catch(e=>react.render(<main role="alert"><h1>{t('workspace.alert')}</h1><p>{String(e)}</p></main>))
