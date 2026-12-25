import type { FilmAdjustments, FilmAsset } from './bridge/generated/studio'

/** Ready to be shown and exported as a positive. A slide always is. */
export const developed = (a: Pick<FilmAsset, 'isConverted' | 'isSlide'>) => a.isConverted || !!a.isSlide
/** Rendered in black and white, not merely set up for it. */
export const monochrome = (a: Pick<FilmAsset, 'adjustments'>) =>
  !!a.adjustments.monochrome?.isEnabled && !a.adjustments.pausedSections?.includes('monochrome')
/** The tones that leave a slide as it was scanned. */
export const neutralTones = {
  exposure: 0, contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0, temperature: 0, tint: 0, saturation: 0, gamma: 1,
} satisfies Partial<FilmAdjustments>
