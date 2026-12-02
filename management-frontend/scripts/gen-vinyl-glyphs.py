"""Exports Inter glyph outlines for the vinyl sticker generator (app/lib/vinyl).

Stickers for cutting plotters / xTool need text as outlines: the files have to
look the same in xTool Creative Space, Inkscape or Illustrator without the
font installed. The browser cannot turn text into paths on its own, so the
outlines of the characters we need ship as data (Latin-1 plus a few marks).

    pip install fonttools
    python3 scripts/gen-vinyl-glyphs.py /path/to/inter/  > app/lib/vinyl/inter-glyphs.json

Inter is licensed under the SIL Open Font License 1.1 (rsms.me/inter).
"""
import json
import sys

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont

FONT_DIR = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/fonts/opentype/inter/"
WEIGHTS = ["Medium", "SemiBold", "Bold"]
CHARS = ([chr(c) for c in range(0x20, 0x7F)] + [chr(c) for c in range(0xA0, 0x100)]
         + list("–—‘’‚“”„…€•→←↑↓"))

out = {"license": "Inter, SIL Open Font License 1.1", "weights": {}}
for w in WEIGHTS:
    f = TTFont(f"{FONT_DIR}Inter-{w}.otf")
    gs, cmap, hmtx = f.getGlyphSet(), f.getBestCmap(), f["hmtx"]
    out["upm"] = f["head"].unitsPerEm
    out["capHeight"] = f["OS/2"].sCapHeight
    glyphs = {}
    for ch in CHARS:
        g = cmap.get(ord(ch))
        if g is None:
            continue
        pen = SVGPathPen(gs, ntos=lambda v: str(round(v)))
        gs[g].draw(pen)
        glyphs[ch] = [hmtx[g][0], pen.getCommands()]
    out["weights"][w] = glyphs
json.dump(out, sys.stdout, ensure_ascii=False, separators=(",", ":"))
