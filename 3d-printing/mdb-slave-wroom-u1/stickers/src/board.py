"""Labels for the WROOM-1U board, its 3D-printed case and the LTE add-on.

Geometry is copied from 3d-printing/mdb-slave-wroom-u1/clips/build_case.py (lid holes,
vents) and the pin assignment from kicad/mdb_slave_esp32s3-wroom-1u (pad nets,
footprint rotation applied). Case frame: x east, y north, origin = board centre,
looking down onto the lid.
"""
from svgkit import *

M = 3.0
BLEED = 1.5

# ---- case geometry (build_case.py) -------------------------------------------
WALL, GAP = 2.0, 0.6
BOARD_X, BOARD_Y = 74.91, 19.25
X0, X1 = -75.6, BOARD_X + GAP
Y0, Y1 = -(BOARD_Y + 0.5), BOARD_Y + 0.5
OX0, OX1, OY0, OY1 = X0 - WALL, X1 + WALL, Y0 - WALL, Y1 + WALL   # lid outline, r = 3
LID_R = 3.0
TERM_HOLE = 4.0
LED = (-47.76, -3.43)
VENTS = [(45.2, 62.8, -7.5, 7.5), (-24.8, -0.8, -7.5, 7.5)]
MDB_X = (10.04, 24.04)          # MDB window, south wall
SMA_WIFI_X = -53.0              # north wall
SMA_LTE_Y = 12.5                # west wall
USB_Y = 0.38                    # west wall


def poles(first, other, axis="x"):
    return [((first + i * 5.08, other) if axis == "x" else (other, first + i * 5.08)) for i in range(3)]


# Terminal blocks: hole positions from build_case.py, pin names from the PCB
# (listed in hole order, i.e. west->east or south->north).
#   P4/P5/P6/P3 (rot 0): pad1 GND at the west pole.  P2/P1 (rot 180): pad3 signal west.
#   Relays P8/P9 (rot 90): pad1 south. SRD symbol: pad5 COM, pad3 NC (arm at rest), pad2 NO.
TERMINALS = [
    ("1-WIRE A", "IO15", poles(-57.79, -14.30), ["GND", "3V3", "IO15"], "S"),   # P4 (spare, bus 1)
    ("1-WIRE B", "IO16", poles(-42.23, -14.30), ["GND", "3V3", "IO16"], "S"),   # P5
    ("1-WIRE A", "IO15", poles(-26.68, -14.30), ["GND", "3V3", "IO15"], "S"),   # P6
    ("INPUT 3", "IO18", poles(-11.14, -14.30), ["GND", "3V3", "IO18"], "S"),  # P3
    ("INPUT 2", "IO17", poles(9.09, 14.30), ["IO17", "3V3", "GND"], "N"),     # P2
    ("INPUT 1", "IO6", poles(24.63, 14.30), ["IO6", "3V3", "GND"], "N"),      # P1
    ("RELAY 1", "", poles(-13.75, 70.06, "y"), ["NO", "COM", "NC"], "E"),      # P8
    ("RELAY 2", "", poles(2.74, 70.06, "y"), ["NO", "COM", "NC"], "E"),        # P9
]

INSET = 0.75     # sticker edge inside the lid edge
HOLE_CUT = 4.8   # cut diameter around the 4 mm screwdriver holes (print-then-cut tolerance)
VENT_PAD = 0.8


def lid_parts(mono=False, light=False):
    """Returns (canvas_w, canvas_h, print_elems, cut_paths, ref_paths)."""
    cw, ch = (OX1 - OX0) + 2 * M, (OY1 - OY0) + 2 * M

    def P(x, y):
        return x - OX0 + M, OY1 - y + M

    fg = SLATE if (mono or light) else WHITE
    acc = SLATE if mono else ("#4D7C0F" if light else LIME)    # lime-700: readable on white
    dim = SLATE if mono else ("#64748B" if light else SLATE_400)

    sx0, sy0 = P(OX0 + INSET, OY1 - INSET)
    sw, sh = (OX1 - OX0) - 2 * INSET, (OY1 - OY0) - 2 * INSET
    outline = rrect_d(sx0, sy0, sw, sh, LID_R - INSET)

    holes = []
    for _, _, pl, _, side in TERMINALS:      # one slot per terminal block (no 0.3 mm webs)
        (xa, ya), (xb, yb) = pl[0], pl[2]
        r = HOLE_CUT / 2
        a, b = P(min(xa, xb) - r, max(ya, yb) + r)
        holes.append(rrect_d(a, b, abs(xb - xa) + 2 * r, abs(yb - ya) + 2 * r, r))
    holes.append(circle_d(*P(*LED), 2.5))
    for x0, x1, y0, y1 in VENTS:
        a, b = P(x0 - VENT_PAD, y1 + VENT_PAD)
        holes.append(rrect_d(a, b, x1 - x0 + 2 * VENT_PAD, y1 - y0 + 2 * VENT_PAD, 1.0))

    d = []
    if not (mono or light):
        bx, by = P(OX0 + INSET - BLEED, OY1 - INSET + BLEED)
        bg = rrect_d(bx, by, sw + 2 * BLEED, sh + 2 * BLEED, LID_R - INSET + BLEED)
        d.append(f'<path fill="{SLATE}" fill-rule="evenodd" d="{bg}{"".join(holes)}"/>')

    PIN_CAP, GRP_CAP = 1.4, 1.75
    for name, gpio, pl, pins, side in TERMINALS:
        if side in "NS":
            out = 1 if side == "N" else -1                 # +y = towards the outer wall
            yh = pl[0][1]
            for (x, y), pin in zip(pl, pins):
                px, py = P(x, yh + out * (HOLE_CUT / 2 + 0.6) - (PIN_CAP if out < 0 else 0))
                d.append(text(pin, px, py, PIN_CAP, fg, "SemiBold", "middle", max_width=4.3, spacing=0.05))
            gx = (pl[0][0] + pl[2][0]) / 2
            gy = yh - out * (HOLE_CUT / 2 + 0.75) - (GRP_CAP if out > 0 else 0)
            px, py = P(gx, gy)
            d.append(text(name, px, py, GRP_CAP, acc, "SemiBold", "middle", max_width=13.0, spacing=0.1))
        else:                                              # relays, east side
            xh = pl[0][0]
            for (x, y), pin in zip(pl, pins):
                px, py = P(xh + HOLE_CUT / 2 + 0.45, y - 1.15 / 2)
                d.append(text(pin, px, py, 1.25, fg, "SemiBold", "start", max_width=3.6, spacing=0.06))
            gy = (pl[0][1] + pl[2][1]) / 2
            px, py = P(xh - HOLE_CUT / 2 - 0.6, gy)
            d.append(text(name, px, py, GRP_CAP, acc, "SemiBold", "middle", rotate=-90))
            # the rotated label's baseline sits on the hole side; nothing else needed

    # LED
    lx, ly = P(LED[0] + 3.2, LED[1] - 1.75 / 2)
    d.append(text("STATUS", lx, ly, 1.6, dim, "SemiBold"))

    # Brand block, north-west (free: no lid holes north of the centre west of P2)
    bx, by = P(-70.6, 16.6)
    lg = logo(bx, by, 9.5, bg=False, mono=SLATE if mono else None)
    d.append(lg.replace('fill="#fff"', f'fill="{SLATE}"') if light else lg)
    tx, ty = P(-59.8, 12.2)
    d.append(text("VMflow", tx, ty, 3.6, fg, "Bold"))
    tx, ty = P(-59.8, 8.7)
    d.append(text("MDB CASHLESS · ESP32-S3", tx, ty, 1.6, dim, "SemiBold", spacing=0.15))

    # Write-in fields, middle (x 1..44, y -8..8 is free). No firmware field: it changes with
    # every OTA update and the app shows it. NOTES gets two lines for whatever the operator wants.
    fx0, fx1 = 3.0, 42.5

    def write_line(y, x_from):
        lx0, ly0 = P(x_from, y - 0.15)
        lx1, _ = P(fx1, y)
        d.append(f'<path d="M{lx0:.3f} {ly0:.3f}H{lx1:.3f}" stroke="{dim}" stroke-width="0.25"/>')

    for lab, y in (("DEVICE", 6.4), ("INSTALLED", 1.6), ("NOTES", -3.2)):
        px, py = P(fx0, y)
        d.append(text(lab, px, py, 1.45, dim, "SemiBold", spacing=0.1))
        write_line(y, fx0 + 13.5)
    write_line(-7.4, fx0)

    # Wall markers along the lid edge
    def edge_tag(label, x, y, anchor="middle", rot=0, cap=1.6):
        px, py = P(x, y)
        d.append(text(label, px, py, cap, acc, "SemiBold", anchor, rotate=rot, spacing=0.12))

    # MDB (south wall slot): arrow + text above the edge
    mx = (MDB_X[0] + MDB_X[1]) / 2
    edge_tag("MDB", mx, OY0 + INSET + 3.6, cap=1.9)
    ax, ay = P(mx, OY0 + INSET + 1.0)
    d.append(f'<path d="M{ax - 1.6:.3f} {ay - 1.4:.3f}L{ax:.3f} {ay:.3f}L{ax + 1.6:.3f} {ay - 1.4:.3f}" fill="none" '
             f'stroke="{acc}" stroke-width="0.45" stroke-linecap="round" stroke-linejoin="round"/>')
    # WiFi antenna (north wall SMA), tagged from the inside of the north edge
    wx = SMA_WIFI_X
    ax, ay = P(wx, OY1 - INSET - 0.6)
    edge_tag("WIFI", wx, OY1 - INSET - 4.0, cap=1.5)
    d.append(f'<path d="M{ax - 1.4:.3f} {ay + 1.2:.3f}L{ax:.3f} {ay:.3f}L{ax + 1.4:.3f} {ay + 1.2:.3f}" fill="none" '
             f'stroke="{acc}" stroke-width="0.45" stroke-linecap="round" stroke-linejoin="round"/>')
    # West wall: LTE (y 12.5) and USB-C (y 0.38), rotated along the edge
    for lab, yy in (("LTE", SMA_LTE_Y), ("USB-C", USB_Y)):
        px, py = P(OX0 + INSET + 2.9, yy)
        d.append(text(lab, px, py, 1.5, acc, "SemiBold", "middle", rotate=90, spacing=0.12))

    ref = [rrect_d(*P(OX0, OY1), OX1 - OX0, OY1 - OY0, LID_R)]         # real lid holes
    ref += [circle_d(*P(x, y), TERM_HOLE / 2) for _, _, pl, _, _ in TERMINALS for x, y in pl]
    ref.append(circle_d(*P(*LED), 2.0))
    ref += [rrect_d(*P(x0, y1), x1 - x0, y1 - y0, 0.5) for x0, x1, y0, y1 in VENTS]
    return cw, ch, d, [outline] + holes, ref


def lid_sticker():
    cw, ch, d, cut, _ = lid_parts()
    return doc(cw, ch, d, cut, title="Lid WROOM-1U (sticker)")


def lid_sticker_light():
    """Saves ink: white sticker paper, only text, logo and lines are printed."""
    cw, ch, d, cut, _ = lid_parts(light=True)
    return doc(cw, ch, d, cut, title="Lid WROOM-1U (sticker, white)")


def lid_engrave():
    """Same artwork as laser engraving on the PETG lid: black = engrave,
    blue = lid outline and holes for alignment only (do not process)."""
    cw, ch, d, _, ref = lid_parts(mono=True)
    refl = [f'<path d="{p}" fill="none" stroke="{REF}" stroke-width="0.1"/>' for p in ref]
    return doc(cw, ch, d, [], extra_layers=[("Reference", "Reference (do not process)", refl)],
               title="Lid WROOM-1U (laser engraving, PETG)")


# ---- small labels ------------------------------------------------------------

def _plate(W, H, R, dark=True):
    d = [rect(M - BLEED, M - BLEED, W + 2 * BLEED, H + 2 * BLEED, SLATE if dark else WHITE, R + BLEED)]
    return d, [rrect_d(M, M, W, H, R)]


def antenna_tag(label):
    W, H, R = 15.0, 7.0, 1.6
    d, cut = _plate(W, H, R)
    # antenna glyph
    x, y = M + 3.2, M + 1.6
    d.append(f'<path d="M{x:.3f} {y + 4:.3f}V{y + 1.2:.3f}M{x - 1.3:.3f} {y:.3f}L{x:.3f} {y + 1.4:.3f}L{x + 1.3:.3f} {y:.3f}" '
             f'fill="none" stroke="{LIME}" stroke-width="0.5" stroke-linecap="round" stroke-linejoin="round"/>')
    d.append(text(label, M + 5.6, M + H / 2 + 1.2, 2.4, WHITE, "Bold", max_width=W - 7, spacing=0.1))
    return doc(W + 2 * M, H + 2 * M, d, cut, title=f"Antenna {label}")


def mdb_card():
    """MDB header H1, top view onto the board (north up, wall at the bottom)."""
    W, H, R = 46.0, 30.0, 2.5
    d, cut = _plate(W, H, R)
    d.append(text("MDB", M + 3, M + 6, 3.0, LIME, "Bold"))
    d.append(text("H1 · top view, case wall at the bottom", M + 3 + text_width("MDB", 3.0) + 2, M + 6, 1.5, SLATE_400, "SemiBold", max_width=W - 16))
    cells = [[("6", "COMMON"), ("5", "MASTER TX"), ("4", "MASTER RX")],
             [("3", "n. c."), ("2", "GND"), ("1", "V+ 24–34 V")]]
    gx, gy, cw_, chh = M + 3, M + 9, (W - 6) / 3, 8.6
    for r, row in enumerate(cells):
        for c, (num, lab) in enumerate(row):
            x, y = gx + c * cw_, gy + r * (chh + 1.2)
            d.append(f'<path d="{rrect_d(x + 0.3, y, cw_ - 0.6, chh, 1.2)}" fill="none" stroke="{SLATE_400}" stroke-width="0.3"/>')
            d.append(text(num, x + cw_ / 2, y + 3.6, 2.2, LIME if num in "12" else WHITE, "Bold", "middle"))
            d.append(text(lab, x + cw_ / 2, y + 7.0, 1.35, WHITE, "SemiBold", "middle", max_width=cw_ - 1.6))
    return doc(W + 2 * M, H + 2 * M, d, cut, title="MDB pinout")


def lte_label():
    W, H, R = 42.0, 16.0, 2.0
    d, cut = _plate(W, H, R)
    d.append(text("LTE-M", M + 3, M + 5.2, 2.6, LIME, "Bold"))
    d.append(text("SIM7080G · socket J2", M + 3 + text_width("LTE-M", 2.6) + 2, M + 5.2, 1.5, SLATE_400, "SemiBold", max_width=W - 17))
    for i, lab in enumerate(["IMEI", "SIM"]):
        y = M + 10 + i * 4.2
        d.append(text(lab, M + 3, y, 1.45, SLATE_400, "Bold", spacing=0.1))
        d.append(f'<path d="M{M + 10:.3f} {y + 0.1:.3f}H{M + W - 3:.3f}" stroke="{SLATE_400}" stroke-width="0.25"/>')
    return doc(W + 2 * M, H + 2 * M, d, cut, title="LTE module")


def j2_strip():
    """Pin strip for J2 (1x6, 2.54 mm) — the socket the LTE add-on plugs into.
    Lay it along the socket, pin 1 (DET/MTMS) is the west end."""
    pins = ["DET", "PWR", "TX", "RX", "GND", "3V3"]
    W, H, R = 6 * 2.54 + 1.0, 6.0, 0.8
    d, cut = _plate(W, H, R)
    for i, p in enumerate(pins):
        cx = M + 0.5 + 2.54 * (i + 0.5)
        d.append(text(p, cx + 0.45, M + H - 0.6, 1.0, LIME if i == 0 else WHITE, "Bold", "start", rotate=-90,
                      max_width=H - 1.4))
    return doc(W + 2 * M, H + 2 * M, d, cut, title="J2 pin strip")


def cable_flags():
    """Wrap-around cable flags: fold around the cable, the text shows on both sides."""
    names = ["MDB", "RELAY 1", "RELAY 2", "1-WIRE A", "1-WIRE B", "INPUT 1", "INPUT 2", "INPUT 3", "LTE", "WIFI"]
    FW, FH, WRAP, R = 22.0, 9.0, 8.0, 1.2        # each half 22 x 9, wrap section for ~2.5 mm cable
    W = 2 * FW + WRAP
    cols, gap = 2, 3.0
    rows = (len(names) + cols - 1) // cols
    cw = cols * W + (cols - 1) * gap + 2 * M
    ch = rows * FH + (rows - 1) * gap + 2 * M
    d, cut = [], []
    for k, n in enumerate(names):
        x = M + (k % cols) * (W + gap)
        y = M + (k // cols) * (FH + gap)
        d.append(rect(x - BLEED, y - BLEED, W + 2 * BLEED, FH + 2 * BLEED, SLATE, R + BLEED))
        d.append(rect(x + FW, y - 0.0, WRAP, FH, SLATE_700))
        for hx in (x + FW / 2, x + FW + WRAP + FW / 2):
            d.append(text(n, hx, y + FH / 2 + 1.25, 2.5, LIME if n in ("MDB", "LTE", "WIFI") else WHITE,
                          "Bold", "middle", max_width=FW - 3, spacing=0.1))
        cut.append(rrect_d(x, y, W, FH, R))
    return doc(cw, ch, d, cut, title="Cable flags")
