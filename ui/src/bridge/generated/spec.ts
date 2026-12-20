// Provisional Studio presentation specs. All views use these values.
import type { FilmAdjustments, NormalizedRect, ExportRecipe, CropAspectPreset } from './studio'
export const defaults: FilmAdjustments = {
  exposure: 0.25,
  contrast: 0.08,
  highlights: -0.2,
  shadows: 0.15,
  whites: 0.08,
  blacks: -0.06,
  temperature: 200,
  tint: 5,
  saturation: 0,
  gamma: 0.88,
  preserveSprockets: true,
  borderTone: 'warmWhite',
  negativeConversionMethod: 'densityV1',
  toneModel: 'levelsV1',
}
export const recipe: ExportRecipe = {
  format: 'jpeg',
  bitDepth: 8,
  colorSpace: 'sRGB',
  jpegQuality: 0.95,
  filenameSuffix: '-JNL',
  embedsMetadata: true,
}
export const sizes = [6000, 4096, 3000, 2048, 1600, 1080]
export const ratios: Record<CropAspectPreset, number> = {
  original: 0,
  ratio3x2: 1.5,
  ratio4x3: 4 / 3,
  ratio5x4: 1.25,
  square: 1,
  ratio16x9: 16 / 9,
  ratio6x7: 7 / 6,
  free: 0,
}
export const frame: NormalizedRect = { x: 0.035, y: 0.115, width: 0.93, height: 0.77 }
export const full: NormalizedRect = { x: 0, y: 0, width: 1, height: 1 }
export const stocks = [
  'Kodak Gold 200',
  'Kodak Portra 160',
  'Kodak Portra 400',
  'Kodak ColorPlus 200',
  'Kodak UltraMax 400',
  'Fujicolor C200',
  'Fujifilm Superia 400',
  'CineStill 800T',
  'Ilford HP5 Plus',
  'Kodak Tri-X 400',
  'genericColor',
  'genericBW',
]
export const quality = { standard: 1800, high: 2600, maximum: 3600 }
export const labels = ['none', 'red', 'orange', 'yellow', 'green', 'blue', 'purple']
export const standard = ['conversion', 'tone', 'white', 'grade', 'lut', 'skin', 'border']
export const groups = [...standard, 'masks', 'orientation', 'crop', 'heal']
export const ranges = {
  exposure: [-2, 2, 0.05],
  contrast: [-0.5, 0.5, 0.01],
  highlights: [-1, 1, 0.01],
  shadows: [-1, 1, 0.01],
  whites: [-1, 1, 0.01],
  blacks: [-1, 1, 0.01],
  temperature: [-2000, 2000, 10],
  tint: [-100, 100, 1],
  straightenDegrees: [-45, 45, 0.1],
  keystoneVertical: [-1, 1, 0.01],
  keystoneHorizontal: [-1, 1, 0.01],
  amount: [0, 1, 0.01],
  hue: [0, 360, 1],
  brush: [0.001, 0.08, 0.001],
  radius: [0.0008, 0.15, 0.001],
  localRadius: [0.015, 1, 0.005],
  localEV: [-4, 4, 0.05],
  inset: [0, 0.18, 0.001],
  gap: [0, 0.08, 0.001],
  cross: [0, 0.16, 0.001],
  size: [72, 220, 4],
  quality: [0.5, 1, 0.01],
} as const
