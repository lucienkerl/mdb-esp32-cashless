import { describe, expect, it } from 'vitest'
import { fitSize, isMark, markupLineWidth, markupShape } from '../markup'

describe('drawing on a picture', () => {
  it('draws as thick as a share of the shorter side, never thinner than 2 px', () => {
    expect(markupLineWidth(1000, 500)).toBe(6)
    expect(markupLineWidth(100, 50)).toBe(2)
  })

  it('takes a tap with the pen as a dot, but not as an arrow or a circle', () => {
    expect(isMark({ tool: 'pen', color: 0, points: [{ x: 0.5, y: 0.5 }] })).toBe(true)
    expect(isMark({ tool: 'arrow', color: 0, points: [{ x: 0.5, y: 0.5 }, { x: 0.51, y: 0.5 }] })).toBe(false)
    expect(isMark({ tool: 'circle', color: 0, points: [{ x: 0.1, y: 0.1 }, { x: 0.3, y: 0.3 }] })).toBe(true)
    expect(isMark({ tool: 'pen', color: 0, points: [] })).toBe(false)
  })

  it('puts the arrow head at the end, pointing back along the line', () => {
    const shape = markupShape({ tool: 'arrow', color: 0, points: [{ x: 0, y: 0.5 }, { x: 1, y: 0.5 }] }, 1000, 1000)
    expect(shape.kind).toBe('lines')
    if (shape.kind !== 'lines') return
    const [line, left, right] = shape.parts
    expect(line).toEqual([{ x: 0, y: 500 }, { x: 1000, y: 500 }])
    // Head length: 30 % of the line, at most 7 line widths (12 px each).
    for (const wing of [left!, right!]) {
      expect(wing[0]).toEqual({ x: 1000, y: 500 })
      expect(Math.hypot(wing[1]!.x - 1000, wing[1]!.y - 500)).toBeCloseTo(84)
      expect(wing[1]!.x).toBeLessThan(1000)
    }
    expect(left![1]!.y).toBeCloseTo(1000 - right![1]!.y)
  })

  it('draws a circle in the box from where it started to where it ended, either way round', () => {
    const shape = markupShape({ tool: 'circle', color: 0, points: [{ x: 0.6, y: 0.8 }, { x: 0.2, y: 0.4 }] }, 100, 50)
    expect(shape).toEqual({ kind: 'ellipse', cx: 40, cy: 30, rx: 20, ry: 10 })
  })

  it('sends at most 2560 px on the longest side, never larger than the picture', () => {
    expect(fitSize(5120, 2560)).toEqual({ width: 2560, height: 1280 })
    expect(fitSize(800, 600)).toEqual({ width: 800, height: 600 })
  })
})
