import { describe, expect, it } from 'vitest'
import { commitStrokes, emptyHistory, fitSize, hitStroke, isMark, markupLineWidth, markupShape, moveStroke, redoStrokes, undoStrokes } from '../markup'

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

describe('changing a drawing', () => {
  const arrow = { tool: 'arrow' as const, color: 0, points: [{ x: 0.1, y: 0.5 }, { x: 0.9, y: 0.5 }] }
  const circle = { tool: 'circle' as const, color: 1, points: [{ x: 0.4, y: 0.4 }, { x: 0.6, y: 0.6 }] }

  it('picks the topmost stroke near the finger, on its line and not inside a circle', () => {
    expect(hitStroke([arrow, circle], { x: 500, y: 505 }, 1000, 1000, 16)).toBe(0)
    expect(hitStroke([arrow, circle], { x: 600, y: 500 }, 1000, 1000, 16)).toBe(1)
    expect(hitStroke([arrow, circle], { x: 500, y: 450 }, 1000, 1000, 16)).toBe(-1)
    expect(hitStroke([circle, { ...circle, color: 2 }], { x: 400, y: 500 }, 1000, 1000, 16)).toBe(1)
  })

  it('moves a stroke as a whole', () => {
    const [a, b] = moveStroke(arrow, 0.05, -0.1).points
    expect([a!.x, a!.y, b!.x, b!.y].map(v => Math.round(v * 100) / 100)).toEqual([0.15, 0.4, 0.95, 0.4])
  })

  it('takes changes back and does them again, and a new change forgets what was taken back', () => {
    let h = emptyHistory()
    h = commitStrokes(h, [arrow])
    h = commitStrokes(h, [arrow, circle])
    h = undoStrokes(h)
    expect(h.strokes).toEqual([arrow])
    h = undoStrokes(h)
    expect(h.strokes).toEqual([])
    expect(undoStrokes(h)).toBe(h)
    h = redoStrokes(h)
    expect(h.strokes).toEqual([arrow])
    h = commitStrokes(h, [])
    expect(h.redo).toEqual([])
    expect(redoStrokes(h)).toBe(h)
  })
})
