/** The text size of the settings scales every font size and line height in the
 * style sheets, so that no rule has to think of it. Icons are sized by their
 * font size too and stay as they are. */
const fonts = /^(font|font-size|line-height|--(caption|body|strong|subtitle|title))$/
type Declaration = { prop: string; value: string; parent?: object }
export const textSize = {
  postcssPlugin: 'jnl-text-size',
  Declaration(d: Declaration) {
    if (!fonts.test(d.prop) || d.value.includes('--text-size') || /\bsvg\b/.test((d.parent as { selector?: string } | undefined)?.selector ?? '')) return
    const value = d.value.replace(/\b([\d.]+)px/g, 'calc($1px * var(--text-size, 1))')
    if (value !== d.value) d.value = value
  },
}
