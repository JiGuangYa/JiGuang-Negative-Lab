// Display-luminance high pass, as in JNLCore.DustView.
export function paintDust(source: HTMLCanvasElement, target: HTMLCanvasElement, sensitivity: number) {
  const { width, height } = source
  target.width = width
  target.height = height
  const input = source.getContext('2d')!
  const p = input.getImageData(0, 0, width, height, { colorSpace: input.getContextAttributes().colorSpace }).data
  const output = target.getContext('2d')!
  const image = output.createImageData(width, height)
  const gain = 2 + 12 * sensitivity
  const luma = (i: number) => 54 * p[i] + 183 * p[i + 1] + 19 * p[i + 2]
  const sample = (j: number, centre: number) => p[j + 3] === 255 ? luma(j) : centre
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const i = 4 * (y * width + x)
      if (p[i + 3] !== 255) continue
      const c = luma(i)
      const horizontal = sample(i - Math.min(2, x) * 4, c) + sample(i + Math.min(2, width - 1 - x) * 4, c)
      const vertical = sample(i - Math.min(2, y) * width * 4, c) + sample(i + Math.min(2, height - 1 - y) * width * 4, c)
      image.data[i] = image.data[i + 1] = image.data[i + 2] = Math.floor(Math.abs(4 * c - horizontal - vertical) * gain / 1024)
      image.data[i + 3] = 255
    }
  output.putImageData(image, 0, 0)
}
