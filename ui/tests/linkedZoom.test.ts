import { expect, it } from 'vitest'
import { linkedFit, moveIn, paneOf, toggleIn, zoomIn } from '../src/linkedZoom'

// The same numbers as LinkedZoomTests.swift.
it('keeps the place under the pointer in every cell', () => {
  const l = zoomIn(linkedFit, 'a', 4, 5, 0.2, -0.1)
  expect(l.shared.x).toBeCloseTo(-0.6)
  expect(l.shared.y).toBeCloseTo(0.3)
  expect(paneOf(l, 'b')).toEqual(paneOf(l, 'a'))
})
it('stays within its limits', () => {
  expect(moveIn(linkedFit, 'a', 1, 1, false)).toBe(linkedFit)
  expect(zoomIn(linkedFit, 'a', 100, 2).shared.z).toBe(6)
  const l = moveIn(zoomIn(linkedFit, 'a', 100, 5), 'a', 99, -99, false)
  expect(l.shared).toEqual({ z: 10, x: 4.5, y: -4.5 })
  expect(toggleIn(l, 'a', 5).shared.z).toBe(1)
  expect(toggleIn(linkedFit, 'a', 0.7).shared.z).toBe(2)
})
it('keeps the distance of a photo moved alone', () => {
  let l = moveIn(zoomIn(linkedFit, 'a', 4, 4), 'b', 0.4, 0, true)
  l = zoomIn(l, 'a', 8, 4, 0.1, 0.1)
  expect(paneOf(l, 'b').x - paneOf(l, 'a').x).toBeCloseTo(0.8)
  l = moveIn(l, 'b', 1, 0, false)
  expect(paneOf(l, 'b').x).toBeCloseTo(1)
  expect(paneOf(l, 'a').x).toBeCloseTo(0.2)
  l = toggleIn(toggleIn(l, 'a', 4), 'a', 4)
  expect(paneOf(l, 'b').x - paneOf(l, 'a').x).toBeCloseTo(0.4)
  expect(moveIn(l, 'b', l.shared.x, l.shared.y, true).nudges).toEqual({})
})
