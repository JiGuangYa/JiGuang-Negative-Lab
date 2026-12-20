import {useRef,useLayoutEffect,useState,type CSSProperties,type ReactNode,type ComponentProps,type PointerEvent} from 'react'
import {createPortal} from 'react-dom'
import {Dismiss20Regular,Star20Filled,Star20Regular} from '@fluentui/react-icons'
import {t} from '../i18n'
import {labels} from '../bridge/generated/spec'
import type {TonalColorAdjustment} from '../bridge/generated/studio'
import s from './Controls.module.css'
type Feature={'data-feature'?:string}
export function B({children,icon,label,primary=false,active,...props}:ComponentProps<'button'>&Feature&{icon?:ReactNode;label?:string;primary?:boolean;active?:boolean}){
 const title=label??(props['data-feature']?t(props['data-feature']):undefined)
 return <button type="button" title={title} aria-label={title} aria-pressed={active} className={primary?'primary':icon&&!children?'ghost icon':''} {...props}>{icon}{children??(!icon&&title)}</button>
}
export function Tabs({options,value,change,label}: {options:string[];value:string;change:(key:string)=>void;label:string}){
 return <div role="tablist" className={s.tabs} aria-label={t(label)} onKeyDown={e=>{
 if(['ArrowLeft','ArrowRight'].includes(e.key)){e.stopPropagation();let i=(options.indexOf(value)+(e.key==='ArrowLeft'?-1:1)+options.length)%options.length;change(options[i]);(e.currentTarget.children[i] as HTMLElement).focus()}
 }}>{options.map(k=><button type="button" role="tab" key={k} data-feature={k} aria-selected={value===k} tabIndex={value===k?0:-1} onClick={()=>change(k)}>{t(k)}</button>)}</div>
}
export function Check(p:Feature&{value:boolean;change:(value:boolean)=>void;label?:string;box?:boolean;disabled?:boolean}){
 return <label className={s.check} data-feature={p['data-feature']}>{p.label??t(p['data-feature']!)}<input type="checkbox" role={p.box?undefined:'switch'} checked={p.value} disabled={p.disabled} onChange={e=>p.change(e.target.checked)}/></label>
}
export function Pick<T extends string>(p:Feature&{value:T;options:readonly T[];change:(v:T)=>void;format?:(v:T)=>string;label?:string;compact?:boolean;disabled?:boolean}){
 const label=p.label??t(p['data-feature']!)
 const select=<select data-feature={p['data-feature']} aria-label={label} disabled={p.disabled} value={p.value} onChange={e=>p.change(e.target.value as T)}>{p.options.map(k=><option value={k} key={k}>{p.format?p.format(k):t(k)}</option>)}</select>
 return p.compact?select:<label className="row"><span className="grow">{label}</span>{select}</label>
}
export const clamp=(x:number,min=0,max=1)=>Math.min(max,Math.max(min,x))
type SliderProps=Feature&{value:number;change:(v:number,group?:string)=>void;range?:readonly [number,number,number];reset?:number;label?:string;track?:string}
export function Slider(p:SliderProps){
 const [min,max,step]=p.range??[0,1,.01],label=p.label??t(p['data-feature']!)
 const group=useRef<string|undefined>(undefined)
 const [draft,setDraft]=useState<string>()
 const v=Number(p.value.toFixed(4))
 const set=(n:number)=>p.change(Number(clamp(n,min,max).toFixed(5)),group.current)
 function commit(){if(draft?.trim()&&Number.isFinite(+draft))set(+draft);setDraft(undefined)}
 return <div className={s.slider} data-feature={p['data-feature']} onDoubleClick={e=>{if((e.target as HTMLInputElement).type!=='number')set(p.reset??clamp(0,min,max))}}>
 <span title={label}>{label}</span>
 <input type="range" min={min} max={max} step={step/10} value={v} aria-label={label}
  style={{'--fill':100*(v-min)/(max-min)+'%','--track':p.track} as CSSProperties}
  onPointerDown={()=>group.current=crypto.randomUUID()} onLostPointerCapture={()=>group.current=undefined} onPointerUp={()=>group.current=undefined}
  onKeyDown={e=>{
   if(e.key.startsWith('Arrow')){e.preventDefault();e.stopPropagation();set(v+(['ArrowUp','ArrowRight'].includes(e.key)?1:-1)*step*((e.altKey||e.shiftKey)?.1:1))}
  }}
  onChange={e=>set(+e.target.value)}/>
 <input type="number" step={step} min={min} max={max} aria-label={t('value',label)} value={draft??v} onChange={e=>setDraft(e.target.value)} onBlur={commit} onKeyDown={e=>{if(e.key==='Enter'){e.preventDefault();e.currentTarget.blur()}if(e.key==='Escape'){e.stopPropagation();setDraft(undefined)}}}/>
 </div>
}
export function Sheet({title,children,footer,close,width=520,'data-feature':feature,onEnter}:{title:string;children:ReactNode;footer?:ReactNode;close:()=>void;width?:number;onEnter?:()=>void}&Feature){
 const ref=useRef<HTMLDialogElement>(null)
 useLayoutEffect(()=>{const d=ref.current!;d.showModal();d.querySelector<HTMLInputElement>('input[type=text],input[type=search]')?.focus();return ()=>d.close()},[])
 return createPortal(<dialog ref={ref} style={{width}} aria-label={title} data-feature={feature} onCancel={e=>{e.preventDefault();close()}} onKeyDown={e=>{if(e.key==='Enter'&&!e.defaultPrevented&&!['BUTTON','SELECT'].includes((e.target as HTMLElement).tagName)){e.preventDefault();onEnter?.()}}}>
 <header><h1 className="grow">{title}</h1><B icon={<Dismiss20Regular/>} label={t('close')} onClick={close}/></header>
 <div className={s.body}>{children}</div>{footer&&<footer>{footer}</footer>}</dialog>,document.body)
}
export type Position={x:number;y:number}
export const below=(el:HTMLElement)=>{const {left,bottom}=el.getBoundingClientRect();return {x:left,y:bottom+4}}
export function Menu({point,children,close,'data-feature':feature}:Feature&{point:Position;children:ReactNode;close:()=>void}){
 const ref=useRef<HTMLDivElement>(null)
 useLayoutEffect(()=>{
  const el=ref.current!,old=document.activeElement as HTMLElement
  const place=()=>{el.style.left=clamp(point.x,6,innerWidth-el.offsetWidth-6)+'px';el.style.top=clamp(point.y,6,innerHeight-el.offsetHeight-6)+'px'}
  place();el.querySelector<HTMLElement>('button:enabled,select,input')?.focus()
  const outside=(e:Event)=>{if(!el.contains(e.target as Node))close()}
  document.addEventListener('pointerdown',outside,true)
  return ()=>{document.removeEventListener('pointerdown',outside,true);if(el.contains(document.activeElement))old?.focus({preventScroll:true})}
 },[point])
 return createPortal(<div data-feature={feature} className={'floating '+s.menu} ref={ref} onClick={e=>{if((e.target as Element).closest('button'))close()}} onKeyDown={e=>{
  e.stopPropagation()
  if(['Escape','Tab'].includes(e.key))close()
  if(e.target instanceof HTMLButtonElement&&['ArrowDown','ArrowUp'].includes(e.key)){
   e.preventDefault();const buttons=[...e.currentTarget.querySelectorAll<HTMLButtonElement>('button:enabled')]
   buttons[(buttons.indexOf(e.target)+(e.key==='ArrowUp'?-1:1)+buttons.length)%buttons.length].focus()
  }
 }}>{children}</div>,document.body)
}
export function Badge({children}: {children:ReactNode}){return <span className={s.badge}>{children}</span>}
export function Dot({n}:{n:number}){return <i className={s.dot} style={{background:['transparent','#fa676b','#ff9446','#f3cb49','#54ce89','#6ca5ff','#c989fa'][n],borderColor:n?undefined:'var(--dim)'}}/>}
export function Rating(p:Feature&{value:number;change:(n:number)=>void}){
 return <div className={s.rate} data-feature={p['data-feature']}>{[1,2,3,4,5].map(n=><B key={n} label={t('stars',n)} style={{color:p.value>=n?'var(--stars)':'var(--dim)'}} onClick={()=>p.change(n===p.value?0:n)} icon={p.value>=n?<Star20Filled/>:<Star20Regular/>}/>)}</div>
}
export function Colors(p:Feature&{value:number;change:(n:number)=>void}){
 return <div className={s.colors} data-feature={p['data-feature']}>{labels.map((l,n)=><B key={n} label={t(l)} active={p.value===n} onClick={()=>p.change(n)}><Dot n={n}/></B>)}</div>
}
export function Wheel(p:Feature&{value:TonalColorAdjustment;change:(v:TonalColorAdjustment,g?:string)=>void;select:()=>void;active:boolean}){
 const {hueDegrees:h,amount:r}=p.value,angle=h*Math.PI/180
 const group=useRef('')
 const drag=(e:PointerEvent)=>{
  const rect=e.currentTarget.getBoundingClientRect(),x=(e.clientX-rect.left)/rect.width*2-1,y=1-(e.clientY-rect.top)/rect.height*2
  p.change({hueDegrees:(Math.atan2(y,x)*180/Math.PI+360)%360,amount:clamp(Math.hypot(x,y))},group.current)
 }
 return <div style={{textAlign:'center',flex:1}} className="stack"><button data-feature={p['data-feature']} aria-label={t(p['data-feature']!)} className={s.wheel} onKeyDown={e=>{if(e.key.startsWith('Arrow')){e.stopPropagation();p.change({hueDegrees:(h+(e.key==='ArrowLeft'?-1:e.key==='ArrowRight'?1:0)+360)%360,amount:clamp(r+(e.key==='ArrowUp'?.01:e.key==='ArrowDown'?-.01:0))})}}}
 onPointerDown={e=>{group.current=crypto.randomUUID();e.currentTarget.setPointerCapture(e.pointerId);p.select();drag(e)}}
 onPointerMove={e=>{if(e.currentTarget.hasPointerCapture(e.pointerId))drag(e)}} onDoubleClick={()=>p.change({hueDegrees:0,amount:0})}>
 <i style={{left:50+Math.cos(angle)*r*47+'%',top:50-Math.sin(angle)*r*47+'%'}}/></button>
 <small className={p.active?'accent':''}>{t(p['data-feature']!)}</small></div>
}
