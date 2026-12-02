/**
 * Geometry and text helpers for vinyl stickers (print-then-cut on an xTool or
 * any cutting plotter). Everything is in millimetres. Text is emitted as
 * outlines from `inter-glyphs.json` so a file looks the same in xTool
 * Creative Space, Inkscape or Illustrator without the font installed.
 *
 * Pure and DOM-free: unit-tested in `__tests__/vinyl.test.ts`.
 */

export type GlyphWeight = 'Medium' | 'SemiBold' | 'Bold'

export interface GlyphData {
  upm: number
  capHeight: number
  weights: Record<GlyphWeight, Record<string, [number, string]>>
}

/** Brand colours (BRANDING.md). */
export const C = {
  slate: '#0F172A',
  slate700: '#334155',
  slate500: '#64748B',
  slate400: '#94A3B8',
  slate300: '#CBD5E1',
  lime: '#A3E635',
  /** lime-700: the accent on white, where lime-400 is unreadable. */
  limeDark: '#4D7C0F',
  white: '#FFFFFF',
  /** Cut contour. Red hairline is the convention xTool and most cutters expect. */
  cut: '#FF0000',
} as const

/** A cut contour, kept as a shape (not a path string) so DXF can be written from it. */
export type CutShape =
  | { kind: 'rrect', x: number, y: number, w: number, h: number, r: number }
  | { kind: 'circle', cx: number, cy: number, r: number }

/** One sticker: canvas size, print elements (SVG markup) and cut contours. */
export interface Sticker {
  w: number
  h: number
  title: string
  print: string[]
  cut: CutShape[]
}

const n = (v: number) => {
  const s = v.toFixed(3)
  return s.includes('.') ? s.replace(/0+$/, '').replace(/\.$/, '') : s
}

// ── text ────────────────────────────────────────────────────────────────

/** Glyph for a character, falling back to "?" for anything not exported. */
function glyph(g: GlyphData, weight: GlyphWeight, ch: string): [number, string] {
  const set = g.weights[weight]
  return set[ch] ?? set['?']!
}

export function textWidth(g: GlyphData, s: string, cap: number, weight: GlyphWeight = 'Bold', spacing = 0): number {
  const k = cap / g.capHeight
  let w = 0
  for (const ch of s) w += glyph(g, weight, ch)[0] * k
  return w + spacing * Math.max([...s].length - 1, 0)
}

/**
 * Rewrites a glyph path (font units, y up) into sticker millimetres (y down)
 * with the origin at (ox, oy). SVGPathPen emits absolute M/L/H/V/Q/C/Z only.
 */
export function transformGlyphPath(d: string, ox: number, oy: number, k: number): string {
  const tokens = d.match(/[MLHVQCZ]|-?\d*\.?\d+(?:e-?\d+)?/gi) ?? []
  let out = ''
  let cmd = ''
  let i = 0
  const num = () => Number(tokens[i++])
  while (i < tokens.length) {
    const t = tokens[i]!
    if (/^[A-Za-z]$/.test(t)) {
      cmd = t.toUpperCase()
      i++
      out += cmd
      if (cmd === 'Z') continue
    }
    if (cmd === 'H') { out += `${n(ox + num() * k)} `; continue }
    if (cmd === 'V') { out += `${n(oy - num() * k)} `; continue }
    const pairs = cmd === 'C' ? 3 : cmd === 'Q' ? 2 : 1
    for (let p = 0; p < pairs; p++) {
      const x = num()
      const y = num()
      out += `${n(ox + x * k)} ${n(oy - y * k)} `
    }
  }
  return out.trim()
}

export interface TextOpts {
  weight?: GlyphWeight
  anchor?: 'start' | 'middle' | 'end'
  spacing?: number
  /** Shrinks the text until it fits this width. */
  maxWidth?: number
}

/** Text as one filled `<path>`; (x, y) is the baseline point given by `anchor`, `cap` the capital height. */
export function text(g: GlyphData, s: string, x: number, y: number, cap: number, fill: string, opts: TextOpts = {}): string {
  const weight = opts.weight ?? 'Bold'
  const spacing = opts.spacing ?? 0
  if (opts.maxWidth) {
    const w = textWidth(g, s, cap, weight, spacing)
    if (w > opts.maxWidth) cap *= opts.maxWidth / w
  }
  const k = cap / g.capHeight
  const w = textWidth(g, s, cap, weight, spacing)
  let cx = x + (opts.anchor === 'middle' ? -w / 2 : opts.anchor === 'end' ? -w : 0)
  const parts: string[] = []
  for (const ch of s) {
    const [adv, d] = glyph(g, weight, ch)
    if (d) parts.push(transformGlyphPath(d, cx, y, k))
    cx += adv * k + spacing
  }
  return parts.length ? `<path fill="${fill}" d="${parts.join('')}"/>` : ''
}

// ── shapes ──────────────────────────────────────────────────────────────

export function rrectD(x: number, y: number, w: number, h: number, r: number): string {
  r = Math.min(r, w / 2, h / 2)
  if (r <= 0) return `M${n(x)} ${n(y)}H${n(x + w)}V${n(y + h)}H${n(x)}Z`
  return `M${n(x + r)} ${n(y)}H${n(x + w - r)}A${n(r)} ${n(r)} 0 0 1 ${n(x + w)} ${n(y + r)}`
    + `V${n(y + h - r)}A${n(r)} ${n(r)} 0 0 1 ${n(x + w - r)} ${n(y + h)}H${n(x + r)}`
    + `A${n(r)} ${n(r)} 0 0 1 ${n(x)} ${n(y + h - r)}V${n(y + r)}A${n(r)} ${n(r)} 0 0 1 ${n(x + r)} ${n(y)}Z`
}

export function circleD(cx: number, cy: number, r: number): string {
  return `M${n(cx - r)} ${n(cy)}A${n(r)} ${n(r)} 0 1 0 ${n(cx + r)} ${n(cy)}A${n(r)} ${n(r)} 0 1 0 ${n(cx - r)} ${n(cy)}Z`
}

export function cutD(s: CutShape): string {
  return s.kind === 'rrect' ? rrectD(s.x, s.y, s.w, s.h, s.r) : circleD(s.cx, s.cy, s.r)
}

export function rect(x: number, y: number, w: number, h: number, fill: string, r = 0, extra = ''): string {
  return `<path fill="${fill}"${extra ? ` ${extra}` : ''} d="${rrectD(x, y, w, h, r)}"/>`
}

/** VMflow mark (brand/logo-mark.svg) without its background; `bars` colours the two white bars. */
export function logo(x: number, y: number, size: number, bars: string = C.white, accent: string = C.lime): string {
  const s = size / 48
  return `<g transform="translate(${n(x)} ${n(y)}) scale(${n(s)})"><g transform="translate(8,11)">`
    + `<rect x="0" y="0" width="5" height="22" rx="1.5" fill="${bars}"/>`
    + `<rect x="8" y="0" width="5" height="14" rx="1.5" fill="${bars}"/>`
    + `<rect x="16" y="0" width="5" height="22" rx="1.5" fill="${accent}"/>`
    + `<rect x="24" y="0" width="5" height="14" rx="1.5" fill="${accent}"/>`
    + `<path d="M0 28 L30 28 M26.5 25 L30 28 L26.5 31" stroke="${accent}" stroke-width="2.5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`
    + '</g></g>'
}

/** QR modules as one path of row runs. `modules[row][col]` true = dark. */
export function qrPath(modules: boolean[][], x: number, y: number, size: number, fill: string = C.slate): string {
  const u = size / modules.length
  const d: string[] = []
  modules.forEach((row, j) => {
    let i = 0
    while (i < row.length) {
      if (!row[i]) { i++; continue }
      const s = i
      while (i < row.length && row[i]) i++
      d.push(`M${n(x + s * u)} ${n(y + j * u)}h${n((i - s) * u)}v${n(u)}h${n(-(i - s) * u)}Z`)
    }
  })
  return `<path fill="${fill}" d="${d.join('')}"/>`
}

/** Contactless symbol: `count` concentric arcs opening towards `angle` (degrees, 0 = right). */
export function waves(cx: number, cy: number, r0: number, color: string, opts: { count?: number, step?: number, width?: number, angle?: number, spread?: number } = {}): string {
  const { count = 3, step = 1.5, width = 0.8, angle = 45, spread = 70 } = opts
  let out = ''
  for (let i = 0; i < count; i++) {
    const r = r0 + i * step
    const a0 = ((angle - spread / 2) * Math.PI) / 180
    const a1 = ((angle + spread / 2) * Math.PI) / 180
    out += `<path d="M${n(cx + r * Math.cos(a0))} ${n(cy - r * Math.sin(a0))}A${n(r)} ${n(r)} 0 0 0 ${n(cx + r * Math.cos(a1))} ${n(cy - r * Math.sin(a1))}" `
      + `fill="none" stroke="${color}" stroke-width="${n(width)}" stroke-linecap="round"/>`
  }
  return out
}

/** Shifts a sticker by (dx, dy): used to lay several out on one sheet. */
export function offsetSticker(s: Sticker, dx: number, dy: number): { print: string, cut: CutShape[] } {
  return {
    print: `<g transform="translate(${n(dx)} ${n(dy)})">${s.print.join('')}</g>`,
    cut: s.cut.map(c => c.kind === 'rrect'
      ? { ...c, x: c.x + dx, y: c.y + dy }
      : { ...c, cx: c.cx + dx, cy: c.cy + dy }),
  }
}

export { n as fmt }
