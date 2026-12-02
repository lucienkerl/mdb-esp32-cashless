/**
 * File formats for vinyl stickers: layered SVG (print + cut, mm), DXF (cut
 * contour only, mm) and PNG (print layer, 300 dpi). One or several stickers
 * go onto one sheet, so a batch for several machines is one job in xTool.
 */
import type { CutShape, Sticker } from './svgkit'
import { C, cutD, fmt, offsetSticker } from './svgkit'

export interface VinylSheet {
  w: number
  h: number
  print: string[]
  cut: CutShape[]
}

/** Lays stickers out in rows no wider than `maxWidth` mm (their canvas margins keep them apart). */
export function layoutSheet(stickers: Sticker[], maxWidth = 200): VinylSheet {
  const print: string[] = []
  const cut: CutShape[] = []
  let x = 0
  let y = 0
  let rowH = 0
  let w = 0
  for (const s of stickers) {
    if (x > 0 && x + s.w > maxWidth) {
      x = 0
      y += rowH
      rowH = 0
    }
    const o = offsetSticker(s, x, y)
    print.push(o.print)
    cut.push(...o.cut)
    x += s.w
    rowH = Math.max(rowH, s.h)
    w = Math.max(w, x)
  }
  return { w, h: y + rowH, print, cut }
}

export interface SvgOptions {
  /** Include the cut layer (off for the plain print preview). */
  withCut?: boolean
  title?: string
  /** Screen preview: fill each sticker white so a light design reads as white vinyl. */
  paper?: boolean
}

/** Layered SVG in millimetres: group `print` and the red hairline group `cut`. */
export function sheetToSvg(sheet: VinylSheet, opts: SvgOptions = {}): string {
  const withCut = opts.withCut ?? true
  const esc = (s: string) => s.replace(/[<>&"]/g, c => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;', '"': '&quot;' }[c]!))
  const cut = withCut
    ? `<g id="cut" inkscape:groupmode="layer" inkscape:label="Cut" fill="none" stroke="${C.cut}" stroke-width="0.1">`
      + sheet.cut.map(c => `<path d="${cutD(c)}"/>`).join('') + '</g>'
    : ''
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" '
    + `width="${fmt(sheet.w)}mm" height="${fmt(sheet.h)}mm" viewBox="0 0 ${fmt(sheet.w)} ${fmt(sheet.h)}">`
    + (opts.title ? `<title>${esc(opts.title)}</title>` : '')
    + (opts.paper ? `<g id="paper">${sheet.cut.map(c => `<path fill="#fff" d="${cutD(c)}"/>`).join('')}</g>` : '')
    + `<g id="print" inkscape:groupmode="layer" inkscape:label="Print">${sheet.print.join('')}</g>`
    + cut
    + '</svg>\n'
}

const BULGE_90 = Math.tan(Math.PI / 8)

/**
 * DXF R12 (AC1009, the most widely read flavour) with the cut contours only,
 * in mm, y up. Rounded rectangles are closed polylines with bulged corners.
 */
export function sheetToDxf(sheet: VinylSheet): string {
  const L: string[] = []
  const add = (...pairs: (string | number)[]) => {
    for (let i = 0; i < pairs.length; i += 2) L.push(String(pairs[i]), typeof pairs[i + 1] === 'number' ? fmt(pairs[i + 1] as number) : String(pairs[i + 1]))
  }
  const Y = (y: number) => sheet.h - y
  add(0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, 'AC1009', 9, '$INSUNITS', 70, 4,
    9, '$EXTMIN', 10, 0, 20, 0, 9, '$EXTMAX', 10, sheet.w, 20, sheet.h, 0, 'ENDSEC')
  add(0, 'SECTION', 2, 'TABLES', 0, 'TABLE', 2, 'LAYER', 70, 1,
    0, 'LAYER', 2, 'CUT', 70, 0, 62, 1, 6, 'CONTINUOUS', 0, 'ENDTAB', 0, 'ENDSEC')
  add(0, 'SECTION', 2, 'ENTITIES')
  for (const c of sheet.cut) {
    if (c.kind === 'circle') {
      add(0, 'CIRCLE', 8, 'CUT', 10, c.cx, 20, Y(c.cy), 30, 0, 40, c.r)
      continue
    }
    const { x, y, w, h } = c
    const r = Math.min(c.r, w / 2, h / 2)
    const verts: [number, number, number][] = r > 0
      ? [
          [x + r, y, 0], [x + w - r, y, BULGE_90], [x + w, y + r, 0], [x + w, y + h - r, BULGE_90],
          [x + w - r, y + h, 0], [x + r, y + h, BULGE_90], [x, y + h - r, 0], [x, y + r, BULGE_90],
        ]
      : [[x, y, 0], [x + w, y, 0], [x + w, y + h, 0], [x, y + h, 0]]
    add(0, 'POLYLINE', 8, 'CUT', 66, 1, 70, 1)
    for (const [vx, vy, b] of verts) {
      add(0, 'VERTEX', 8, 'CUT', 10, vx, 20, Y(vy), 30, 0)
      if (b) add(42, b)
    }
    add(0, 'SEQEND', 8, 'CUT')
  }
  add(0, 'ENDSEC', 0, 'EOF')
  return L.join('\n') + '\n'
}

/** Renders the print layer to a PNG blob at `dpi` (browser only). */
export async function sheetToPng(sheet: VinylSheet, dpi = 300): Promise<Blob> {
  const svg = sheetToSvg(sheet, { withCut: false })
  const url = URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' }))
  try {
    const img = new Image()
    img.decoding = 'async'
    await new Promise<void>((resolve, reject) => {
      img.onload = () => resolve()
      img.onerror = () => reject(new Error('svg-render-failed'))
      img.src = url
    })
    const scale = dpi / 25.4
    const canvas = document.createElement('canvas')
    canvas.width = Math.round(sheet.w * scale)
    canvas.height = Math.round(sheet.h * scale)
    const ctx = canvas.getContext('2d')
    if (!ctx) throw new Error('no-canvas')
    ctx.drawImage(img, 0, 0, canvas.width, canvas.height)
    const blob = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, 'image/png'))
    if (!blob) throw new Error('png-failed')
    return withPngDpi(blob, dpi)
  } finally {
    URL.revokeObjectURL(url)
  }
}

/**
 * Adds a pHYs chunk so the PNG opens at its real size (xTool, Inkscape and
 * most layout tools read it); a canvas PNG carries no resolution otherwise.
 */
async function withPngDpi(blob: Blob, dpi: number): Promise<Blob> {
  const buf = new Uint8Array(await blob.arrayBuffer())
  const ppm = Math.round(dpi / 0.0254)
  const chunk = new Uint8Array(21)
  const dv = new DataView(chunk.buffer)
  dv.setUint32(0, 9)
  chunk.set([0x70, 0x48, 0x59, 0x73], 4) // "pHYs"
  dv.setUint32(8, ppm)
  dv.setUint32(12, ppm)
  chunk[16] = 1 // unit: metre
  dv.setUint32(17, crc32(chunk.subarray(4, 17)))
  const ihdrEnd = 8 + 25 // signature + IHDR chunk
  const out = new Uint8Array(buf.length + chunk.length)
  out.set(buf.subarray(0, ihdrEnd), 0)
  out.set(chunk, ihdrEnd)
  out.set(buf.subarray(ihdrEnd), ihdrEnd + chunk.length)
  return new Blob([out], { type: 'image/png' })
}

let CRC_TABLE: Uint32Array | null = null
export function crc32(bytes: Uint8Array): number {
  if (!CRC_TABLE) {
    CRC_TABLE = new Uint32Array(256)
    for (let i = 0; i < 256; i++) {
      let c = i
      for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1
      CRC_TABLE[i] = c >>> 0
    }
  }
  let crc = 0xFFFFFFFF
  for (const b of bytes) crc = CRC_TABLE[(crc ^ b) & 0xFF]! ^ (crc >>> 8)
  return (crc ^ 0xFFFFFFFF) >>> 0
}
