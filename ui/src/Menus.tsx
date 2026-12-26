import { useRef, type ReactNode } from 'react'
import { useUI, current, command, get, client, confirmAction, fail } from './store'
import { locale, presetText, t } from './i18n'
import { menuSpecs, labels, cropGuides, type MenuRow } from './bridge/generated/spec'
import { cropChoices, cropPreset, cropTitle } from './cropFormats'
import { can, checked, cropTo, execute, keyOf, mark, menus, pickers, rollInView, rowRefusal, rowFeature, rowLabel } from './commands'
import { activeSnapshot } from './Inspector'
import { B, Dot, Menu, MenuItem, SubMenu, below, type Position } from './design/Controls'

export type OpenMenu = { name: string; point: Position }
const names = menuSpecs.map((menu) => menu.id)

/** Asks about unsaved work first. `restart` opens JNL again afterwards. */
export function quit(restart?: 'restart') {
  const end = () => void client.invoke(restart === 'restart' ? 'host.restart' : 'host.close', {}).catch(fail)
  if (get().state.enabledCommands) {
    void client.invoke('studio.close', {}).then(ok => { if (ok) end() }).catch(fail)
  } else if (get().state.protection) confirmAction(t('shell.quit'), end, t('unsaved'))
  else end()
}

/** The titles. Once one menu is open, the pointer and the arrow keys go
 * from one to the next. */
export function MenuBar({ menu, open }: { menu?: OpenMenu; open: (menu?: OpenMenu) => void }) {
  const bar = useRef<HTMLElement>(null)
  const show = (index: number) => {
    const el = bar.current!.children[(index + names.length) % names.length] as HTMLElement
    open({ name: names[(index + names.length) % names.length], point: below(el) })
  }
  const shown = menu ? names.indexOf(menu.name) : -1
  return (
    <>
      <nav className="row" ref={bar} data-feature="shell.menu" aria-label={t('shell.menu')}>
        {names.map((name, index) => (
          <B
            className="ghost"
            key={name}
            label={t('menu.' + name)}
            aria-haspopup="menu"
            aria-expanded={index === shown}
            active={index === shown}
            onClick={() => (index === shown ? open() : show(index))}
            onPointerEnter={(e) => {
              if (e.pointerType === 'mouse' && shown >= 0 && index !== shown) show(index)
            }}
            onKeyDown={(e) => {
              if (e.key === 'ArrowDown') {
                e.preventDefault()
                show(index)
              }
              if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
                e.preventDefault()
                const next = (index + (e.key === 'ArrowLeft' ? -1 : 1) + names.length) % names.length
                ;(bar.current!.children[next] as HTMLElement).focus()
              }
            }}
          />
        ))}
      </nav>
      {menu && (
        <CommandMenu
          key={menu.name}
          {...menu}
          close={() => open()}
          turn={shown < 0 ? undefined : (step) => show(shown + step)}
        />
      )}
    </>
  )
}

function CommandMenu({ name, point, close, turn }: OpenMenu & { close: () => void; turn?: (step: -1 | 1) => void }) {
  return (
    <Menu role="menu" label={t(name === 'convert' ? 'edit.convert' : 'menu.' + name)} point={point} close={close} turn={turn}>
      <Rows sections={name === 'convert' ? menus.develop.slice(0, 1) : menus[name]} />
      {name === 'file' && (
        <MenuItem data-feature="shell.quit" label={t('shell.quit')} onClick={() => quit()} />
      )}
      {name === 'help' && (
        <>
          <MenuItem data-feature="shell.about" label={t('shell.about')} onClick={() => execute('shell.about')} />
        </>
      )}
    </Menu>
  )
}

function Rows({ sections }: { sections: MenuRow[][] }) {
  // A list that is empty now takes its separator along.
  const empty = useUI((s) =>
    [
      !s.state.developmentPresets.some((p) => !p.isBuiltIn) && 'customPresets',
      !current(s)?.snapshots?.length && 'snapshots',
      !s.state.photoAlbums.length && 'photoAlbums',
      s.state.secondDisplay.displays.length < 2 && 'displays',
    ].join(),
  )
  return sections
    .map((rows) => rows.filter((row) => !row.choices || !empty.split(',').includes(row.choices)))
    .filter((rows) => rows.length)
    .map((rows, index) => [
      index > 0 && <hr key={'line' + index} />,
      ...rows.map((row) => {
        // A command and a submenu can intentionally share a name. The Photo
        // menu has both the `trash` command and the `trash` submenu, so the
        // row kind must be part of the React key.
        const id = row.menu ? 'menu:' + row.menu
          : row.choices ? 'choices:' + row.choices
            : row.roll ? 'roll:' + row.roll
              : 'command:' + row.command
        return row.menu ? (
          <SubMenu key={id} name={row.menu} data-feature={pickers[row.menu]}>
            <Rows sections={row.sections!} />
          </SubMenu>
        ) : row.choices ? (
          <Choices key={id} of={row.choices} />
        ) : (
          <Command key={id} row={row} />
        )
      }),
    ])
}

function Command({ row }: { row: MenuRow }) {
  const name = rowFeature(row)!
  const on = useUI((s) => checked(name, s)),
    enabled = useUI(() => can(name))
  const props = {
    label: useUI(() => rowLabel(row)),
    checked: on,
    disabled: !enabled,
    hint: row.roll ? undefined : keyOf(name),
    ...(!enabled && { title: rowRefusal(name, get()) ?? '' }),
    onClick: () => execute(name),
  }
  // These have no other control, so the parity check finds them here.
  switch (name) {
    case 'shell.reveal-log':
      return <MenuItem {...props} data-feature="shell.reveal-log" />
    case 'shell.histogram':
      return <MenuItem {...props} data-feature="shell.histogram" />
    case 'shell.photo-only':
      return <MenuItem {...props} data-feature="shell.photo-only" />
    case 'contact.all':
      return <MenuItem {...props} data-feature="contact.all" />
    case 'contact.clear':
      return <MenuItem {...props} data-feature="contact.clear" />
    case 'yearbook.show':
      return <MenuItem {...props} data-feature="yearbook.show" />
    case 'edit.batch':
      return <MenuItem {...props} data-feature="edit.batch" />
    case 'update.check':
      return <MenuItem {...props} data-feature="update.check" />
    case 'edit.lock':
      return <MenuItem {...props} data-feature="edit.lock" />
    case 'edit.slide':
      return <MenuItem {...props} radio data-feature="edit.slide" />
    case 'edit.negative':
      return <MenuItem {...props} radio data-feature="edit.negative" />
    case 'edit.black-and-white':
      return <MenuItem {...props} radio data-feature="edit.black-and-white" />
    case 'second-display.window':
      return <MenuItem {...props} data-feature="second-display.window" />
    case 'second-display.photo':
      return <MenuItem {...props} radio data-feature="second-display.photo" />
    case 'second-display.comparison':
      return <MenuItem {...props} radio data-feature="second-display.comparison" />
    case 'second-display.lightbox':
      return <MenuItem {...props} radio data-feature="second-display.lightbox" />
    case 'second-display.lock':
      return <MenuItem {...props} data-feature="second-display.lock" />
    case 'library.group-none':
    case 'library.group-year':
    case 'library.group-stock':
    case 'library.slides':
    case 'library.negatives':
    case 'library.black-and-white':
      return <MenuItem {...props} radio data-feature={name} />
    default:
      return <MenuItem {...props} data-feature={name} />
  }
}

function Choices({ of }: { of: string }) {
  const a = useUI(current),
    roll = useUI(rollInView),
    guide = useUI((s) => s.state.cropGuide),
    near = useUI((s) => s.state.nearCropFormat),
    presets = useUI((s) => s.state.developmentPresets),
    preset = useUI((s) => s.state.activeDevelopmentPresetID),
    albums = useUI((s) => s.state.photoAlbums),
    second = useUI((s) => s.state.secondDisplay)
  const picker = { ratings: 'contact.rating', labels: 'contact.label', ratios: 'inspector.frame.ratio', guides: 'canvas.guide', orientations: 'library.orientation', photoAlbums: 'album.toggle', displays: 'second-display.display' }[of] ?? 'preset.save'
  const enabled = useUI(() => can(picker))
  const choice = (key: string | number, label: string, on: boolean, pick: () => void, look?: ReactNode, hint?: string) => (
    <MenuItem key={key} radio label={label} checked={on} disabled={!enabled} onClick={pick} hint={hint}>
      {look ?? label}
    </MenuItem>
  )
  switch (of) {
    case 'ratings':
      return [0, 1, 2, 3, 4, 5].map((n) =>
        choice(n, n ? t('stars', n) : t('menu.unrated'), a?.rating === n, () => mark({ rating: n }), n ? '★'.repeat(n) : undefined, keyOf('rating' + n)),
      )
    case 'labels':
      return labels.map((label, n) =>
        choice(label, t(label), (a?.colorLabel ?? 0) === n && !!a, () => mark({ colorLabel: n }), <><Dot n={n} />{t(label)}</>, keyOf('label' + n)),
      )
    case 'ratios':
      return cropChoices(near).map(({ id }) =>
        choice(id, cropTitle(id, near), cropPreset(a?.adjustments.crop) === id, () => cropTo(id)),
      )
    case 'guides':
      return cropGuides.map((cropGuide) =>
        choice(cropGuide, t('crop.guide.' + cropGuide), cropGuide === guide, () => command({ type: 'preferences', values: { cropGuide } })),
      )
    case 'orientations':
      return (['camera', 'ignore'] as const).map((policy) =>
        choice(policy, t(policy), !!roll && (roll.rawOrientationPolicy ?? 'camera') === policy, () =>
          command({ type: 'roll', id: roll!.id, action: policy }),
        ),
      )
    case 'presets':
    case 'customPresets':
      return presets
        .filter((p) => p.isBuiltIn === (of === 'presets'))
        .map((p) => choice(p.id, presetText(p), p.id === preset, () => command({ type: 'preset', action: 'apply', id: p.id })))
    case 'displays':
      return second.displays.map(({ id, name }, i) => (
        <MenuItem key={id} radio data-feature="second-display.display" label={name} disabled={!enabled}
          checked={second.displays.some((x) => x.id === second.displayID) ? id === second.displayID : !i}
          onClick={() => command({ type: 'secondDisplay', action: 'display', display: id })} />
      ))
    case 'photoAlbums':
      return albums.map((x) => (
        <MenuItem key={x.id} data-feature="album.toggle" label={x.name} checked={x.holds} disabled={!enabled}
          onClick={() => command({ type: 'photoAlbum', action: 'toggle', id: x.id })} />
      ))
    case 'snapshots': {
      const active = a && activeSnapshot(a)
      return (a?.snapshots ?? []).map((x) =>
        choice(x.id, x.name, x.id === active, () => command({ type: 'snapshot', action: 'apply', id: x.id }), undefined,
          new Date((x.updatedAt ?? x.createdAt) * 1000 + 978307200000).toLocaleDateString(locale, { dateStyle: 'medium' })),
      )
    }
  }
}
