import { expect, it } from 'vitest'
import { curveValues, isLine, line, movePoint, removePoint, takePoint } from '../src/bridge/curve'
import { curveLimits, curveStyles } from '../src/bridge/generated/spec'

const bend = [{ x: 0, y: 0 }, { x: 0.25, y: 0.17 }, { x: 0.75, y: 0.835 }, { x: 1, y: 1 }]

it('draws the curve the renderers use', () => {
  // The same numbers are checked in Tests/JNLCoreTests/ToneCurveTests.swift.
  const expected = [0, 0.060075, 0.17, 0.350701, 0.503643, 0.835, 0.941997, 1]
  curveValues(bend, [0, 0.1, 0.25, 0.4, 0.5, 0.75, 0.9, 1]).forEach((v, i) => expect(v).toBeCloseTo(expected[i], 5))
  expect(curveValues([{ x: 0.2, y: 0.05 }, { x: 0.8, y: 0.9 }], [0, 0.2, 0.9])).toEqual([0.05, 0.05, 0.9])
  expect(curveStyles[0].id).toBe('linear')
  expect(isLine(curveStyles[0].points)).toBe(true)
  expect(curveStyles.slice(1).some((s) => isLine(s.points))).toBe(false)
})

it('never jumps on a press and lets a point go outside', () => {
  const grab = takePoint({ x: 0.26, y: 0.2 }, bend, 0.06)!
  expect(grab.index).toBe(1)
  expect(grab.at({ x: 0.26, y: 0.2 }).points[1].y).toBeCloseTo(0.17, 12)
  const added = takePoint({ x: 0.5, y: 0.95 }, bend, 0.06)!
  expect(added.index).toBe(2)
  expect(added.at({ x: 0.5, y: 1 }).points[2].y).toBeCloseTo(0.503643 + 0.05, 5)
  const above = takePoint({ x: 0.26, y: 0.6 }, bend, 0.06)!
  expect(above.index).toBe(1)
  expect(above.at({ x: 0.26, y: 0.7 }).points[1].y).toBeCloseTo(0.27, 12)
  expect(takePoint({ x: 0.9, y: 0.3 }, [line[0], { x: 0.8, y: 1 }], 0.02)!.index).toBe(2)
  expect(grab.at({ x: 0.25, y: 1.3 })).toEqual({ points: bend.toSpliced(1, 1) })
  expect(takePoint({ x: 0, y: 0 }, bend, 0.05)!.at({ x: -1, y: -1 }).points[0]).toEqual(line[0])
  expect(movePoint(1, { x: 0.9, y: 2 }, bend)[1]).toEqual({ x: 0.75 - curveLimits.gap, y: 1 })
  expect(removePoint(3, bend.with(3, { x: 0.9, y: 0.8 }))[3]).toEqual(line[1])
  const full = Array.from({ length: curveLimits.points }, (_, i) => ({ x: i / 9, y: i / 9 }))
  expect(takePoint({ x: 0.17, y: 0.9 }, full, 0.02)).toBeUndefined()
})
