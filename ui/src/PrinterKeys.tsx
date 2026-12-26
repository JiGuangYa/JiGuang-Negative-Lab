import { Dismiss16Regular } from '@fluentui/react-icons'
import { B } from './design/Controls'
import { t } from './i18n'
import { shownValue } from './film'
import { command, current, useUI } from './store'
import { fineTune, keyTitle, printerKeys, showsPrinter } from './commands'
import type { FineTuneControl } from './bridge/generated/studio'
import s from './PrinterKeys.module.css'

const controls: FineTuneControl[] = ['exposure', 'contrast', 'tint', 'temperature']
const digits = { exposure: 2, contrast: 2, tint: 0, temperature: 0 }

/** Which key does what, and where the sliders are now. The keys can also be
 *  clicked; Shift takes a third of the step there as well. */
export function PrinterKeys() {
  const shown = useUI(showsPrinter),
    printer = useUI((s) => s.state.printer),
    d = useUI((s) => current(s)?.adjustments)
  if (!shown || !d) return null
  const text = (control: FineTuneControl) => {
    const value = +shownValue(control, d[control]).toFixed(digits[control])
    return (value > 0 ? '+' : value < 0 ? '−' : '') + Math.abs(value).toFixed(digits[control])
  }
  const key = (control: FineTuneControl, up: boolean) => {
    const name = `fineTune.${control}.${up ? 'up' : 'down'}`,
      letter = Object.keys(printerKeys).find((k) => printerKeys[k] === name) ?? ''
    return (
      <button
        type="button"
        className="ghost"
        data-key={name}
        aria-label={t('command.' + name)}
        aria-keyshortcuts={letter.toUpperCase()}
        onClick={(e) => fineTune(name, e.shiftKey)}
      >
        <kbd>{keyTitle(letter)}</kbd>
        {t('command.' + name)}
      </button>
    )
  }
  const changed = printer?.changed
  return (
    <section className={'floating ' + s.legend} data-feature="edit.fine-tune" aria-label={t('edit.printer-keys')}>
      <header>
        <strong>{t('edit.printer-keys')}</strong>
        <B
          data-feature="edit.printer-keys"
          icon={<Dismiss16Regular />}
          label={t('printer.end')}
          onClick={() => command({ type: 'printerKeys' })}
        />
      </header>
      {controls.map((control) => {
        const now = changed === control
        return (
          <div key={control} className={s.row}>
            {key(control, true)}
            {key(control, false)}
            <output
              aria-label={t('inspector.' + control)}
              data-changed={now || undefined}
              data-limit={(now && printer?.isAtLimit) || undefined}
            >
              {now && printer?.isAtLimit && <small>{t('printer.limit')} </small>}
              {text(control)}
            </output>
          </div>
        )
      })}
      <small className="dim">{t('printer.third')}</small>
      <span role="status" className={s.spoken}>
        {changed && t('inspector.' + changed) + ' ' + text(changed) + (printer?.isAtLimit ? ' ' + t('printer.limit') : '')}
      </span>
    </section>
  )
}
