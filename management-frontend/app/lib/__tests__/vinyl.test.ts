import { describe, expect, it } from 'vitest'
import glyphData from '../vinyl/inter-glyphs.json'
import type { GlyphData } from '../vinyl/svgkit'
import { C, text, textWidth, transformGlyphPath } from '../vinyl/svgkit'
import { VINYL_DESIGNS, buildVinylSticker, MARGIN } from '../vinyl/stickers'
import type { VinylStrings } from '../vinyl/stickers'
import { crc32, layoutSheet, sheetToDxf, sheetToSvg } from '../vinyl/export'

const g = glyphData as unknown as GlyphData

const strings: VinylStrings = {
  scanTitle1: 'Scannen &', scanTitle2: 'nachsehen', scanTitleOneLine: 'Scannen & nachsehen',
  stock: 'Bestand live ansehen', problem: 'Störung melden',
  cashless1: 'Bargeldlos', cashless2: 'bezahlen',
  howTo1: 'Karte, Handy oder Smartwatch', howTo2: 'an das Lesegerät halten.',
  problemTitle: 'Störung?', problemLine1: 'Code scannen', problemLine2: 'und kurz melden.', problemLine3: 'Wir kümmern uns.',
  footer: 'KONTAKTLOS · SCHNELL · SICHER', payHere: 'Hier bezahlen', payHereMethods: 'Karte · Handy · Smartwatch',
  cashlessTag: 'CASHLESS',
}

const modules = Array.from({ length: 21 }, (_, r) => Array.from({ length: 21 }, (_, c) => (r + c) % 2 === 0))

describe('vinyl text', () => {
  it('flips glyph coordinates into sticker millimetres', () => {
    expect(transformGlyphPath('M0 0L100 200Z', 10, 20, 0.01)).toBe('M10 20 L11 18 Z')
    expect(transformGlyphPath('M0 0H100V50Z', 0, 0, 0.1)).toBe('M0 0 H10 V-5 Z')
    expect(transformGlyphPath('M0 0Q10 10 20 0Z', 0, 0, 1)).toBe('M0 0 Q10 -10 20 0 Z')
  })

  it('scales width with the cap height and shrinks to maxWidth', () => {
    const w1 = textWidth(g, 'VMflow', 2)
    expect(textWidth(g, 'VMflow', 4)).toBeCloseTo(2 * w1, 6)
    const long = text(g, 'Ein sehr langer Automatenname', 0, 10, 5, '#000', { maxWidth: 30 })
    const xs = [...long.matchAll(/[ML](-?[\d.]+) /g)].map(m => Number(m[1]))
    expect(Math.max(...xs)).toBeLessThanOrEqual(30.01)
  })

  it('covers umlauts and falls back to "?" for unknown characters', () => {
    expect(textWidth(g, 'Ä', 2)).toBeGreaterThan(0)
    expect(textWidth(g, '漢', 2)).toBeCloseTo(textWidth(g, '?', 2), 6)
  })
})

describe('vinyl stickers', () => {
  for (const d of VINYL_DESIGNS) {
    for (const theme of ['dark', 'light'] as const) {
      it(`${d.id} (${theme}) has a cut contour of its nominal size`, () => {
        const s = buildVinylSticker({ design: d.id, theme, strings, glyphs: g, qrModules: modules, machineName: 'Bahnhof' })
        expect(s.w).toBe(d.w + 2 * MARGIN)
        expect(s.h).toBe(d.h + 2 * MARGIN)
        expect(s.cut).toEqual([expect.objectContaining({ kind: 'rrect', x: MARGIN, y: MARGIN, w: d.w, h: d.h })])
        // Dark designs start with the slate background (with bleed); light ones leave the vinyl white.
        expect(s.print[0]!.startsWith(`<path fill="${C.slate}"`)).toBe(theme === 'dark')
      })
    }
  }

  it('omits the QR panel without modules', () => {
    const withQr = buildVinylSticker({ design: 'qr-portrait', theme: 'light', strings, glyphs: g, qrModules: modules })
    const without = buildVinylSticker({ design: 'qr-portrait', theme: 'light', strings, glyphs: g, qrModules: null })
    expect(without.print.length).toBe(withQr.print.length - 2)
  })
})

describe('vinyl export', () => {
  const sticker = buildVinylSticker({ design: 'pay-here-right', theme: 'dark', strings, glyphs: g })

  it('wraps stickers into rows within the sheet width', () => {
    const sheet = layoutSheet([sticker, sticker, sticker], 180)
    expect(sheet.w).toBe(2 * sticker.w)
    expect(sheet.h).toBe(2 * sticker.h)
    expect(sheet.cut[2]).toMatchObject({ x: MARGIN, y: sticker.h + MARGIN })
  })

  it('writes a millimetre SVG with print and cut layers', () => {
    const svg = sheetToSvg(layoutSheet([sticker]), { title: 'A <b>' })
    expect(svg).toContain(`width="${sticker.w}mm"`)
    expect(svg).toContain('id="print"')
    expect(svg).toContain(`id="cut"`)
    expect(svg).toContain('stroke="#FF0000"')
    expect(svg).toContain('<title>A &lt;b&gt;</title>')
    expect(sheetToSvg(layoutSheet([sticker]), { withCut: false })).not.toContain('id="cut"')
  })

  it('writes the cut contour as a closed DXF polyline with bulged corners, y up', () => {
    const dxf = sheetToDxf(layoutSheet([sticker]))
    const lines = dxf.split('\n')
    expect(lines.filter(l => l === 'POLYLINE')).toHaveLength(1)
    expect(lines.filter(l => l === 'VERTEX')).toHaveLength(8)
    expect(lines.filter(l => l === '42')).toHaveLength(4)
    expect(dxf).toContain('0.414')
    // first vertex (x+r, top edge) sits at y = sheet height - margin
    const i = lines.indexOf('VERTEX')
    expect(Number(lines[i + 4])).toBeCloseTo(MARGIN + 4, 3)
    expect(Number(lines[i + 6])).toBeCloseTo(sticker.h - MARGIN, 3)
    expect(lines.at(-2)).toBe('EOF')
  })

  it('computes the PNG chunk CRC', () => {
    expect(crc32(new TextEncoder().encode('IEND'))).toBe(0xAE426082)
  })
})

describe('useVinylStickers helpers', async () => {
  const { qrModules, fileSlug } = await import('../../composables/useVinylStickers')

  it('builds a square QR module matrix', () => {
    const m = qrModules('https://app.example.com/m/0b6c3d1e-1111-2222-3333-444455556666')
    expect(m.length).toBeGreaterThanOrEqual(25)
    expect(m.every(r => r.length === m.length)).toBe(true)
    // finder pattern: top-left 7x7 ring is dark on its border
    expect(m[0]!.slice(0, 7).every(Boolean)).toBe(true)
  })

  it('turns machine names into safe file names', () => {
    expect(fileSlug('Bahnhof Süd / Gleis 3')).toBe('bahnhof-sud-gleis-3')
    expect(fileSlug('Straße')).toBe('strasse')
    expect(fileSlug('')).toBe('automat')
  })
})
