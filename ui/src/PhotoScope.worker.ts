import type { PhotoScope } from './bridge/generated/studio'

// See JNLCore.PhotoScope. Preview supplies the downsampled display bytes.
self.onmessage = ({ data }: MessageEvent<{ sample: ImageData; scope: PhotoScope }>) => {
  const { sample, scope } = data
  const { width, height, data: p } = sample
  const w = 288, h = 96
  const hits = new Uint32Array(w * h)
  const row = (level: number) => h - 1 - Math.round(level * (h - 1) / 255)
  const round = (v: number) => Math.sign(v) * Math.round(Math.abs(v))
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4
      if (p[i + 3] !== 255) continue
      if (scope === 'parade') {
        for (let c = 0; c < 3; c++) hits[row(p[i + c]) * w + c * h + Math.floor(x * h / width)]++
      } else {
        const luma = 0.2126 * p[i] + 0.7152 * p[i + 1] + 0.0722 * p[i + 2]
        if (scope === 'waveform') hits[row(luma) * w + Math.floor(x * w / width)]++
        else {
          const cb = (p[i + 2] - luma) / (255 * 1.8556)
          const cr = (p[i] - luma) / (255 * 1.5748)
          hits[(h / 2 - round(cr * 88)) * w + w / 2 + round(cb * 88)]++
        }
      }
    }
  const image = new ImageData(w, h)
  hits.forEach((count, i) => {
    const x = i % w, y = Math.floor(i / w), dx = x - w / 2, dy = y - h / 2
    const guide = scope === 'vectorscope'
      ? Math.abs(dx * dx + dy * dy - 44 * 44) < 44 || (!dx && Math.abs(dy) < 44) || (!dy && Math.abs(dx) < 44)
      : y % 24 === 0 || y === h - 1 || (scope === 'parade' && x % h === 0)
    const value = Math.min(255, Math.floor(76 * Math.sqrt(count)))
    for (let c = 0; c < 3; c++) {
      const v = scope === 'parade' && Math.floor(x / h) !== c ? Math.floor(value / 3) : value
      image.data[i * 4 + c] = Math.max(guide ? 52 : 16, v)
    }
    image.data[i * 4 + 3] = 255
  })
  self.postMessage(image)
}
