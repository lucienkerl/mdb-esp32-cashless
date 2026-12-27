// Drawing on a picture to answer with it, as in WhatsApp and Telegram: "press here".
// The same tools, colours and sizes as iOS (`Markup` in ChatMediaViews.swift) and
// Android (`Markup` in MarkupEditor.kt); keep the three in step.

export type MarkupTool = 'select' | 'pen' | 'arrow' | 'circle'
export const MARKUP_TOOLS: MarkupTool[] = ['select', 'pen', 'arrow', 'circle']

/** Red, yellow, green, blue, white, black. */
export const MARKUP_COLORS = ['#FF3B30', '#FFCC00', '#34C759', '#0A84FF', '#FFFFFF', '#000000'] as const
export const MARKUP_COLOR_NAMES = ['red', 'yellow', 'green', 'blue', 'white', 'black'] as const

export interface Point { x: number, y: number }
/** `points` are 0..1 of the picture, so the drawing fits the picture at any size. */
export interface MarkupStroke { tool: Exclude<MarkupTool, 'select'>, color: number, points: Point[] }

/** A share of the picture's shorter side, so it looks the same on screen and in the sent photo. */
export function markupLineWidth(width: number, height: number): number {
  return Math.max(2, Math.min(width, height) * 0.012)
}

/** An arrow or a circle needs a little length; a pen tap is a dot. */
export function isMark(stroke: MarkupStroke): boolean {
  if (!stroke.points.length) return false
  if (stroke.tool === 'pen') return true
  const a = stroke.points[0]!
  const b = stroke.points.at(-1)!
  return Math.hypot(b.x - a.x, b.y - a.y) > 0.02
}

/** Lines to draw, in pixels of a picture `width` × `height`; a circle is its box. */
export type Shape = { kind: 'lines', parts: Point[][] } | { kind: 'ellipse', cx: number, cy: number, rx: number, ry: number }

export function markupShape(stroke: MarkupStroke, width: number, height: number): Shape {
  const pts = stroke.points.map(p => ({ x: p.x * width, y: p.y * height }))
  const a = pts[0] ?? { x: 0, y: 0 }
  const b = pts.at(-1) ?? a
  if (stroke.tool === 'circle') {
    return { kind: 'ellipse', cx: (a.x + b.x) / 2, cy: (a.y + b.y) / 2, rx: Math.abs(b.x - a.x) / 2, ry: Math.abs(b.y - a.y) / 2 }
  }
  if (stroke.tool === 'arrow') {
    const w = markupLineWidth(width, height)
    const length = Math.hypot(b.x - a.x, b.y - a.y)
    const head = Math.max(w * 3.5, Math.min(length * 0.3, w * 7))
    const angle = Math.atan2(b.y - a.y, b.x - a.x)
    const wing = (side: number) => ({ x: b.x - head * Math.cos(angle + side), y: b.y - head * Math.sin(angle + side) })
    return { kind: 'lines', parts: [[a, b], [b, wing(-0.5)], [b, wing(0.5)]] }
  }
  return { kind: 'lines', parts: [pts.length === 1 ? [a, { x: a.x + 0.1, y: a.y }] : pts] }
}

export function drawMarkup(ctx: CanvasRenderingContext2D, strokes: MarkupStroke[], width: number, height: number) {
  ctx.lineCap = 'round'
  ctx.lineJoin = 'round'
  ctx.lineWidth = markupLineWidth(width, height)
  for (const stroke of strokes) {
    const shape = markupShape(stroke, width, height)
    ctx.strokeStyle = MARKUP_COLORS[stroke.color] ?? MARKUP_COLORS[0]
    ctx.beginPath()
    if (shape.kind === 'ellipse') {
      ctx.ellipse(shape.cx, shape.cy, shape.rx, shape.ry, 0, 0, Math.PI * 2)
    } else {
      for (const part of shape.parts) part.forEach((p, i) => (i ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y)))
    }
    ctx.stroke()
  }
}

/** Longest side of the sent photo, as for picked photos in the apps. */
export const MARKUP_MAX_EDGE = 2560

export function fitSize(width: number, height: number, maxEdge = MARKUP_MAX_EDGE): { width: number, height: number } {
  const scale = Math.min(1, maxEdge / Math.max(width, height))
  return { width: Math.round(width * scale), height: Math.round(height * scale) }
}

// ── Picking, moving and taking back ─────────────────────────────────────────

/** The lines a stroke is made of, in pixels; a circle as 64 points round. */
export function strokeLines(stroke: MarkupStroke, width: number, height: number): Point[][] {
  const shape = markupShape(stroke, width, height)
  if (shape.kind === 'lines') return shape.parts
  const ring = Array.from({ length: 65 }, (_, i) => {
    const a = (i / 64) * Math.PI * 2
    return { x: shape.cx + shape.rx * Math.cos(a), y: shape.cy + shape.ry * Math.sin(a) }
  })
  return [ring]
}

function distanceToSegment(p: Point, a: Point, b: Point): number {
  const dx = b.x - a.x
  const dy = b.y - a.y
  const len = dx * dx + dy * dy
  const t = len ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

/** The topmost stroke within `tolerance` pixels of `p` (pixels of a `width` × `height` picture), or -1. */
export function hitStroke(strokes: MarkupStroke[], p: Point, width: number, height: number, tolerance: number): number {
  for (let i = strokes.length - 1; i >= 0; i--) {
    for (const line of strokeLines(strokes[i]!, width, height)) {
      const near = line.length === 1
        ? Math.hypot(p.x - line[0]!.x, p.y - line[0]!.y) <= tolerance
        : line.some((q, j) => j > 0 && distanceToSegment(p, line[j - 1]!, q) <= tolerance)
      if (near) return i
    }
  }
  return -1
}

/** `dx`, `dy` as shares of the picture, like the points. */
export function moveStroke(stroke: MarkupStroke, dx: number, dy: number): MarkupStroke {
  return { ...stroke, points: stroke.points.map(p => ({ x: p.x + dx, y: p.y + dy })) }
}

/** Box round a stroke in pixels, with room for the line itself. */
export function strokeBounds(stroke: MarkupStroke, width: number, height: number) {
  const pts = strokeLines(stroke, width, height).flat()
  const pad = markupLineWidth(width, height) / 2 + 6
  const xs = pts.map(p => p.x)
  const ys = pts.map(p => p.y)
  const x = Math.min(...xs) - pad
  const y = Math.min(...ys) - pad
  return { x, y, width: Math.max(...xs) + pad - x, height: Math.max(...ys) + pad - y }
}

/** Every change keeps the drawing before it, so it can be taken back and done again. */
export interface MarkupHistory { strokes: MarkupStroke[], undo: MarkupStroke[][], redo: MarkupStroke[][] }
export const emptyHistory = (): MarkupHistory => ({ strokes: [], undo: [], redo: [] })
export const commitStrokes = (h: MarkupHistory, strokes: MarkupStroke[]): MarkupHistory =>
  ({ strokes, undo: [...h.undo, h.strokes], redo: [] })
export const undoStrokes = (h: MarkupHistory): MarkupHistory =>
  h.undo.length ? { strokes: h.undo.at(-1)!, undo: h.undo.slice(0, -1), redo: [...h.redo, h.strokes] } : h
export const redoStrokes = (h: MarkupHistory): MarkupHistory =>
  h.redo.length ? { strokes: h.redo.at(-1)!, undo: [...h.undo, h.strokes], redo: h.redo.slice(0, -1) } : h
