// The shell supplies one accent for both themes. Keep its hue, moving only as
// far towards white or black as needed for text on a selected pane.
export function readableAccent(hex: string, light: boolean) {
  if (!/^#[0-9a-f]{6}$/i.test(hex)) return
  const rgb = [1, 3, 5].map((start) => parseInt(hex.slice(start, start + 2), 16))
  for (let step = 0; step <= 100; step++) {
    const mixed = rgb.map((v) => Math.round(v + (((light ? 0 : 255) - v) * step) / 100))
    const [r, g, b] = mixed.map((v) => (v <= 10 ? v / 3294.6 : ((v / 255 + 0.055) / 1.055) ** 2.4))
    const luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
    if (light ? luminance <= 0.105 : luminance >= 0.48) {
      return '#' + mixed.map((v) => v.toString(16).padStart(2, '0')).join('')
    }
  }
}
