"""Builds every board/case sticker SVG plus a preview PNG.

    pip install fonttools cairosvg
    python3 build.py

Writes ../svg/*.svg and ../preview/*.png. Needs the Inter font (OTF); set
INTER_FONT_DIR if it is not in /usr/share/fonts/opentype/inter/.
"""
import os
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

for name, make in JOBS.items():
    svg = make()
    for sub in ("svg", "preview"):
        os.makedirs(os.path.join(OUT, sub), exist_ok=True)
    with open(os.path.join(OUT, "svg", name), "w") as f:
        f.write(svg)
    cairosvg.svg2png(bytestring=svg.encode(), write_to=os.path.join(OUT, "preview", name.replace(".svg", ".png")),
                     dpi=300, background_color="#FFFFFF" if "white" in name or "ENGRAVE" in name else "#E5E7EB")
    print(name)
