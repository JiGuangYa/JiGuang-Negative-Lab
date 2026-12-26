import { line } from '../bridge/curve'
import type { FadeState, FilmAsset, ToneCurve } from '../bridge/generated/studio'
import { t } from '../i18n'

export type Fade = FadeState & { original?: ToneCurve; step?: number; seen?: number; total?: number }

export const openFade = (a: FilmAsset, group: number, isSelection: boolean): Fade => ({
  phase: 'measuring', summary: t('fade.measuring'), strength: 1, isBusy: true, group, isSelection, targets: 0, original: a.adjustments.toneCurve,
})

/** The mock's slides lost yellow, and some magenta. Frame 6, a colour chart, is
 *  as it was, and frame 3 shows no grey. */
export const measureOne = (s: Fade, frame: number): Fade =>
  frame === 2 ? { ...s, phase: 'unclear', isBusy: false, summary: t('fade.unclear') }
    : frame === 5 ? { ...s, phase: 'even', isBusy: false, summary: t('fade.even') }
    : { ...s, phase: 'ready', isBusy: false, summary: t('fade.ready') }

export function measureNext(s: Fade): Fade {
  const seen = (s.seen ?? 0) + 1, total = s.total ?? s.group
  if (seen < total) return { ...s, seen, total, isBusy: true, targets: 0, summary: t('fade.group.measuring', seen + 1, total) }
  return {
    ...s, seen: undefined, total: undefined, phase: 'ready', isBusy: false, targets: s.group,
    summary: t('fade.group.used', total - 1) + ' · ' + t('fade.group.unused', 1),
  }
}

export function restored(s: Fade): ToneCurve | undefined {
  if (s.phase !== 'ready' || !s.strength) return s.original
  const bend = (by: number) => [line[0], { x: 0.3, y: 0.3 - by * s.strength }, { x: 0.7, y: 0.7 - by * s.strength * 0.8 }, line[1]]
  return { master: s.original?.master ?? line, red: line, green: bend(0.03), blue: bend(0.07) }
}
