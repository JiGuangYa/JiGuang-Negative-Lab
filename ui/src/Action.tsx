import type {ComponentProps} from 'react'
import {B} from './design/Controls'
import {execute,can,shortcuts,keyTitle} from './commands'
import {t} from './i18n'
export function Action(p:ComponentProps<typeof B>&{menu?:boolean}){
 const {menu,...props}=p,id=props['data-feature']!
 const key=Object.keys(shortcuts).find(k=>shortcuts[k]===id)
 const label=props.label??t(id)
 return <B label={label} disabled={!can(id)} onClick={()=>execute(id)} {...props} title={label+(key?'  '+keyTitle(key):'')}>{menu?<>{label}{key&&<kbd>{keyTitle(key)}</kbd>}</>:props.children}</B>
}

