/**
 * Vinyl sticker designs for the machine (print-then-cut on an xTool M2 or any
 * cutting plotter). Each design returns a `Sticker` in millimetres: print
 * elements plus the cut contour. The canvas has a margin around the cut line,
 * and dark designs print 1.5 mm past it (bleed) so a small registration offset
 * shows no white edge. Light designs print only text and lines: less ink.
 */
import type { CutShape, GlyphData, Sticker } from './svgkit'
import { C, logo, qrPath, rect, rrectD, text, waves } from './svgkit'

export type VinylDesignId =
  | 'qr-portrait'
  | 'qr-landscape'
  | 'cashless'
  | 'cashless-qr'
  | 'pay-here-right'
  | 'pay-here-left'
  | 'pay-here-down'

export type VinylTheme = 'dark' | 'light'

/** The QR a design shows: the machine page, or the page's fault form. */
export type VinylQrTarget = 'page' | 'problem' | null

export interface VinylDesign {
  id: VinylDesignId
  /** Cut size in mm (without the canvas margin). */
  w: number
  h: number
  qr: VinylQrTarget
  /** Shows the machine name (so a stack of printed stickers can be told apart). */
  showsName: boolean
}

export const VINYL_DESIGNS: VinylDesign[] = [
  { id: 'qr-portrait', w: 60, h: 100, qr: 'page', showsName: true },
  { id: 'qr-landscape', w: 95, h: 42, qr: 'page', showsName: true },
  { id: 'cashless', w: 90, h: 120, qr: null, showsName: false },
  { id: 'cashless-qr', w: 90, h: 152, qr: 'problem', showsName: false },
  { id: 'pay-here-right', w: 80, h: 22, qr: null, showsName: false },
  { id: 'pay-here-left', w: 80, h: 22, qr: null, showsName: false },
  { id: 'pay-here-down', w: 80, h: 22, qr: null, showsName: false },
]

export function vinylDesign(id: VinylDesignId): VinylDesign {
  return VINYL_DESIGNS.find(d => d.id === id) ?? VINYL_DESIGNS[0]!
}

/** Every visible word, so the sticker follows the sheet language. */
export interface VinylStrings {
  scanTitle1: string
  scanTitle2: string
  scanTitleOneLine: string
  stock: string
  problem: string
  cashless1: string
  cashless2: string
  howTo1: string
  howTo2: string
  problemTitle: string
  problemLine1: string
  problemLine2: string
  problemLine3: string
  footer: string
  payHere: string
  payHereMethods: string
  cashlessTag: string
}

export interface VinylInput {
  design: VinylDesignId
  theme: VinylTheme
  strings: VinylStrings
  glyphs: GlyphData
  /** QR modules for the design's target (`qrModules[row][col]`), when it has one. */
  qrModules?: boolean[][] | null
  machineName?: string | null
}

export const MARGIN = 3
export const BLEED = 1.5

interface Palette { fg: string, fg2: string, dim: string, acc: string, bars: string, dark: boolean }

function palette(theme: VinylTheme): Palette {
  return theme === 'dark'
    ? { fg: C.white, fg2: C.slate300, dim: C.slate400, acc: C.lime, bars: C.white, dark: true }
    : { fg: C.slate, fg2: C.slate700, dim: C.slate500, acc: C.limeDark, bars: C.slate, dark: false }
}

function frame(w: number, h: number, r: number, p: Palette): { print: string[], cut: CutShape[] } {
  const print: string[] = []
  if (p.dark) print.push(rect(MARGIN - BLEED, MARGIN - BLEED, w + 2 * BLEED, h + 2 * BLEED, C.slate, r + BLEED))
  return { print, cut: [{ kind: 'rrect', x: MARGIN, y: MARGIN, w, h, r }] }
}

function check(x: number, y: number, color: string): string {
  return `<path d="M${x} ${y}l0.9 0.9l1.8 -2" fill="none" stroke="${color}" stroke-width="0.55" stroke-linecap="round" stroke-linejoin="round"/>`
}

function warn(x: number, y: number, color: string): string {
  return `<path d="M${x} ${y - 2.6}l1.6 2.8h-3.2Z" fill="none" stroke="${color}" stroke-width="0.5" stroke-linejoin="round"/>`
}

function qrPanel(out: string[], modules: boolean[][], x: number, y: number, size: number, pad: number, r: number, p: Palette) {
  out.push(rect(x, y, size + 2 * pad, size + 2 * pad, C.white, r, p.dark ? '' : `stroke="${C.slate400}" stroke-width="0.25"`))
  out.push(qrPath(modules, x + pad, y + pad, size))
}

function card(x: number, y: number, fg: string, acc: string): string {
  return `<path d="${rrectD(x, y, 17, 11.5, 1.6)}" fill="none" stroke="${fg}" stroke-width="0.9"/>`
    + rect(x, y + 2.4, 17, 2.2, fg) + rect(x + 2.2, y + 6.4, 3.4, 2.6, acc, 0.5)
}

function phone(x: number, y: number, fg: string, s = 1): string {
  return `<path d="${rrectD(x, y, 10 * s, 17.5 * s, 1.8 * s)}" fill="none" stroke="${fg}" stroke-width="${0.9 * s}"/>`
    + rect(x + 3.4 * s, y + 1.4 * s, 3.2 * s, 0.7 * s, fg, 0.35 * s)
    + rect(x + 3.6 * s, y + 15.2 * s, 2.8 * s, 0.8 * s, fg, 0.4 * s)
}

function watch(x: number, y: number, fg: string, acc: string, bg: string): string {
  return rect(x + 2, y - 3.5, 6, 4, fg, 0.8) + rect(x + 2, y + 10.5, 6, 4, fg, 0.8)
    + `<path d="${rrectD(x, y, 10, 11, 2.6)}" fill="${bg}" stroke="${fg}" stroke-width="0.9"/>`
    + `<path d="M${x + 5} ${y + 2.8}V${y + 5.5}L${x + 7} ${y + 6.8}" fill="none" stroke="${acc}" stroke-width="0.8" stroke-linecap="round"/>`
}

function arrow(x: number, y: number, size: number, dir: 'right' | 'left' | 'down', color: string): string {
  const s = size
  const pts = dir === 'right' ? [[0, -s / 2], [s * 0.8, 0], [0, s / 2]]
    : dir === 'left' ? [[0, -s / 2], [-s * 0.8, 0], [0, s / 2]]
      : [[-s / 2, 0], [0, s * 0.8], [s / 2, 0]]
  const d = `M${pts.map(([a, b]) => `${x + a!} ${y + b!}`).join('L')}Z`
  return `<path d="${d}" fill="${color}" stroke="${color}" stroke-width="0.8" stroke-linejoin="round"/>`
}

function qrSticker(inp: VinylInput, landscape: boolean): Sticker {
  const { glyphs: g, strings: s } = inp
  const p = palette(inp.theme)
  const d = vinylDesign(inp.design)
  const { print, cut } = frame(d.w, d.h, 4, p)
  const ox = MARGIN
  const oy = MARGIN
  const brand = (x: number, y: number, size: number) => {
    print.push(logo(x, y, size, p.bars, C.lime))
    print.push(text(g, 'VMflow', x + size * 1.05, y + size * 0.62, size * 0.34, p.fg))
  }
  const lines: [string, boolean][] = [[s.stock, false], [s.problem, true]]
  if (!landscape) {
    brand(ox + 5, oy + 4.5, 8)
    print.push(text(g, s.scanTitle1, ox + 5, oy + 20.5, 4.6, p.fg, { maxWidth: d.w - 10 }))
    print.push(text(g, s.scanTitle2, ox + 5, oy + 27, 4.6, p.acc, { maxWidth: d.w - 10 }))
    const qs = 40
    const px = ox + (d.w - qs - 6) / 2
    const py = oy + 31.5
    if (inp.qrModules) qrPanel(print, inp.qrModules, px, py, qs, 3, 2.5, p)
    const ty = py + qs + 6 + 7
    lines.forEach(([label, isWarn], i) => {
      const y = ty + i * 5.6
      print.push(isWarn ? warn(ox + 6.3, y, p.acc) : check(ox + 4.8, y - 1.3, p.acc))
      print.push(text(g, label, ox + 9.5, y, 2.9, p.fg, { weight: 'SemiBold', maxWidth: d.w - 14 }))
    })
    if (inp.machineName) {
      print.push(text(g, inp.machineName, ox + d.w / 2, oy + d.h - 3.2, 1.8, p.fg2, { weight: 'Medium', anchor: 'middle', maxWidth: d.w - 10 }))
    }
  } else {
    const qs = d.h - 10
    const px = ox + 4
    const py = oy + 4
    if (inp.qrModules) qrPanel(print, inp.qrModules, px, py, qs - 1, 1.5, 2, p)
    const tx = px + qs + 2 + 5
    const tw = ox + d.w - 4 - tx
    brand(tx, oy + 4.5, 6.5)
    print.push(text(g, s.scanTitleOneLine, tx, oy + 18.5, 3.6, p.fg, { maxWidth: tw }))
    lines.forEach(([label, isWarn], i) => {
      const y = oy + 25.5 + i * 5
      print.push(isWarn ? warn(tx + 1.3, y, p.acc) : check(tx - 0.2, y - 1.3, p.acc))
      print.push(text(g, label, tx + 4.5, y, 2.8, p.fg, { weight: 'SemiBold', maxWidth: tw - 4.5 }))
    })
    if (inp.machineName) {
      print.push(text(g, inp.machineName, tx, oy + d.h - 4, 1.8, p.fg2, { weight: 'Medium', maxWidth: tw }))
    }
  }
  return { w: d.w + 2 * MARGIN, h: d.h + 2 * MARGIN, title: s.scanTitleOneLine, print, cut }
}

function cashlessSticker(inp: VinylInput, withQr: boolean): Sticker {
  const { glyphs: g, strings: s } = inp
  const p = palette(inp.theme)
  const d = vinylDesign(inp.design)
  const W = d.w
  const H = d.h
  const { print, cut } = frame(W, H, 5, p)
  const ox = MARGIN
  const oy = MARGIN
  print.push(logo(ox + 7, oy + 7, 12, p.bars, C.lime))
  print.push(text(g, 'VMflow', ox + 21, oy + 15.3, 4.4, p.fg))
  print.push(text(g, s.cashlessTag, ox + W - 7, oy + 15.3, 2.6, p.dim, { weight: 'SemiBold', anchor: 'end', spacing: 0.5 }))
  print.push(text(g, s.cashless1, ox + 7, oy + 38, 9, p.fg, { maxWidth: W - 14 }))
  print.push(text(g, s.cashless2, ox + 7, oy + 51.5, 9, p.acc, { maxWidth: W - 14 }))
  const iy = oy + 63
  print.push(card(ox + 7, iy + 4, p.fg, p.acc))
  print.push(waves(ox + 25.5, iy + 6.5, 1.4, p.acc))
  print.push(phone(ox + 37, iy + 1, p.fg))
  print.push(waves(ox + 48.5, iy + 4, 1.4, p.acc))
  print.push(watch(ox + 63, iy + 5, p.fg, p.acc, p.dark ? C.slate : C.white))
  print.push(waves(ox + 74.5, iy + 5.5, 1.4, p.acc))
  print.push(text(g, s.howTo1, ox + 7, oy + 95, 3.3, p.fg, { weight: 'SemiBold', maxWidth: W - 14 }))
  print.push(text(g, s.howTo2, ox + 7, oy + 100.8, 3.3, p.fg2, { weight: 'Medium', maxWidth: W - 14 }))
  if (withQr && inp.qrModules) {
    const y = oy + 108
    print.push(rect(ox + 5, y, W - 10, 34, C.white, 3, p.dark ? '' : `stroke="${C.slate400}" stroke-width="0.25"`))
    print.push(qrPath(inp.qrModules, ox + 8, y + 3, 28))
    const tx = ox + 8 + 28 + 4
    const tw = ox + W - 8 - tx
    print.push(text(g, s.problemTitle, tx, y + 11, 4, C.slate, { maxWidth: tw }))
    print.push(text(g, s.problemLine1, tx, y + 18, 2.7, C.slate700, { weight: 'SemiBold', maxWidth: tw }))
    print.push(text(g, s.problemLine2, tx, y + 22.4, 2.7, C.slate700, { weight: 'SemiBold', maxWidth: tw }))
    print.push(text(g, s.problemLine3, tx, y + 26.8, 2.7, C.slate700, { weight: 'Medium', maxWidth: tw }))
  }
  const fy = oy + H - 9
  if (p.dark) {
    print.push(`<path fill="${C.lime}" d="M${ox - BLEED} ${fy}H${ox + W + BLEED}V${oy + H + BLEED}H${ox - BLEED}Z"/>`)
    print.push(text(g, s.footer, ox + W / 2, fy + 5.7, 2.5, C.slate, { anchor: 'middle', spacing: 0.35, maxWidth: W - 12 }))
  } else {
    print.push(rect(ox + 7, fy, W - 14, 0.5, C.lime))
    print.push(text(g, s.footer, ox + W / 2, fy + 5.7, 2.5, p.acc, { anchor: 'middle', spacing: 0.35, maxWidth: W - 12 }))
  }
  return { w: W + 2 * MARGIN, h: H + 2 * MARGIN, title: `${s.cashless1} ${s.cashless2}`, print, cut }
}

function payHereSticker(inp: VinylInput, dir: 'right' | 'left' | 'down'): Sticker {
  const { glyphs: g, strings: s } = inp
  const p = palette(inp.theme)
  const d = vinylDesign(inp.design)
  const { print, cut } = frame(d.w, d.h, 4, p)
  const ox = MARGIN
  const oy = MARGIN
  const [ix, tx, ax] = dir === 'left' ? [ox + d.w - 16, ox + 17, ox + 10] : [ox + 5, ox + 20, ox + d.w - 10]
  print.push(phone(ix, oy + 4.5, p.fg, 0.75))
  print.push(waves(ix + 9.2, oy + 9, 1.2, p.acc, { step: 1.3, width: 0.75 }))
  print.push(text(g, s.payHere, tx, oy + 10.3, 4.6, p.fg, { maxWidth: 42 }))
  print.push(text(g, s.payHereMethods, tx, oy + 16.2, 2.5, p.fg2, { weight: 'Medium', maxWidth: 42 }))
  if (dir === 'right') print.push(arrow(ax - 2, oy + d.h / 2, 9, 'right', p.acc))
  else if (dir === 'left') print.push(arrow(ax + 2, oy + d.h / 2, 9, 'left', p.acc))
  else print.push(arrow(ax + 1, oy + d.h / 2 - 3.5, 9, 'down', p.acc))
  return { w: d.w + 2 * MARGIN, h: d.h + 2 * MARGIN, title: s.payHere, print, cut }
}

export function buildVinylSticker(inp: VinylInput): Sticker {
  switch (inp.design) {
    case 'qr-portrait': return qrSticker(inp, false)
    case 'qr-landscape': return qrSticker(inp, true)
    case 'cashless': return cashlessSticker(inp, false)
    case 'cashless-qr': return cashlessSticker(inp, true)
    case 'pay-here-right': return payHereSticker(inp, 'right')
    case 'pay-here-left': return payHereSticker(inp, 'left')
    case 'pay-here-down': return payHereSticker(inp, 'down')
  }
}
