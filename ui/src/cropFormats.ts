import { cropOptions } from './bridge/generated/spec'
import type { CropAspectPreset, FrameCrop } from './bridge/generated/studio'
import { t } from './i18n'

export const cropPreset = (crop?: FrameCrop) => crop?.format ?? crop?.aspect
export const cropChoices = (near?: CropAspectPreset) =>
  [...cropOptions].sort((a, b) => Number(b.id === near) - Number(a.id === near) || Number(!!b.size) - Number(!!a.size))
export function cropTitle(id: CropAspectPreset, near?: CropAspectPreset) {
  return [t(id), cropOptions.find((o) => o.id === id)?.size, id === near && t('crop.near')].filter(Boolean).join(' · ')
}
