import type { TetherCommand, TetherState } from '../bridge/generated/studio'

const settings = { converts: true, carriesSettings: true, followsNewest: true, playsSound: true, exports: false }

/** The panel and the session, without the photos that come in. */
export function changeTether(now: TetherState | undefined, c: TetherCommand, roll?: string): TetherState | undefined {
  const draft = now?.draft
  switch (c.action) {
    case 'open':
      return {
        settings: now?.settings ?? settings,
        draft: { existing: 0, includesExisting: false, roll, usesRoll: !!c.rollID, name: '', canStart: false },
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
    case 'settings':
      return now && { ...now, settings: c.settings ?? now.settings }
    case 'start':
      return (
        now &&
        draft && {
          settings: now.settings,
          session: {
            folder: draft.folder!,
            roll: draft.usesRoll ? draft.roll! : draft.name,
            status: 'waiting',
            received: 0,
            unseen: 0,
            failures: [],
          },
        }
      )
    case 'newest':
      return now?.session && { ...now, session: { ...now.session, unseen: 0 } }
    case 'reveal':
      return now
    case 'stop':
    case 'close':
      return undefined
  }
}
