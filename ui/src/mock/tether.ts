import { outputRecipe } from '../bridge/helpers'
import { recipe as jpeg } from '../bridge/generated/spec'
import type { ExportRecipe, StudioState, TetherCommand, TetherSettings, TetherState } from '../bridge/generated/studio'

const defaults = { converts: true, carriesSettings: true, followsNewest: true, playsSound: true }

export function tetherRecipe(state: StudioState): ExportRecipe {
  const settings = state.tether?.settings
  const plan = state.exportPlans.plans.find((p) => p.id === settings?.exportPlanID)
  if (plan) return plan.recipe
  if (!settings?.exportFormat) return state.exportRecipe
  const { filenameTemplate, embedsMetadata, grayscale, frame, sharpening } = state.exportRecipe
  const quick = { ...jpeg, filenameTemplate, embedsMetadata, grayscale, frame, sharpening }
  return settings.exportFormat === 'jpeg' ? quick
    : { ...quick, format: 'tiff', bitDepth: 16, colorSpace: 'displayP3', jpegQuality: 1 }
}

/** The panel and the session, without the photos that come in. */
export function changeTether(
  state: StudioState, c: TetherCommand, roll?: string, remembered?: TetherSettings,
): TetherState | undefined {
  const now = state.tether, draft = now?.draft
  switch (c.action) {
    case 'open': {
      const settings = remembered ?? defaults
      const recipe = outputRecipe(state.exportRecipe)
      return {
        settings,
        autoExports: settings.converts && !!remembered?.autoExport,
        exportProblem: settings.converts ? undefined : 'convert',
        recipeName: [recipe.linearDNG ? 'DNG' : recipe.format.toUpperCase(), recipe.format === 'tiff' && recipe.bitDepth + '-bit',
          recipe.maxLongEdge && recipe.maxLongEdge + ' px'].filter(Boolean).join(' '),
        destination: state.exportDestinationFolder.replaceAll('/', '\\'),
        draft: { existing: 0, includesExisting: false, roll, usesRoll: !!c.rollID, name: '', canStart: false },
      }
    }
    case 'choose':
      return (
        now &&
        draft && {
          ...now,
          draft: {
            ...draft,
            folder: 'D:\\Capture\\Portra 400',
            name: draft.name || 'Portra 400',
            existing: 3,
            canStart: true,
          },
        }
      )
    case 'draft': {
      if (!now || !draft) return now
      const { name = draft.name, usesRoll = draft.usesRoll, includesExisting = draft.includesExisting } = c
      return {
        ...now,
        draft: { ...draft, name, usesRoll, includesExisting, canStart: !!draft.folder && (usesRoll || !!name.trim()) },
      }
    }
    case 'settings': {
      if (!now || !c.settings) return now
      const settings = c.settings
      return {
        ...now, settings,
        autoExports: settings.converts && !!settings.autoExport,
        exportProblem: settings.converts ? undefined : 'convert',
        session: now.session && { ...now.session, stopped: settings.autoExport ? undefined : now.session.stopped },
      }
    }
    case 'destination':
      return now && { ...now, destination: state.exportDestinationFolder.replaceAll('/', '\\') }
    case 'start':
      return (
        now &&
        draft && {
          ...now, draft: undefined,
          session: {
            folder: draft.folder!,
            roll: draft.usesRoll ? draft.roll! : draft.name,
            status: 'waiting',
            received: 0,
            unseen: 0,
            failures: [],
            exported: 0,
            exportFailed: 0,
            outdated: 0,
          },
        }
      )
    case 'newest':
      return now?.session && { ...now, session: { ...now.session, unseen: 0 } }
    case 'reexport':
    case 'reveal':
      return now
    case 'stop':
    case 'close':
      return undefined
  }
}
