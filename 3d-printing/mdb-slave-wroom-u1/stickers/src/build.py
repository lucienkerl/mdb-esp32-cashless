"""Builds every board/case sticker SVG plus a preview PNG.

    pip install fonttools cairosvg
    python3 build.py

Writes ../svg/*.svg (layered vector), ../xtool/*.svg (for xTool Studio) and
../preview/*.png. Needs the Inter font (OTF); set
INTER_FONT_DIR if it is not in /usr/share/fonts/opentype/inter/.
"""
import base64
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cairosvg  # noqa: E402

import board  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

JOBS = {
    "lid-wroom-1u_sticker_154x42.svg": board.lid_sticker,
    "lid-wroom-1u_sticker-white_154x42.svg": board.lid_sticker_light,
    "lid-wroom-1u_LASER-ENGRAVE-petg.svg": board.lid_engrave,
    "mdb-pinout_46x30.svg": board.mdb_card,
    "lte-module_42x16.svg": board.lte_label,
    "j2-pin-strip-lte_16x6.svg": board.j2_strip,
    "antenna-wifi_15x7.svg": lambda: board.antenna_tag("WIFI"),
    "antenna-lte_15x7.svg": lambda: board.antenna_tag("LTE"),
    "cable-flags_10pcs.svg": board.cable_flags,
}

XTOOL_DPI = 600


def xtool_svg(svg):
    """xTool Studio decides per object: a bitmap goes to the Printer, a vector to the laser.
    So the print layer becomes ONE embedded PNG and every cut line ONE compound path, at the
    same coordinates in the same file. Two objects after import, nothing to sort by hand."""
    m = re.search(r'width="([\d.]+)mm" height="([\d.]+)mm"', svg)
    w, h = float(m.group(1)), float(m.group(2))
    cut_group = re.search(r'<g id="Cut"[^>]*>(.*?)</g>', svg, re.S)
    print_only = re.sub(r'<g id="(Cut|Reference)".*?</g>', "", svg, flags=re.S)
    png = cairosvg.svg2png(bytestring=print_only.encode(), dpi=XTOOL_DPI)   # transparent outside
    title = re.search(r"<title>(.*?)</title>", svg).group(1)
    cut_d = "".join(re.findall(r'd="([^"]+)"', cut_group.group(1)))
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n'
            f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
            f'width="{w:.2f}mm" height="{h:.2f}mm" viewBox="0 0 {w:.3f} {h:.3f}">\n'
            f'<title>{title} (xTool: bitmap = print, red path = cut)</title>\n'
            f'<image id="print" x="0" y="0" width="{w:.3f}" height="{h:.3f}" preserveAspectRatio="none" '
            f'xlink:href="data:image/png;base64,{base64.b64encode(png).decode()}"/>\n'
            f'<path id="cut" fill="none" stroke="#FF0000" stroke-width="0.1" d="{cut_d}"/>\n'
            f'</svg>\n')


for name, make in JOBS.items():
    svg = make()
    if '<g id="Cut"' in svg:
        os.makedirs(os.path.join(OUT, "xtool"), exist_ok=True)
        with open(os.path.join(OUT, "xtool", name.replace(".svg", "_xtool.svg")), "w") as f:
            f.write(xtool_svg(svg))
    for sub in ("svg", "preview"):
        os.makedirs(os.path.join(OUT, sub), exist_ok=True)
    with open(os.path.join(OUT, "svg", name), "w") as f:
        f.write(svg)
    cairosvg.svg2png(bytestring=svg.encode(), write_to=os.path.join(OUT, "preview", name.replace(".svg", ".png")),
                     dpi=300, background_color="#FFFFFF" if "white" in name or "ENGRAVE" in name else "#E5E7EB")
    print(name)
