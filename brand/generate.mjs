#!/usr/bin/env node
/**
 * Brand asset generator.
 *
 * Renders brand/logo-mark.svg (rounded, for web) and brand/logo-mark-bleed.svg
 * (full-bleed square, for iOS/Android where the OS applies its own mask) into
 * all required PNG sizes and copies the favicon SVG to the frontend.
 *
 * Single source of truth: the two SVG files in this directory. Edit them and
 * run `npm run generate` — do NOT hand-edit the generated PNGs.
 */

import { Resvg } from '@resvg/resvg-js'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = resolve(here, '..')

const MASTER = readFileSync(resolve(here, 'logo-mark.svg'), 'utf8')
const BLEED = readFileSync(resolve(here, 'logo-mark-bleed.svg'), 'utf8')
const DEV = readFileSync(resolve(here, 'logo-mark-dev.svg'), 'utf8')
const DEV_BLEED = readFileSync(resolve(here, 'logo-mark-dev-bleed.svg'), 'utf8')

/** Render an SVG string to a PNG Buffer at `size` px (square). */
function renderPng(svg, size) {
  const resvg = new Resvg(svg, {
    fitTo: { mode: 'width', value: size },
    background: 'rgba(0,0,0,0)',
    // No system fonts: the dev variant draws "DEV" as explicit SVG paths
    // (see brand/logo-mark-dev.svg) so output is byte-deterministic across
    // platforms — macOS dev machines and Linux CI produce identical PNGs.
  })
  return resvg.render().asPng()
}

function writeFile(relPath, buffer) {
  const abs = resolve(repo, relPath)
  mkdirSync(dirname(abs), { recursive: true })
  writeFileSync(abs, buffer)
  const kind = typeof buffer === 'string' ? 'svg' : `${buffer.length} bytes`
  console.log(`  ${relPath}  (${kind})`)
}

function writePng(relPath, svg, size) {
  writeFile(relPath, renderPng(svg, size))
}

console.log('\nBrand assets\n============')

console.log('\niOS AppIcon (full-bleed 1024×1024)')
writePng('ios/VMflow/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png', BLEED, 1024)
writePng('ios/VMflow/Resources/Assets.xcassets/AppIcon-Debug.appiconset/AppIcon-Debug.png', DEV_BLEED, 1024)

console.log('\nAndroid launcher icons (legacy single PNG per density, main flavor)')
writePng('Android/app/src/main/res/mipmap-mdpi/ic_launcher.png', MASTER, 48)
writePng('Android/app/src/main/res/mipmap-hdpi/ic_launcher.png', MASTER, 72)
writePng('Android/app/src/main/res/mipmap-xhdpi/ic_launcher.png', MASTER, 96)
writePng('Android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png', MASTER, 144)
writePng('Android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png', MASTER, 192)

console.log('\nAndroid launcher icons (debug flavor, with orange dev band)')
writePng('Android/app/src/debug/res/mipmap-mdpi/ic_launcher.png', DEV, 48)
writePng('Android/app/src/debug/res/mipmap-hdpi/ic_launcher.png', DEV, 72)
writePng('Android/app/src/debug/res/mipmap-xhdpi/ic_launcher.png', DEV, 96)
writePng('Android/app/src/debug/res/mipmap-xxhdpi/ic_launcher.png', DEV, 144)
writePng('Android/app/src/debug/res/mipmap-xxxhdpi/ic_launcher.png', DEV, 192)

console.log('\nPWA / web icons')
// Standard PWA icons (rounded, shown as-is on iOS home screen)
writePng('management-frontend/public/icons/icon-192.png', MASTER, 192)
writePng('management-frontend/public/icons/icon-512.png', MASTER, 512)
// Maskable: Android safe-zone crops ~20% margin, so use the bleed variant and
// let Android apply its own shape mask.
writePng('management-frontend/public/icons/icon-maskable-192.png', BLEED, 192)
writePng('management-frontend/public/icons/icon-maskable-512.png', BLEED, 512)
// Apple touch icon (iOS also applies a mask; use bleed)
writePng('management-frontend/public/apple-touch-icon.png', BLEED, 180)
// Classic favicons for older browsers / pinned tabs
writePng('management-frontend/public/favicon-16.png', MASTER, 16)
writePng('management-frontend/public/favicon-32.png', MASTER, 32)
writePng('management-frontend/public/favicon-48.png', MASTER, 48)
// SVG favicon (modern browsers)
writeFile('management-frontend/public/favicon.svg', MASTER)

// Google Play listing graphics, uploaded by fastlane (supply) from
// android/fastlane/metadata/android/<locale>/images/. Play masks the icon
// itself, so it gets the full-bleed square like the iOS icon.
console.log('\nGoogle Play listing (icon 512, feature graphic 1024×500)')
const GLYPHS = JSON.parse(readFileSync(resolve(repo, 'management-frontend/app/lib/vinyl/inter-glyphs.json'), 'utf8'))

/** Text as Inter outlines (no system fonts, see renderPng), left-aligned at x / baseline y. */
function textPath(text, { x, y, size, weight, fill }) {
  const glyphs = GLYPHS.weights[weight]
  const scale = size / GLYPHS.upm
  let pen = 0
  const parts = []
  for (const ch of text) {
    const [advance, d] = glyphs[ch] ?? glyphs['?']
    if (d) parts.push(`<path transform="translate(${(x + pen * scale).toFixed(2)} ${y}) scale(${scale.toFixed(5)} ${(-scale).toFixed(5)})" d="${d}"/>`)
    pen += advance
  }
  return `<g fill="${fill}">${parts.join('')}</g>`
}

const MARK_INNER = BLEED.replace(/^[\s\S]*?<rect[^>]*\/>/, '').replace(/<\/svg>\s*$/, '')
const FEATURE_TEXT = {
  'de-DE': 'Automaten, Bestand und Befüllung an einem Ort',
  'en-US': 'Machines, stock and refills in one place',
}
for (const [locale, tagline] of Object.entries(FEATURE_TEXT)) {
  const feature = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 500" width="1024" height="500">
  <defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0F172A"/><stop offset="1" stop-color="#1E293B"/></linearGradient></defs>
  <rect width="1024" height="500" fill="url(#bg)"/>
  <g transform="translate(96 130) scale(5)"><rect width="48" height="48" rx="11" fill="#0F172A" stroke="#334155" stroke-width="0.4"/>${MARK_INNER}</g>
  ${textPath('VMflow', { x: 392, y: 262, size: 120, weight: 'Bold', fill: '#FFFFFF' })}
  ${textPath(tagline, { x: 396, y: 330, size: locale === 'de-DE' ? 25 : 29, weight: 'SemiBold', fill: '#A3E635' })}
</svg>`
  writePng(`android/fastlane/metadata/android/${locale}/images/featureGraphic.png`, feature, 1024)
  writePng(`android/fastlane/metadata/android/${locale}/images/icon.png`, BLEED, 512)
}

console.log('\nDone.\n')
