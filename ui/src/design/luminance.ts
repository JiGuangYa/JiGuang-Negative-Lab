// Reuse the histogram samples after presentation. Reading a full canvas
// from the compositor during a gesture would put a barrier on every frame.
export function tintGlass(
  viewport: HTMLElement,
  sample: ImageData,
  clip: { x: number; y: number; width: number; height: number },
) {
  const matrix = viewport.querySelector('svg')?.getScreenCTM()?.inverse()
  if (!matrix) return
  const { data, width, height } = sample
  const groups = viewport.parentElement!.querySelectorAll<HTMLElement>('.floating')
  const readings = Array.from(groups, (group) => {
    const b = group.getBoundingClientRect()
    let total = 0,
      count = 0
    for (let i = 1; i <= 7; i++)
      for (let j = 1; j <= 3; j++) {
        const p = new DOMPoint(b.x + (i * b.width) / 8, b.y + (j * b.height) / 4).matrixTransform(matrix)
        if (p.x < clip.x || p.x >= clip.x + clip.width || 1 - p.y < clip.y || 1 - p.y >= clip.y + clip.height)
          continue
        const n = 4 * (Math.floor(p.y * height) * width + Math.floor(p.x * width))
        if (!data[n + 3]) continue
        total += 0.2126 * data[n] + 0.7152 * data[n + 1] + 0.0722 * data[n + 2]
        count++
      }
    return count ? (total / count > 144 ? 'bright' : 'dark') : 'stage'
  })
  groups.forEach((group, index) => (group.dataset.luma = readings[index]))
}

/** The same for finished pictures in several places, as in a comparison. */
export function tintOver(root: HTMLElement, samples: WeakMap<HTMLCanvasElement, ImageData>) {
  const layers = Array.from(root.querySelectorAll('canvas'), (canvas) => ({ sample: samples.get(canvas), box: canvas.getBoundingClientRect() }))
    .filter((layer) => layer.sample && layer.box.width)
  const groups = root.parentElement!.querySelectorAll<HTMLElement>('.floating')
  const readings = Array.from(groups, (group) => {
    const b = group.getBoundingClientRect()
    let total = 0,
      count = 0
    for (let i = 1; i <= 7; i++)
      for (let j = 1; j <= 3; j++) {
        const x = b.x + (i * b.width) / 8,
          y = b.y + (j * b.height) / 4
        const layer = layers.find(({ box }) => x >= box.left && x < box.right && y >= box.top && y < box.bottom)
        if (!layer) continue
        const { data, width, height } = layer.sample!
        const n = 4 * (Math.floor(((y - layer.box.top) / layer.box.height) * height) * width +
          Math.floor(((x - layer.box.left) / layer.box.width) * width))
        total += 0.2126 * data[n] + 0.7152 * data[n + 1] + 0.0722 * data[n + 2]
        count++
      }
    return count ? (total / count > 144 ? 'bright' : 'dark') : 'stage'
  })
  groups.forEach((group, index) => (group.dataset.luma = readings[index]))
}
