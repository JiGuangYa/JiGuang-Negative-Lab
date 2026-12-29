import type { FilmAdjustments, FilmAsset, FilmRoll, StudioState } from './bridge/generated/studio'
import { reversedControls, threeLight } from './bridge/generated/spec'
import { t } from './i18n'

/** Ready to be shown and exported as a positive. A slide always is. */
export const developed = (a: Pick<FilmAsset, 'isConverted' | 'isSlide'>) => a.isConverted || !!a.isSlide
/** As FilmAsset.filmKind and FilmRoll.kind. */
export type FilmKind = 'negative' | 'blackAndWhite' | 'slide'
export const filmKind = (x: { isSlide?: boolean; isBlackAndWhite?: boolean }): FilmKind =>
  x.isSlide ? 'slide' : x.isBlackAndWhite ? 'blackAndWhite' : 'negative'
/** Rendered in black and white, not merely set up for it. */
export const monochrome = (a: Pick<FilmAsset, 'adjustments'>) =>
  !!a.adjustments.monochrome?.isEnabled && !a.adjustments.pausedSections?.includes('monochrome')

/** As LibraryStore.isBalanceable: a chart settles colour and white itself. */
export const balanceable = (a?: FilmAsset) =>
  !!a?.isConverted && !a.isSlide && a.adjustments.negativeConversionMethod === 'densityV1' &&
  !(a.adjustments.densityCalibration?.crosstalkMatrix && a.adjustments.densityCalibration.channelSlope)
/** What a slider shows for a stored value, and what is stored for a shown one:
 *  the global colour sliders are stored the other way round, as
 *  WhiteBalanceScale in Swift explains. */
export const shownValue = (id: string, value: number) => (reversedControls.includes(id) ? -value || 0 : value)
/** The tones that leave a slide as it was scanned. */
export const neutralTones = {
  exposure: 0, contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0, temperature: 0, tint: 0, saturation: 0, gamma: 1,
} satisfies Partial<FilmAdjustments>

/** A shot that went into another original which is still in the library. */
export const stitchPart = (a: FilmAsset | undefined, assets: Map<string, FilmAsset>) => {
  const whole = a?.stitchedInto && assets.get(a.stitchedInto)
  return !!whole && !whole.trashedAt
}
/** The mock has no enabled-command list from Studio. */
export function threeLightShots(state: StudioState) {
  const chosen = new Set(state.selectedAssetIDs)
  if (!chosen.size || chosen.size % 3 || chosen.size > threeLight.maxShots || state.sharing || state.threeLightDraft ||
      state.protection || state.batch || state.selectedSection === 'trash') return
  const roll = state.rolls.find((r) => r.assets.some((a) => chosen.has(a.id)))
  const photos = roll?.assets.filter((a) => chosen.has(a.id)) ?? []
  if (photos.length !== chosen.size ||
    new Set(photos.map((a) => a.url.replace(/[^/\\]+$/, ''))).size !== 1 ||
    new Set(photos.map((a) => a.url)).size !== photos.length ||
    photos.some((a) => a.copyOf || a.sourceCrop || a.retouchedFrom || a.stitchedFrom || a.threeLightFrom ||
      a.trashedAt || state.missingOriginals.includes(a.id))) return
  return photos.sort((a, b) => a.filename.localeCompare(b.filename, undefined, { numeric: true }))
}

/** Two or three whole captures of one negative at distinct exposure. */
export function exposureBracketShots(state: StudioState) {
  const chosen = new Set(state.selectedAssetIDs)
  if (chosen.size < 2 || chosen.size > 3 || state.sharing || state.exposureBracketDraft ||
      state.protection || state.batch || state.selectedSection === 'trash') return
  const roll = state.rolls.find((r) => r.assets.some((a) => chosen.has(a.id)))
  const photos = roll?.assets.filter((a) => chosen.has(a.id)) ?? []
  if (photos.length !== chosen.size ||
    new Set(photos.map((a) => a.url.replace(/[^/\\]+$/, ''))).size !== 1 ||
    new Set(photos.map((a) => a.url)).size !== photos.length ||
    photos.some((a) => a.copyOf || a.sourceCrop || a.retouchedFrom || a.stitchedFrom || a.threeLightFrom || a.exposureBracketFrom ||
      a.trashedAt || state.missingOriginals.includes(a.id))) return
  return photos
}

/** Two to nine whole shots, as stitchRefusal in Swift. */
export function stitchable(state: StudioState) {
  const chosen = new Set(state.selectedAssetIDs)
  if (chosen.size < 2 || chosen.size > 9) return false
  const shots = state.rolls.flatMap((r) => r.assets).filter((a) => chosen.has(a.id))
  return (
    shots.every((a) => !a.sourceCrop && !a.retouchedFrom && !state.missingOriginals.includes(a.id)) &&
    new Set(shots.map((a) => a.copyOf ?? a.id)).size === shots.length
  )
}

/** What a screen reader says for a photo, the name first, as assetDescription does in Swift. */
export const spokenName = (a: FilmAsset, at: { index: number; count: number; roll?: string; offline?: boolean; changed?: boolean; scan?: string[]; part?: boolean }) =>
  [
    a.filename,
    at.roll,
    a.copyIndex && t('contact.spoken.copy', a.copyIndex),
    a.rating > 0 && t('contact.spoken.rating', a.rating),
    a.colorLabel > 0 && t('contact.spoken.label', t('label' + a.colorLabel)),
    a.isFavorite && t('contact.favorite'),
    a.isLocked && t('contact.locked'),
    at.offline && t('contact.offline'),
    a.stitchedFrom && t('contact.stitched'),
    a.threeLightFrom && t('rgb.photo'),
    a.exposureBracketFrom && t('bracket.photo'),
    at.part && t('contact.stitch-part'),
    a.retouchedFrom ? t('contact.retouched') : a.isSlide ? t('slide') : !developed(a) && t('contact.negative'),
    ...(at.scan ?? []),
    at.changed && t('contact.changed'),
    t('lightbox.position', at.index + 1, at.count),
  ].filter(Boolean).join(', ')

/** Numbers of another flat field no longer hold. */
export const sharesRange = (r?: FilmRoll) =>
  !!r?.sharedRange &&
  r.sharedRange.flatFieldRevision === (r.flatFieldProfile?.isEnabled ? r.flatFieldProfile.renderRevision : undefined)

/** The scans that are compared for fixed dust: those of a roll that is asked
 *  for, else the selected ones if they are enough, else the roll in view. */
export function fixedDustPhotos(state: StudioState, asked?: FilmRoll, inView?: FilmRoll) {
  const scans = (photos: FilmAsset[]) => photos.filter((a) => !a.trashedAt && !a.copyOf)
  if (asked) return scans(asked.assets)
  const chosen = new Set(state.selectedAssetIDs),
    selected = chosen.size < 4 ? [] : scans(state.rolls.flatMap((r) => r.assets)).filter((a) => chosen.has(a.id))
  return selected.length >= 4 ? selected : scans(inView?.assets ?? [])
}
