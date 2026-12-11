"""Small SVG toolkit for sticker artwork in millimetres.

All text is converted to outlines (paths) so the files open identically in
xTool Creative Space, Inkscape or Illustrator without the fonts installed.
"""
import os

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

FONT_DIR = os.environ.get("INTER_FONT_DIR", "/usr/share/fonts/opentype/inter/")  # Inter OTFs (Inter-Bold.otf, ...)
_FONTS = {}

# Brand (BRANDING.md)
SLATE = "#0F172A"
SLATE_700 = "#334155"
SLATE_400 = "#94A3B8"
SLATE_300 = "#CBD5E1"
LIME = "#A3E635"
WHITE = "#FFFFFF"
CUT = "#FF0000"       # cut contour (laser or blade)
REF = "#0066FF"       # reference only, not processed



def font(weight="Bold"):
    if weight not in _FONTS:
        f = TTFont(f"{FONT_DIR}Inter-{weight}.otf")
        _FONTS[weight] = (f, f.getGlyphSet(), f.getBestCmap(), f["hmtx"],
                          f["head"].unitsPerEm, f["OS/2"].sCapHeight)
    return _FONTS[weight]


def text_width(s, cap, weight="Bold", spacing=0.0):
    f, gs, cmap, hmtx, upm, caph = font(weight)
    k = cap / caph
    w = sum(hmtx[cmap[ord(c)]][0] for c in s) * k
    return w + spacing * max(len(s) - 1, 0)


def text(s, x, y, cap, fill=WHITE, weight="Bold", anchor="start", spacing=0.0,
         rotate=0.0, max_width=None):
    """Text as one <path>. (x, y) is the baseline point given by `anchor`
    (start / middle / end). `cap` is the capital height in mm. With max_width the
    text shrinks to fit."""
    if max_width:
        w = text_width(s, cap, weight, spacing)
        if w > max_width:
            cap *= max_width / w
    f, gs, cmap, hmtx, upm, caph = font(weight)
    k = cap / caph
    w = text_width(s, cap, weight, spacing)
    ox = {"start": 0, "middle": -w / 2, "end": -w}[anchor]
    pen = SVGPathPen(gs, ntos=lambda v: f"{v:.3f}".rstrip("0").rstrip("."))
    cx = ox
    for c in s:
        g = cmap[ord(c)]
        tp = TransformPen(pen, (k, 0, 0, -k, cx, 0))
        gs[g].draw(tp)
        cx += hmtx[g][0] * k + spacing
    d = pen.getCommands()
    tr = f"translate({x:.3f} {y:.3f})" + (f" rotate({rotate})" if rotate else "")
    return f'<path transform="{tr}" fill="{fill}" d="{d}"/>'


def rrect_d(x, y, w, h, r):
    r = min(r, w / 2, h / 2)
    return (f"M{x + r:.3f} {y:.3f}H{x + w - r:.3f}A{r} {r} 0 0 1 {x + w:.3f} {y + r:.3f}"
            f"V{y + h - r:.3f}A{r} {r} 0 0 1 {x + w - r:.3f} {y + h:.3f}H{x + r:.3f}"
            f"A{r} {r} 0 0 1 {x:.3f} {y + h - r:.3f}V{y + r:.3f}A{r} {r} 0 0 1 {x + r:.3f} {y:.3f}Z")


def circle_d(cx, cy, r):
    return (f"M{cx - r:.3f} {cy:.3f}A{r} {r} 0 1 0 {cx + r:.3f} {cy:.3f}"
            f"A{r} {r} 0 1 0 {cx - r:.3f} {cy:.3f}Z")


def rect(x, y, w, h, fill, r=0.0, extra=""):
    return f'<path fill="{fill}" {extra} d="{rrect_d(x, y, w, h, r) if r else f"M{x:.3f} {y:.3f}h{w:.3f}v{h:.3f}h{-w:.3f}Z"}"/>'


def logo(x, y, size, bg=True, mono=None):
    """VMflow mark (brand/logo-mark.svg), 48-unit grid scaled to `size` mm."""
    s = size / 48
    parts = []
    if bg:
        parts.append(f'<rect width="48" height="48" rx="10" fill="{SLATE}"/>')
    parts.append(f'''<g transform="translate(8,11)">
    <rect x="0" y="0" width="5" height="22" rx="1.5" fill="#fff"/>
    <rect x="8" y="0" width="5" height="14" rx="1.5" fill="#fff"/>
    <rect x="16" y="0" width="5" height="22" rx="1.5" fill="{LIME}"/>
    <rect x="24" y="0" width="5" height="14" rx="1.5" fill="{LIME}"/>
    <path d="M0 28 L30 28 M26.5 25 L30 28 L26.5 31" stroke="{LIME}" stroke-width="2.5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>
  </g>''')
    g = "".join(parts)
    if mono:
        g = g.replace('fill="#fff"', f'fill="{mono}"').replace(f'fill="{LIME}"', f'fill="{mono}"').replace(f'stroke="{LIME}"', f'stroke="{mono}"')
    return f'<g transform="translate({x:.3f} {y:.3f}) scale({s:.5f})">{g}</g>'


def doc(w, h, print_elems, cut_paths, extra_layers=(), title=""):
    """A sticker document. Canvas is w x h mm; `cut_paths` become the red
    hairline cut layer, everything in `print_elems` the print layer."""
    layers = [f'<g id="Print" inkscape:groupmode="layer" inkscape:label="Print">{"".join(print_elems)}</g>']
    for lid, label, body in extra_layers:
        layers.append(f'<g id="{lid}" inkscape:groupmode="layer" inkscape:label="{label}">{"".join(body)}</g>')
    if cut_paths:
        cut = "".join(f'<path d="{d}"/>' for d in cut_paths)
        layers.append(f'<g id="Cut" inkscape:groupmode="layer" inkscape:label="Cut (laser)" '
                      f'fill="none" stroke="{CUT}" stroke-width="0.1">{cut}</g>')
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n'
            f'<svg xmlns="http://www.w3.org/2000/svg" '
            f'xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" '
            f'width="{w:.2f}mm" height="{h:.2f}mm" viewBox="0 0 {w:.3f} {h:.3f}">\n'
            f'<title>{title}</title>\n' + "\n".join(layers) + "\n</svg>\n")
