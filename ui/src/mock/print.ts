import type { ExportPrintCheck, ExportPrintSize } from '../bridge/generated/studio'

/** Every scan of the mock library has 6000 × 4000 pixels. */
export function printCheck(p: ExportPrintSize, photos: number): ExportPrintCheck {
  const inch = p.unit === 'inches' ? 1 : 2.54,
    long = Math.max(p.longSide, p.shortSide) / inch,
    short = Math.min(p.longSide, p.shortSide) / inch,
    scale = Math.min(1, (long * p.pixelsPerInch) / 6000, (short * p.pixelsPerInch) / 4000),
    width = Math.round(6000 * scale),
    height = Math.round(4000 * scale),
    pixelsPerInch = Math.min(p.pixelsPerInch, Math.round(Math.max(width / long, height / short)))
  return { width, height, pixelsPerInch, tooSmall: pixelsPerInch < p.pixelsPerInch ? photos : 0 }
}
