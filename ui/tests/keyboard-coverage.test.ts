import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { commands, menuSpecs, shortcutSpecs, type MenuRow } from '../src/bridge/generated/spec'
import { cropKeys, lightboxKeys, printerKeys, rowFeature, shortcuts, speedEditKeys } from '../src/commands'

it('every shared menu row and assigned default key resolves to a Windows action', () => {
  const ids = new Set(commands.map((c) => c.id))
  const menus = new Set<string>()
  const choices = new Set<string>()
  function visit(row: MenuRow) {
    if (row.sections) return row.sections.flat().forEach(visit)
    if (row.choices) return void choices.add(row.choices)
    const command = (row.command ?? row.roll)!
    expect(ids.has(command), command).toBe(true)
    expect(rowFeature(row), command).toBeTruthy()
    menus.add(command)
  }
  menuSpecs.flatMap((menu) => menu.sections.flat()).forEach(visit)
  const named: Record<string, string> = {
    up: 'ArrowUp', down: 'ArrowDown', left: 'ArrowLeft', right: 'ArrowRight',
    return: 'Enter', escape: 'Escape', delete: 'Delete', home: 'Home', end: 'End',
    pageup: 'PageUp', pagedown: 'PageDown',
  }
  const keyed = new Set<string>()
  for (const { key, scope, modifiers, id } of shortcutSpecs) {
    if (!key) {
      expect(menus.has(id), id).toBe(true)
      continue
    }
    const chord = (modifiers & 1 ? 'Ctrl+' : '') + (modifiers & 12 ? 'Alt+' : '') +
      (modifiers & 2 ? 'Shift+' : '') + (named[key] ?? key)
    const table = { crop: cropKeys, lightbox: lightboxKeys, speedEdit: speedEditKeys, printer: printerKeys }[scope] ?? shortcuts
    // Delete means "remove spot" while healing and "trash photo" otherwise.
    if (scope === 'heal' && id === 'removeSpot') expect(table[chord]).toBe('contact.trash')
    else expect(table[chord], id + ' ' + chord).toBeTruthy()
    if (scope !== 'speedEdit') keyed.add(id)
  }
  const expansions: Record<string, string> = {
    rate: 'ratings', label: 'labels', cropGuide: 'guides', cropRatio: 'ratios', rawPolicy: 'orientations',
    applyPreset: 'presets', toggleAlbum: 'photoAlbums', secondDisplayOn: 'displays', applySnapshot: 'snapshots',
  }
  const contextual: Record<string, string> = {
    cancelShare: 'share.cancel', relinkPhoto: 'library.relink', clearFilter: 'contact.reset',
    chooseStock: 'inspector.develop.stock', applyLook: 'inspector.color.lut', applyTemplate: 'split.templates',
    importTemplates: 'split.import-templates', exportTemplate: 'split.export-template', deleteTemplate: 'split.delete',
    compareSnapshot: 'snapshot.compare', updateSnapshot: 'snapshot.update', renameSnapshot: 'snapshot.rename',
    deleteSnapshot: 'snapshot.delete',
  }
  const features = new Set<string>(JSON.parse(readFileSync('../parity/features.json', 'utf8')).map((f: { id: string }) => f.id))
  for (const choice of Object.values(expansions)) expect(choices.has(choice), choice).toBe(true)
  for (const control of Object.values(contextual)) expect(features.has(control), control).toBe(true)
  for (const id of ids) {
    const family = id.split('.')[0]
    expect(menus.has(id) || keyed.has(id) || choices.has(expansions[family]) || features.has(contextual[family]), id).toBe(true)
  }
})
