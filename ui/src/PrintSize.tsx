import { CheckmarkCircle20Regular, Warning20Filled } from '@fluentui/react-icons'
import { useState } from 'react'
import { Pick } from './design/Controls'
import { printPapers, printResolutions, printSides, printUnits } from './bridge/generated/spec'
import type { ExportPrintCheck, ExportPrintSize, PrintLengthUnit } from './bridge/generated/studio'
import { t } from './i18n'
import s from './PrintSize.module.css'

const symbol = { centimetres: 'cm', inches: 'in' }
const round = (side: number) => Math.round(side * 100) / 100
/** "30 × 20 cm 300 dpi", as JNLStudio writes it. */
export const printTitle = (p: ExportPrintSize) =>
  `${round(p.longSide)} × ${round(p.shortSide)} ${symbol[p.unit]} ${p.pixelsPerInch} dpi`

/** Keeps what is being typed and passes on every length that makes sense. */
function Side({ value, unit, label, change }: { value: number; unit: PrintLengthUnit; label: string; change: (value: number) => void }) {
  const [text, write] = useState<string>()
  const [least, most] = printSides[unit]
  return (
    <input
      type="number"
      min={least}
      max={most}
      step="any"
      aria-label={label}
      value={text ?? String(round(value))}
      onChange={(e) => {
        write(e.target.value)
        const side = parseFloat(e.target.value)
        if (side >= least && side <= most) change(side)
      }}
      onBlur={() => write(undefined)}
    />
  )
}

/** The paper, how finely it is printed, and what the pixels are enough for. */
export function PrintSize({ size, change, check, photos }: {
  size: ExportPrintSize
  change: (size: ExportPrintSize) => void
  check?: ExportPrintCheck
  photos: number
}) {
  const papers = printPapers[size.unit].map((p) => p.join(' × ')),
    paper = `${size.longSide} × ${size.shortSide}`,
    known = papers.includes(paper)
  const measure = (unit: PrintLengthUnit) => {
    if (unit === size.unit) return
    const factor = unit === 'centimetres' ? 2.54 : 1 / 2.54
    change({ ...size, unit, longSide: round(size.longSide * factor), shortSide: round(size.shortSide * factor) })
  }
  const pixels = check && `${check.width} × ${check.height} px`
  return (
    <div className={s.print} role="group" aria-label={t('export.print.option')}>
      <Pick
        data-feature="export.print.paper"
        value={known ? paper : 'custom'}
        options={known ? papers : [...papers, 'custom']}
        format={(v) => (v === 'custom' ? t('export.print.custom') : v + ' ' + symbol[size.unit])}
        change={(v) => {
          const [longSide, shortSide] = v.split(' × ').map(Number)
          if (shortSide) change({ ...size, longSide, shortSide })
        }}
      />
      <Pick
        data-feature="export.print.resolution"
        value={String(size.pixelsPerInch)}
        options={[...new Set([...printResolutions, size.pixelsPerInch])].sort((a, b) => a - b).map(String)}
        format={(v) => t('export.print.dpi', v)}
        change={(v) => change({ ...size, pixelsPerInch: +v })}
      />
      <div className={'row ' + s.sides} data-feature="export.print.sides">
        <span className="grow">{t('export.print.sides')}</span>
        <Side label={t('export.print.long')} unit={size.unit} value={size.longSide} change={(longSide) => change({ ...size, longSide })} />
        <span aria-hidden="true">×</span>
        <Side label={t('export.print.short-side')} unit={size.unit} value={size.shortSide} change={(shortSide) => change({ ...size, shortSide })} />
        <Pick compact data-feature="export.print.unit" value={size.unit} options={printUnits} format={(v) => t('unit.' + v)} change={measure} />
      </div>
      <small>{t('export.print.hint')}</small>
      {check && (
        <div className={'row ' + (check.tooSmall ? 'warn' : '')} data-feature="export.print.result" aria-live="polite">
          {check.tooSmall ? <Warning20Filled /> : <CheckmarkCircle20Regular />}
          <span className="grow">
            {check.tooSmall
              ? photos === 1
                ? t('export.print.short', pixels!, check.pixelsPerInch)
                : t('export.print.shortSome', check.tooSmall, pixels!, check.pixelsPerInch)
              : photos === 1
                ? pixels
                : t('export.print.fits', pixels!)}
          </span>
        </div>
      )}
    </div>
  )
}
