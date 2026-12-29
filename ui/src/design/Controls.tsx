import { ScrollViewer } from './ScrollViewer'
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useId,
  useMemo,
  useRef,
  useLayoutEffect,
  useState,
  type CSSProperties,
  type ReactNode,
  type ComponentProps,
  type KeyboardEvent,
  type PointerEvent,
} from 'react'
import { createPortal } from 'react-dom'
import {
  Dismiss20Regular,
  Star20Filled,
  Star20Regular,
  ChevronDown16Regular,
  ChevronRight16Regular,
  ChevronUp16Regular,
  Checkmark16Filled,
  Checkmark16Regular,
} from '@fluentui/react-icons'
import { t } from '../i18n'
import { controls, labels } from '../bridge/generated/spec'
import type { TonalColorAdjustment } from '../bridge/generated/studio'
import s from './Controls.module.css'
type Feature = { 'data-feature'?: string }
// WebView2 can deliver the first IME key before compositionstart.
export const composing = (event: globalThis.KeyboardEvent) => event.isComposing || event.keyCode === 229
export function B({
  children,
  icon,
  label,
  title: hint,
  primary = false,
  active,
  ...props
}: ComponentProps<'button'> &
  Feature & { icon?: ReactNode; label?: string; primary?: boolean; active?: boolean }) {
  const title = label ?? (props['data-feature'] ? t(props['data-feature']) : undefined)
  return (
    <button
      type="button"
      data-tip={hint ?? (icon || children ? title : undefined)}
      aria-label={title}
      aria-pressed={active}
      className={primary ? 'primary' : icon && !children ? 'ghost icon' : ''}
      {...props}
    >
      {icon}
      {children ?? (!icon && title)}
    </button>
  )
}
export function Tabs({
  options,
  value,
  change,
  label,
  icons,
}: {
  icons?: ReactNode[]
  options: string[]
  value: string
  change: (key: string) => void
  label: string
}) {
  const tabs = useRef<HTMLDivElement>(null)
  // A workspace shortcut can select a different inspector tab while focus
  // is still on the old tab. Keep the keyboard focus and selection together.
  useLayoutEffect(() => {
    const list = tabs.current!
    if (list.contains(document.activeElement))
      list.querySelector<HTMLElement>('[aria-selected=true]')?.focus({ preventScroll: true })
  }, [value])
  return (
    <div
      ref={tabs}
      role="tablist"
      className={s.tabs}
      style={{ '--tab': (options.indexOf(value) + 0.5) / options.length } as CSSProperties}
      aria-label={t(label)}
      onKeyDown={(e) => {
        if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(e.key)) {
          e.preventDefault()
          e.stopPropagation()
          const i =
            (options.indexOf(value) + (e.key === 'ArrowLeft' ? -1 : 1) + options.length) % options.length
          change(options[e.key === 'Home' ? 0 : e.key === 'End' ? options.length - 1 : i])
        }
      }}
    >
      {options.map((k, i) => (
        <button
          type="button"
          role="tab"
          key={k}
          data-feature={k}
          aria-selected={value === k}
          tabIndex={value === k ? 0 : -1}
          onClick={() => change(k)}
        >
          {icons?.[i]}
          {t(k)}
        </button>
      ))}
    </div>
  )
}
export function Check(
  p: Feature & {
    value: boolean
    change: (value: boolean) => void
    label?: string
    box?: boolean
    disabled?: boolean
    title?: string
    /** A second, quieter line. */
    hint?: string
  },
) {
  const label = p.label ?? t(p['data-feature']!)
  return (
    <label title={p.title} className={s.check} data-feature={p['data-feature']}>
      {p.hint ? (
        <span className={s.lines}>
          <span className="cut">{label}</span>
          <small className="cut">{p.hint}</small>
        </span>
      ) : (
        label
      )}
      <span>
        <input
          type="checkbox"
          role={p.box ? undefined : 'switch'}
          checked={p.value}
          disabled={p.disabled}
          onChange={(e) => p.change(e.target.checked)}
        />
        {p.box && p.value && <Checkmark16Filled />}
      </span>
    </label>
  )
}
export function Pick<T extends string>(
  p: Feature & {
    value: T
    options: readonly T[]
    change: (v: T) => void
    groups?: { label: string; options: readonly T[] }[]
    optionTitle?: (v: T) => string
    format?: (v: T) => string
    label?: string
    compact?: boolean
    disabled?: boolean
    title?: string
  },
) {
  const label = p.label ?? t(p['data-feature']!)
  const option = (k: T) => (
    <option value={k} key={k} title={p.optionTitle?.(k)}>
      {p.format ? p.format(k) : t(k)}
    </option>
  )
  const select = (
    <span className={s.comboBox}>
      <select
        className={s.combo}
        onKeyDown={(event) => {
          // The customizable picker dispatches keys from its focused option.
          // Keep Escape, arrow navigation and type-ahead inside that layer.
          if (event.target instanceof HTMLOptionElement || event.currentTarget.matches(':open'))
            event.stopPropagation()
        }}
        data-feature={p['data-feature']}
        aria-label={label}
        disabled={p.disabled}
        value={p.value}
        onChange={(e) => p.change(e.target.value as T)}
      >
        {p.groups ? p.groups.map((group) => (
          <optgroup key={group.label} label={group.label}>{group.options.map(option)}</optgroup>
        )) : p.options.map(option)}
      </select>
      <ChevronDown16Regular />
    </span>
  )
  return p.compact ? (
    select
  ) : (
    <label className="row" title={p.title}>
      <span className="grow">{label}</span>
      {select}
    </label>
  )
}
/** WinUI's editable ComboBox: free text, with the known values behind the
 * chevron. */
export function EditableCombo(p: Feature & {
  value: string
  options: readonly string[]
  change: (v: string) => void
  label: string
  placeholder?: string
  maxLength?: number
  /** Takes a listed entry at once if typing is only kept as a draft. */
  choose?: (v: string) => void
  input?: ComponentProps<'input'>
}) {
  return (
    <span className={s.editable}>
      <input
        type="text"
        aria-label={p.label}
        placeholder={p.placeholder}
        maxLength={p.maxLength}
        value={p.value}
        onChange={(e) => p.change(e.target.value)}
        {...p.input}
      />
      {p.options.length > 0 && (
        <span>
          <select
            className={s.combo}
            data-feature={p['data-feature']}
            aria-label={t(p['data-feature']!)}
            value={p.options.includes(p.value) ? p.value : ''}
            onChange={(e) => (p.choose ?? p.change)(e.target.value)}
          >
            <option value="" hidden />
            {p.options.map((name) => (
              <option key={name} value={name}>
                {name}
              </option>
            ))}
          </select>
          <ChevronDown16Regular />
        </span>
      )}
    </span>
  )
}
export const clamp = (x: number, min = 0, max = 1) => Math.min(max, Math.max(min, x))
type SliderProps = Feature & {
  value: number
  change: (v: number, group?: string) => void
  range?: readonly [number, number, number]
  reset?: number
  label?: string
  track?: string
  logarithmic?: boolean
  /** AdjustmentControlSpec for a reading with units. The adjacent NumberBox
   * keeps its exact editable number, including fractional values. */
  control?: string
  shortSide?: number
  /** Names of the whole steps, shown instead of a number to type. */
  labels?: readonly string[]
}
const formats = new Map(controls.map((c) => [c.id, c.format]))
function sliderReading(p: SliderProps, v: number) {
  if (p.labels) return p.labels[v]
  const signed = v < 0 ? '' : '+'
  switch (p.control && formats.get(p.control)) {
    case 'degrees': return v.toFixed(0) + '°'
    case 'signedDegrees': return signed + v.toFixed(1) + '°'
    case 'exposureEV': return signed + v.toFixed(2) + ' EV'
    case 'percent': return v.toFixed(0) + '%'
    case 'fraction': return (v * 100).toFixed(1) + '%'
    case 'factor': return v.toFixed(2) + '×'
    // Unlike SwiftUI, the Windows range has already converted the track
    // position back to a share of the short side.
    case 'logRadius': return p.shortSide && p.shortSide > 0
      ? '≈ ' + Math.max(1, Math.round(v * p.shortSide)) + ' px' : (v * 100).toFixed(1) + '%'
    default: return String(v)
  }
}
export function Slider(p: SliderProps) {
  const [min, max, step] = p.range ?? [0, 1, 0.01],
    label = p.label ?? t(p['data-feature']!)
  const group = useRef<string | undefined>(undefined)
  const [draft, setDraft] = useState<string>()
  const v = Number(p.value.toFixed(5))
  const position = p.logarithmic ? Math.log : (n: number) => n
  const fromPosition = p.logarithmic ? Math.exp : (n: number) => n
  const span = position(max) - position(min)
  const fineDrag = useRef<{ start: number; x: number } | undefined>(undefined)
  const before = useRef(v)
  function finish() {
    fineDrag.current = undefined
    group.current = undefined
  }
  const set = (n: number) => p.change(Number(clamp(n, min, max).toFixed(5)), group.current)
  function commit() {
    if (draft?.trim() && Number.isFinite(+draft)) set(+draft)
    setDraft(undefined)
  }
  return (
    <div
      className={s.slider}
      data-feature={p['data-feature']}
      onDoubleClick={(e) => {
        if (!(e.target as Element).closest('.' + s.number)) set(p.reset ?? clamp(0, min, max))
      }}
    >
      <span title={label}>{label}</span>
      <input
        type="range"
        min={position(min)}
        max={position(max)}
        step={p.logarithmic ? 'any' : p.labels ? step : step / 10}
        value={position(v)}
        aria-label={label}
        aria-valuetext={sliderReading(p, v)}
        style={
          {
            '--fill': (100 * (position(v) - position(min))) / span + '%',
            '--track': p.track,
          } as CSSProperties
        }
        onPointerDown={(e) => {
          group.current = crypto.randomUUID()
          if (e.shiftKey || e.altKey) {
            e.preventDefault()
            e.currentTarget.focus({ preventScroll: true })
            e.currentTarget.setPointerCapture(e.pointerId)
            fineDrag.current = { start: position(v), x: e.clientX }
          }
        }}
        onPointerMove={(e) => {
          if (!fineDrag.current) return
          const { start, x } = fineDrag.current
          set(fromPosition(start + ((e.clientX - x) * span) / (10 * e.currentTarget.clientWidth)))
        }}
        onLostPointerCapture={finish}
        onPointerCancel={finish}
        onPointerUp={finish}
        onKeyDown={(e) => {
          if (composing(e.nativeEvent)) return
          if (e.key.startsWith('Arrow')) {
            e.preventDefault()
            e.stopPropagation()
            set(
              v +
                (['ArrowUp', 'ArrowRight'].includes(e.key) ? 1 : -1) *
                  step *
                  (!p.labels && (e.altKey || e.shiftKey) ? 0.1 : 1),
            )
          }
        }}
        onChange={(e) => {
          if (!fineDrag.current) set(fromPosition(+e.target.value))
        }}
      />
      {p.labels ? <output className={s.named}>{p.labels[v]}</output> : <span className={s.number} data-feature="inspector.value">
        <input
          type="number"
          step={step}
          min={min}
          max={max}
          aria-label={t('value', label)}
          value={draft ?? v}
          onChange={(e) => setDraft(e.target.value)}
          onBlur={commit}
          onFocus={(e) => {
            // Typing replaces the value, as in every other editor.
            e.currentTarget.select()
            before.current = v
          }}
          onKeyDown={(e) => {
            if (composing(e.nativeEvent)) return
            if (e.key === 'Enter') {
              e.preventDefault()
              e.currentTarget.blur()
            }
            if (e.key === 'Escape') {
              e.stopPropagation()
              // A native modal would otherwise close before the field
              // could discard its draft. A second Escape leaves the sheet.
              if (draft !== undefined || v !== before.current) e.preventDefault()
              setDraft(undefined)
              if (v !== before.current) set(before.current)
            }
            if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
              // Seen at once, not only when the field is left.
              e.preventDefault()
              e.stopPropagation()
              const base = draft?.trim() && Number.isFinite(+draft) ? +draft : v
              setDraft(undefined)
              set(base + (e.key === 'ArrowUp' ? 1 : -1) * step * (e.shiftKey ? 10 : e.altKey ? 0.1 : 1))
            }
          }}
        />
        <span>
          {[1, -1].map((dir) => (
            <button
              type="button"
              key={dir}
              tabIndex={-1}
              className="ghost"
              aria-label={label + (dir === 1 ? ' +' : ' −')}
              disabled={dir === 1 ? v >= max : v <= min}
              onPointerDown={(e) => e.preventDefault()}
              onClick={() => {
                const base = draft?.trim() && Number.isFinite(+draft) ? +draft : v
                setDraft(undefined)
                set(base + step * dir)
              }}
            >
              {dir === 1 ? <ChevronUp16Regular /> : <ChevronDown16Regular />}
            </button>
          ))}
        </span>
      </span>}
    </div>
  )
}
export function Sheet({
  title,
  extra,
  children,
  footer,
  close,
  width = 520,
  'data-feature': feature,
  onEnter,
}: {
  title: string
  /** Beside the button that closes it. */
  extra?: ReactNode
  children: ReactNode
  footer?: ReactNode
  close: () => void
  width?: number
  onEnter?: () => void
} & Feature) {
  const ref = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    const d = ref.current!
    // Start at the invoking control, retaining native modal focus and Escape.
    const origin = document.activeElement?.getBoundingClientRect()
    d.showModal()
    if (origin?.width && document.activeElement !== document.body) {
      const rect = d.getBoundingClientRect()
      d.style.transformOrigin =
        clamp(origin.x - rect.x, 0, rect.width) + 'px ' + clamp(origin.y - rect.y, 0, rect.height) + 'px'
    }
    d.querySelector<HTMLInputElement>('input[type=text],input[type=search]')?.focus()
    return () => d.close()
  }, [])
  return createPortal(
    <dialog
      ref={ref}
      style={{ width: `calc(${width}px * var(--text-pane))` }}
      aria-label={title}
      data-feature={feature}
      onCancel={(e) => {
        e.preventDefault()
        close()
      }}
      onKeyDown={(e) => {
        if (
          e.key === 'Enter' &&
          onEnter &&
          !composing(e.nativeEvent) &&
          !e.defaultPrevented &&
          !['BUTTON', 'SELECT', 'TEXTAREA'].includes((e.target as HTMLElement).tagName)
        ) {
          e.preventDefault()
          onEnter()
        }
      }}
    >
      <header>
        <h1 className="grow">{title}</h1>
        {extra}
        <B icon={<Dismiss20Regular />} label={t('close')} onClick={close} />
      </header>
      <ScrollViewer className={s.body}>{children}</ScrollViewer>
      {footer && <footer>{footer}</footer>}
    </dialog>,
    document.body,
  )
}
export type Position = { x: number; y: number; trigger?: HTMLElement }
export const below = (el: HTMLElement) => {
  const { left, bottom } = el.getBoundingClientRect()
  return { x: left, y: bottom + 4, trigger: el }
}
const choices = 'button:enabled,select:enabled,input:enabled'
// A disabled list must own Escape too. Otherwise it goes to the parent.
const focusFirst = (el: HTMLElement) => (el.querySelector<HTMLElement>(choices) ?? el).focus({ preventScroll: true })
/** Up, Down, Home, End and Tab go round a menu. */
function walk(e: KeyboardEvent<HTMLElement>) {
  const arrow = e.target instanceof HTMLButtonElement && ['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(e.key)
  if (e.key !== 'Tab' && !arrow) return false
  e.preventDefault()
  const items = [...e.currentTarget.querySelectorAll<HTMLElement>(choices)]
  const next = items.indexOf(e.target as HTMLElement) + (e.key === 'ArrowUp' || e.shiftKey ? -1 : 1)
  items.at(e.key === 'Home' ? 0 : e.key === 'End' ? -1 : (next + items.length) % items.length)?.focus()
  return true
}
/** How long the pointer rests before a submenu opens or gives way. A hand
 * that cuts the corner on its way into the submenu does not lose it. */
const menuDelay = 220
const Submenus = createContext<{
  shown?: string
  show: (id?: string, wait?: boolean) => void
  role: 'menu' | 'group'
  dialog?: HTMLElement | null
}>({ show: () => undefined, role: 'group' })
export function Menu({
  point,
  children,
  close,
  role = 'group',
  label = t('shell.menu'),
  turn,
  'data-feature': feature,
}: Feature & {
  point: Position
  children: ReactNode
  close: () => void
  /** A menu holds commands only; a group may also hold fields. */
  role?: 'menu' | 'group'
  label?: string
  /** Left and Right go on to the neighbour in a menu bar. */
  turn?: (step: -1 | 1) => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  const [shown, set] = useState<string>()
  const timer = useRef(0)
  const show = useCallback((id?: string, wait = false) => {
    clearTimeout(timer.current)
    if (wait) timer.current = window.setTimeout(() => set(id), menuDelay)
    else set(id)
  }, [])
  useEffect(() => () => clearTimeout(timer.current), [])
  // Everything outside an open dialog is inert and lies below it.
  const dialog = point.trigger?.closest('dialog')
  const submenus = useMemo(() => ({ shown, show, role, dialog }), [shown, show, role, dialog])
  useLayoutEffect(() => {
    const el = ref.current!,
      old = document.activeElement as HTMLElement
    if (el.popover) el.showPopover()
    const place = () => {
      el.style.maxHeight = ''
      el.style.left = clamp(point.x, 6, innerWidth - el.offsetWidth - 6) + 'px'
      // A menu that hangs from a button scrolls before it covers the button.
      const room = innerHeight - point.y - 6
      const hangs = point.trigger && el.offsetHeight > room && room > innerHeight / 2
      if (hangs) el.style.maxHeight = room + 'px'
      el.style.top = (hangs ? point.y : clamp(point.y, 6, innerHeight - el.offsetHeight - 6)) + 'px'
    }
    place()
    focusFirst(el)
    const outside = (e: Event) => {
      const target = e.target as Element
      // The trigger toggles on click. Closing earlier here would reopen it.
      if (!el.contains(target) && !target.closest('[data-submenu]') && !point.trigger?.contains(target)) close()
    }
    window.addEventListener('resize', place)
    document.addEventListener('pointerdown', outside, true)
    return () => {
      window.removeEventListener('resize', place)
      document.removeEventListener('pointerdown', outside, true)
      const inside = document.activeElement
      if (el.contains(inside) || inside?.closest('[data-submenu]')) (point.trigger ?? old)?.focus({ preventScroll: true })
    }
  }, [point])
  return createPortal(
    <Submenus value={submenus}>
      <div
        role={role}
        tabIndex={-1}
        aria-label={label}
        data-feature={feature}
        popover={dialog ? 'manual' : undefined}
        className={'acrylic ' + s.menu}
        ref={ref}
        onClick={(e) => {
          if ((e.target as Element).closest('button')) close()
        }}
        onPointerOver={(e) => {
          if (e.pointerType !== 'mouse') return
          const row = (e.target as Element).closest('button')
          // Events of the submenu arrive here as well: the pointer made it.
          if (!ref.current!.contains(e.target as Node)) show(shown)
          else if (row && !row.hasAttribute('aria-haspopup')) show(undefined, true)
        }}
        onKeyDown={(e) => {
          e.stopPropagation()
          if (composing(e.nativeEvent)) return
          if (e.key === 'Escape') {
            e.preventDefault()
            close()
          } else if (walk(e)) show()
          else if (turn && (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) {
            e.preventDefault()
            turn(e.key === 'ArrowLeft' ? -1 : 1)
          }
        }}
      >
        {children}
      </div>
    </Submenus>,
    dialog ?? document.body,
  )
}
/** A command, a switch with a check mark, or one of several choices. */
export function MenuItem({ checked, radio = false, hint, children, ...props }: ComponentProps<typeof B> & {
  checked?: boolean
  radio?: boolean
  /** The keys that do the same. */
  hint?: string
}) {
  const { role } = useContext(Submenus),
    command = role === 'menu'
  return (
    <B
      role={!command ? undefined : checked === undefined ? 'menuitem' : radio ? 'menuitemradio' : 'menuitemcheckbox'}
      aria-checked={command ? checked : undefined}
      title=""
      {...props}
    >
      {checked && !radio && <Checkmark16Regular className={s.tick} />}
      {children ?? props.label}
      {hint && <kbd>{hint}</kbd>}
    </B>
  )
}
/** One more level for relatives, as WinUI's MenuFlyoutSubItem. */
export function SubMenu({ name, children, 'data-feature': feature }: Feature & { name: string; children: ReactNode }) {
  const label = t('menu.' + name)
  const menu = useContext(Submenus),
    { shown, show, role, dialog } = menu,
    id = useId(),
    open = shown === id
  const trigger = useRef<HTMLButtonElement>(null),
    ref = useRef<HTMLDivElement>(null),
    keyboard = useRef(false)
  useLayoutEffect(() => {
    if (!open) return
    const el = ref.current!,
      { left, right, top } = trigger.current!.getBoundingClientRect()
    if (el.popover) el.showPopover()
    // Beside its row, on the other side if there is no room, and below the
    // title bar.
    const width = el.offsetWidth,
      highest = Math.max(6, Math.min(54, top - 5))
    el.style.maxHeight = innerHeight - highest - 6 + 'px'
    el.style.left = (right - 3 + width <= innerWidth - 6 ? right - 3 : Math.max(6, left + 3 - width)) + 'px'
    el.style.top = clamp(top - 5, highest, Math.max(highest, innerHeight - el.offsetHeight - 6)) + 'px'
    if (keyboard.current) focusFirst(el)
  }, [open])
  const reveal = (focus: boolean) => {
    keyboard.current = focus
    if (open && focus) focusFirst(ref.current!)
    show(id)
  }
  return (
    <>
      <button
        type="button"
        ref={trigger}
        role={role === 'menu' ? 'menuitem' : undefined}
        aria-haspopup="menu"
        aria-expanded={open}
        aria-label={label}
        data-feature={feature}
        data-menu={name}
        onClick={(e) => {
          e.stopPropagation()
          // A click without a pointer comes from Return or Space.
          reveal(e.detail === 0)
        }}
        onPointerEnter={(e) => {
          if (e.pointerType !== 'mouse') return
          keyboard.current = false
          show(id, !open)
        }}
        onPointerLeave={() => {
          if (!open) show(shown)
        }}
        onKeyDown={(e) => {
          if (e.key !== 'ArrowRight') return
          e.preventDefault()
          e.stopPropagation()
          reveal(true)
        }}
      >
        {label}
        <ChevronRight16Regular />
      </button>
      {open &&
        createPortal(
          <div
            role="menu"
            tabIndex={-1}
            aria-label={label}
            data-submenu=""
            popover={dialog ? 'manual' : undefined}
            className={'acrylic ' + s.menu}
            ref={ref}
            onKeyDown={(e) => {
              if (e.key === 'ArrowLeft' || e.key === 'Escape') {
                e.preventDefault()
                e.stopPropagation()
                show()
                trigger.current!.focus({ preventScroll: true })
              } else if (walk(e)) e.stopPropagation()
            }}
          >
            <Submenus value={{ ...menu, role: 'menu' }}>{children}</Submenus>
          </div>,
          dialog ?? document.body,
        )}
    </>
  )
}
export function Badge({ children }: { children: ReactNode }) {
  return <span className={s.badge}>{children}</span>
}
export function Dot({ n }: { n: number }) {
  return (
    <i
      className={s.dot}
      style={{
        background: ['transparent', '#fa676b', '#ff9446', '#f3cb49', '#54ce89', '#6ca5ff', '#c989fa'][n],
        borderColor: n ? undefined : 'var(--dim)',
      }}
    />
  )
}
export function Rating(p: Feature & { value: number; change: (n: number) => void }) {
  return (
    <div className={s.rate} data-feature={p['data-feature']}>
      {[1, 2, 3, 4, 5].map((n) => (
        <B
          key={n}
          label={t('stars', n)}
          style={{ color: p.value >= n ? 'var(--stars)' : 'var(--dim)' }}
          onClick={() => p.change(n === p.value ? 0 : n)}
          icon={p.value >= n ? <Star20Filled /> : <Star20Regular />}
        />
      ))}
    </div>
  )
}
export function Colors(p: Feature & { value: number; change: (n: number) => void }) {
  return (
    <div className={s.colors} data-feature={p['data-feature']}>
      {labels.map((l, n) => (
        <B key={n} label={t(l)} active={p.value === n} onClick={() => p.change(n)}>
          <Dot n={n} />
        </B>
      ))}
    </div>
  )
}
export function Wheel(
  p: Feature & {
    value: TonalColorAdjustment
    change: (v: TonalColorAdjustment, g?: string) => void
    select: () => void
    active: boolean
  },
) {
  const { hueDegrees: h, amount: r } = p.value,
    angle = (h * Math.PI) / 180
  const group = useRef('')
  const drag = (e: PointerEvent) => {
    const rect = e.currentTarget.getBoundingClientRect(),
      x = ((e.clientX - rect.left) / rect.width) * 2 - 1,
      y = 1 - ((e.clientY - rect.top) / rect.height) * 2
    p.change(
      { hueDegrees: ((Math.atan2(y, x) * 180) / Math.PI + 360) % 360, amount: clamp(Math.hypot(x, y)) },
      group.current,
    )
  }
  return (
    <div style={{ textAlign: 'center', flex: 1 }} className="stack">
      <button
        data-feature={p['data-feature']}
        aria-label={t(p['data-feature']!)}
        className={s.wheel}
        aria-pressed={p.active}
        aria-description={t('inspector.color.hue') + ' ' + Math.round(h) + '°, ' + t('inspector.color.amount') + ' ' + Math.round(r * 100)}
        onClick={p.select}
        onKeyDown={(e) => {
          if (!composing(e.nativeEvent) && e.key.startsWith('Arrow')) {
            e.preventDefault()
            e.stopPropagation()
            p.select()
            p.change({
              hueDegrees: (h + (e.key === 'ArrowLeft' ? -1 : e.key === 'ArrowRight' ? 1 : 0) + 360) % 360,
              amount: clamp(r + (e.key === 'ArrowUp' ? 0.01 : e.key === 'ArrowDown' ? -0.01 : 0)),
            })
          }
        }}
        onPointerDown={(e) => {
          group.current = crypto.randomUUID()
          e.currentTarget.setPointerCapture(e.pointerId)
          p.select()
          drag(e)
        }}
        onPointerMove={(e) => {
          if (e.currentTarget.hasPointerCapture(e.pointerId)) drag(e)
        }}
        onDoubleClick={() => p.change({ hueDegrees: 0, amount: 0 })}
      >
        <i style={{ left: 50 + Math.cos(angle) * r * 47 + '%', top: 50 - Math.sin(angle) * r * 47 + '%' }} />
      </button>
      <small className={p.active ? 'accent' : ''}>{t(p['data-feature']!)}</small>
    </div>
  )
}
