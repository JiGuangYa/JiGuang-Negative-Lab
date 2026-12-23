import { expect, it } from 'vitest'
import { clippingOf, percentage } from '../src/Clipping'
import { clipping } from '../src/bridge/generated/spec'

it('matches the shared clipping zones and skips transparent pixels', () => {
  const pixels = new Uint8ClampedArray(
    [[255, 255, 255, 255], [128, 128, 128, 255], [0, 0, 0, 255], [0, 0, 0, 0], [255, 90, 90, 255], [9, 0, 9, 255]].flat(),
  )
  const overlay = new Uint8ClampedArray(pixels.length)
  expect(clippingOf(pixels, overlay)).toEqual({ highlights: 0.4, blownHighlights: 0.2, shadows: 0.4, blockedShadows: 0.2 })
  expect([...overlay.slice(0, 4)]).toEqual([...clipping.highlightColor, clipping.fullOpacity])
  expect([...overlay.slice(4, 8)]).toEqual([0, 0, 0, 0])
  expect([...overlay.slice(20, 24)]).toEqual([...clipping.shadowColor, clipping.channelOpacity])
  expect([0, 0.0004, 0.0123, 0.4567].map(percentage)).toEqual(['0%', '<0.1%', '1.2%', '46%'])
})
