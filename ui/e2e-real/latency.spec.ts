import { test, expect } from '@playwright/test'
import { convert, negative, run, sandbox } from './host'
import { click, feature } from '../e2e/helpers'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'

test('input to draft and settled frame on a 24 MP scan', async () => {
  test.skip(process.env.JNL_LATENCY !== '1', 'Requires a physical workstation')
  const root = sandbox()
  await run(root, [[negative(root, 6000, 4000)]], async (page) => {
    await convert(page)
    const canvas = page.locator('main canvas').first()
    await expect
      .poll(() => canvas.evaluate((c) => (c as HTMLCanvasElement).width), {
        timeout: 30000,
      })
      .toBe(1800)
    // Let the initial conversion and its analysis commit before the drag.
    await page.waitForTimeout(1600)
    const slider = feature(page, 'inspector.develop.exposure').locator('input[type=range]')
    const samples = await page.evaluateHandle((trace) => {
      const times = {
        inputs: 0,
        draft: [] as number[],
        upload: [] as number[],
        displayed: [] as number[],
        full: [] as number[],
        events: [] as [number, string][],
      }
      if (trace)
        document.addEventListener('pointerup', (e) => times.events.push([performance.timeOrigin + e.timeStamp, 'pointerup']))
      const put = CanvasRenderingContext2D.prototype.putImageData
      const main = document.querySelector('main canvas')
      let input = 0,
        consumed = 0
      document.addEventListener(
        'input',
        (event) => {
          const target = event.target
          if (
            !(target instanceof HTMLInputElement) ||
            !target.matches('[data-feature="inspector.develop.exposure"] input[type=range]')
          )
            return
          input = event.timeStamp
          if (trace) times.events.push([performance.timeOrigin + input, 'input'])
          times.inputs++
        },
        true,
      )
      CanvasRenderingContext2D.prototype.putImageData = function (
        this: CanvasRenderingContext2D,
        ...args: Parameters<typeof put> | [ImageData, number, number]
      ) {
        Reflect.apply(put, this, args)
        if (this.canvas !== main || !input) return
        const start = input
        if (this.canvas.width === 320 && consumed !== input) {
          consumed = input
          times.upload.push(performance.now() - start)
          // Earliest rendering opportunity after putImageData. This includes
          // renderer, IPC, upload and compositor scheduling, not panel scanout.
          requestAnimationFrame(() => {
            times.draft.push(performance.now() - start)
            requestAnimationFrame(() => times.displayed.push(performance.now() - start))
          })
        } else if (this.canvas.width === 1800) {
          if (trace) times.events.push([performance.timeOrigin + performance.now(), 'upload'])
          requestAnimationFrame(() => {
            requestAnimationFrame(() => {
              if (input === start) {
                times.full.push(performance.now() - start)
                if (trace) times.events.push([performance.timeOrigin + start + times.full.at(-1)!, 'paint'])
                input = 0
              }
            })
          })
        }
      }
      return times
    }, process.env.JNL_PREVIEW_TRACE === '1')
    for (let drag = 0; drag < 3; drag++) {
      // Editing clears the active preset. Its summary can disappear above
      // the slider, moving the target before the following gesture.
      await slider.scrollIntoViewIfNeeded()
      const box = (await slider.boundingBox())!
      const y = box.y + box.height / 2
      const before = await samples.evaluate((t) => t.inputs)
      await page.mouse.move(box.x + box.width * 0.29, y)
      await page.mouse.down()
      for (let i = 0; i < 30; ++i) {
        await page.mouse.move(box.x + box.width * (0.3 + i * 0.014), y)
        await page.waitForTimeout(22)
      }
      await page.mouse.up()
      const count = await samples.evaluate((t) => t.inputs)
      expect(count - before).toBeGreaterThanOrEqual(28)
      await expect.poll(() => samples.evaluate((t) => t.full.length), { timeout: 10000 }).toBe(drag + 1)
    }
    const data = await samples.jsonValue()
    if (data.events.length)
      writeFileSync(join(root, 'dom.log'), data.events.map(([ms, event]) => `preview ${ms} ${event}\n`).join(''))
    const p95 = (a: number[]) => a.sort((x, y) => x - y)[Math.ceil(a.length * 0.95) - 1]
    console.log(
      '24 MP latency (ms)',
      JSON.stringify({
        inputs: data.inputs,
        draws: data.draft.length,
        uploadP95: p95(data.upload),
        draftP95: p95(data.draft),
        postPaintP95: p95(data.displayed),
        refine: data.full,
      }),
    )
    await click(page, 'preview.detail')
    await expect(page.locator('main canvas').nth(1)).toBeVisible()
    expect(data.draft.length).toBeGreaterThanOrEqual(data.inputs * 0.9)
    expect(p95(data.displayed)).toBeLessThanOrEqual(50)
    expect(Math.max(...data.full)).toBeLessThanOrEqual(300)
  })
})
