import QRCode from 'qrcode'
import type { Ref } from 'vue'
import type { PosterMachine, PosterT } from '@/lib/printSheet'
import type { GlyphData } from '@/lib/vinyl/svgkit'
import { VINYL_DESIGNS, buildVinylSticker, vinylDesign } from '@/lib/vinyl/stickers'
import type { VinylDesignId, VinylStrings, VinylTheme } from '@/lib/vinyl/stickers'
import { layoutSheet, sheetToDxf, sheetToPng, sheetToSvg } from '@/lib/vinyl/export'
import type { VinylSheet } from '@/lib/vinyl/export'

export type VinylFileFormat = 'svg' | 'png' | 'dxf'
export const VINYL_FILE_FORMATS: VinylFileFormat[] = ['svg', 'png', 'dxf']

const STRING_KEYS: (keyof VinylStrings)[] = [
  'scanTitle1', 'scanTitle2', 'scanTitleOneLine', 'stock', 'problem', 'cashless1', 'cashless2',
  'howTo1', 'howTo2', 'problemTitle', 'problemLine1', 'problemLine2', 'problemLine3', 'footer',
  'payHere', 'payHereMethods', 'cashlessTag',
]

/** QR module matrix (`[row][col]`, true = dark) for a URL. */
export function qrModules(url: string): boolean[][] {
  const q = QRCode.create(url, { errorCorrectionLevel: 'M' })
  const size = q.modules.size
  return Array.from({ length: size }, (_, r) =>
    Array.from({ length: size }, (_, c) => Boolean(q.modules.get(r, c))))
}

/** Safe part of a file name. */
export function fileSlug(s: string): string {
  return s.normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase()
    .replace(/ß/g, 'ss').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'automat'
}

interface Options {
  machines: Ref<PosterMachine[]>
  selectedIds: Ref<string[]>
  publicOrigin: Ref<string>
  /** Translator bound to the sheet language. */
  t: PosterT
  sheetLocale: Ref<string>
  fallbackMachineName: () => string
}

/**
 * Vinyl stickers on the print page ("Schneideplotter / xTool" mode): one
 * sticker per selected machine (times `copies`), laid out on one sheet and
 * downloadable as layered SVG, PNG and DXF.
 */
export function useVinylStickers(opts: Options) {
  const design = ref<VinylDesignId>('qr-portrait')
  const theme = ref<VinylTheme>('light')
  const copies = ref(1)
  const glyphs = shallowRef<GlyphData | null>(null)

  async function loadGlyphs() {
    if (glyphs.value) return
    // ~130 kB of outlines: only loaded when someone opens the vinyl mode.
    const mod = await import('@/lib/vinyl/inter-glyphs.json')
    glyphs.value = (mod.default ?? mod) as unknown as GlyphData
  }

  const strings = computed<VinylStrings>(() => {
    void opts.sheetLocale.value // rebuild when the sheet language changes
    return Object.fromEntries(STRING_KEYS.map(k => [k, opts.t(`print.vinyl.text.${k}`)])) as unknown as VinylStrings
  })

  const origin = computed(() => opts.publicOrigin.value.replace(/\/+$/, ''))

  function machineUrl(id: string, target: 'page' | 'problem') {
    const url = `${origin.value}/m/${id}`
    return target === 'problem' ? `${url}?feedback=problem` : url
  }

  const selectedMachines = computed(() => {
    const byId = new Map(opts.machines.value.map(m => [m.id, m]))
    return opts.selectedIds.value.map(id => byId.get(id) ?? { id })
  })

  function stickerFor(machine: PosterMachine, id: VinylDesignId = design.value) {
    const g = glyphs.value
    if (!g) return null
    const d = vinylDesign(id)
    return buildVinylSticker({
      design: id,
      theme: theme.value,
      strings: strings.value,
      glyphs: g,
      qrModules: d.qr ? qrModules(machineUrl(machine.id, d.qr)) : null,
      machineName: d.showsName ? (machine.name?.trim() || opts.fallbackMachineName()) : null,
    })
  }

  const sheet = computed<VinylSheet | null>(() => {
    if (!glyphs.value) return null
    const stickers = selectedMachines.value.flatMap((m) => {
      const s = stickerFor(m)
      return s ? Array.from({ length: Math.max(1, Math.min(50, copies.value)) }, () => s) : []
    })
    return stickers.length ? layoutSheet(stickers) : null
  })

  const previewSvg = computed(() => (sheet.value ? sheetToSvg(sheet.value, { paper: true }) : ''))

  /** One thumbnail per design, for the first selected machine. */
  const thumbs = computed<Record<string, string>>(() => {
    const m = selectedMachines.value[0]
    if (!glyphs.value || !m) return {}
    return Object.fromEntries(VINYL_DESIGNS.map((d) => {
      const s = stickerFor(m, d.id)
      return [d.id, s ? sheetToSvg(layoutSheet([s]), { withCut: false, paper: true }) : '']
    }))
  })

  function baseName() {
    const ms = selectedMachines.value
    const who = ms.length === 1 ? fileSlug(ms[0]!.name ?? '') : `${ms.length}-automaten`
    return `vmflow-${design.value}-${theme.value}-${who}`
  }

  function save(blob: Blob, name: string) {
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = name
    document.body.appendChild(a)
    a.click()
    a.remove()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  }

  const downloading = ref<VinylFileFormat | null>(null)

  async function download(format: VinylFileFormat) {
    const s = sheet.value
    if (!s) return
    downloading.value = format
    try {
      const name = `${baseName()}.${format}`
      if (format === 'svg') {
        save(new Blob([sheetToSvg(s, { title: name })], { type: 'image/svg+xml' }), name)
      } else if (format === 'dxf') {
        save(new Blob([sheetToDxf(s)], { type: 'application/dxf' }), name)
      } else {
        save(await sheetToPng(s, 300), name)
      }
    } finally {
      downloading.value = null
    }
  }

  return { design, theme, copies, glyphs, loadGlyphs, sheet, previewSvg, thumbs, download, downloading }
}
