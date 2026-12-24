import type { ComponentProps } from 'react'
import { B } from './design/Controls'
import { execute, can, shortcuts, keyTitle } from './commands'
import { useUI } from './store'
import { t } from './i18n'
export function Action(p: ComponentProps<typeof B> & { menu?: boolean }) {
  const { menu, ...props } = p,
    id = props['data-feature']!
  const enabled = useUI(() => can(id))
  const key = useUI(() => Object.keys(shortcuts).find((k) => shortcuts[k] === id))
  const label = props.label ?? t(id)
  return (
    <B
      label={label}
      disabled={!enabled}
      onClick={() => execute(id)}
      {...props}
      title={menu ? '' : label + (key ? '  ' + keyTitle(key) : '')}
    >
      {menu ? (
        <>
          {label}
          {key && <kbd>{keyTitle(key)}</kbd>}
        </>
      ) : (
        props.children
      )}
    </B>
  )
}
