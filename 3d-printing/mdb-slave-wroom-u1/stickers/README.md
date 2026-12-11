# Stickers for the WROOM-1U board and case

Labels for the [WROOM-1U enclosure](..) (both the `clips` and `screw-clips` variant), the
board and the LTE add-on, made for **print then cut** on a laser with an inkjet module
(xTool M2) — they work with any print-then-cut machine (Cricut, Silhouette) too.

![Lid sticker](preview/lid-wroom-1u_sticker_154x42.png)

Stickers for the vending machine itself ("Cashless payment", "Pay here" arrows, the QR code to
the machine page) are not here: the web app makes them per machine, under
**Machine → Print → Stickers / xTool**.

## Files

All SVGs are in **millimetres** (import at original size). All text is converted to outlines,
so no fonts are needed.

| Sticker | What it is |
|---|---|
| [`lid-wroom-1u_sticker_154x42.svg`](svg/lid-wroom-1u_sticker_154x42.svg) | Lid sticker: terminal pinout next to every screwdriver hole, relay NO/COM/NC, status LED, MDB/WiFi/LTE/USB-C at the walls, write-in fields *device*, *installed* and *notes*. The holes (terminals, LED, vents) are cut out. |
| [`lid-wroom-1u_sticker-white_154x42.svg`](svg/lid-wroom-1u_sticker-white_154x42.svg) | The same for white sticker paper with no background fill (only text, logo and lines are printed, saves ink). |
| [`lid-wroom-1u_LASER-ENGRAVE-petg.svg`](svg/lid-wroom-1u_LASER-ENGRAVE-petg.svg) | The same artwork for **engraving directly into the PETG lid**. Black = engrave; blue = lid outline and holes, for alignment only (hide that layer / do not process it). |
| [`mdb-pinout_46x30.svg`](svg/mdb-pinout_46x30.svg) | MDB header H1, top view (case wall at the bottom). |
| [`lte-module_42x16.svg`](svg/lte-module_42x16.svg) | LTE module, with fields for IMEI and SIM. |
| [`j2-pin-strip-lte_16x6.svg`](svg/j2-pin-strip-lte_16x6.svg) | Pin strip for J2 (2.54 mm pitch), pin 1 = DET (green). Very small text (1 mm), do a test print first. |
| [`antenna-wifi_15x7.svg`](svg/antenna-wifi_15x7.svg), [`antenna-lte_15x7.svg`](svg/antenna-lte_15x7.svg) | Go under the two identical SMA jacks so the antennas don't get swapped. |
| [`cable-flags_10pcs.svg`](svg/cable-flags_10pcs.svg) | Cable flags: wrap around the cable and stick the two halves together (dark middle = wrap zone, cables up to about 2.5 mm). |

Previews are in [`preview/`](preview). Positions come from `clips/build_case.py`, the pinout from the KiCad board
(`kicad/mdb_slave_esp32s3-wroom-1u`). If either changes, rebuild (below).

## Two versions of every sticker (except the engraving file)

| Folder | For | What is inside |
|---|---|---|
| [`xtool/`](xtool) (`*_xtool.svg`) | **xTool Studio / XCS** | Exactly **two objects**: the print as one embedded bitmap (600 dpi) and every cut line as one red vector path (`#FF0000`), at the same position. |
| [`svg/`](svg) | Inkscape, Illustrator, Cricut, Silhouette, editing | Pure vector, two layers: `Print` (colour) and `Cut (laser)` (red 0.1 mm hairline). |

Why the xTool version: xTool Studio assigns the processing per object, and it treats a
**bitmap as print (Printer) and a vector as laser**. In the pure vector file the print is made
of hundreds of vector paths too (every letter is an outline), so after import they look like cut
paths and have to be sorted by hand. In the `_xtool.svg` the print is one picture, so the two
are told apart at a glance. On the dark designs the print runs 1.5 mm past the cut line (bleed).

The M2 has **no blade**: stickers are cut out with the laser after printing.

## Print then cut on the xTool M2

1. Fit the inkjet module (let it calibrate the first time).
2. Load the material and tape it down, close the lid. On the right choose **Print then cut** as
   the processing mode, pick the material under **Mode**, **Apply**.
3. **Refresh background** (camera image), then measure the distance.
4. Import the `xtool/…_xtool.svg` and move it onto the material in the camera image. If it
   arrives as a group, ungroup it once: you then have the **picture** (print) and the **red
   path** (cut).
5. Click the picture → module **Printer**. Click the red path → module **455nm-10W** (cut).
   Don't use "Convert to Print then Cut" here: that traces its own contour, the file already
   brings the exact one (including the holes in the lid).
6. **Process** → **Start (1/2)** prints.
7. Remove the inkjet module, fit the laser module, swap the cable → **Start (2/2)** cuts.

Starting values for white sticker paper (xTool): ink density 80 %, cut 90 % power, 50 mm/s,
1 pass. Do a test cut first: yellow edges → 2–5 % less power, not through → 3–5 % more. For a
kiss cut (backing paper stays whole) lower the power until only film and adhesive are cut.

## ⚠️ PVC-free material only

The M2 cuts with a laser, so **never use PVC vinyl**: lasering PVC releases chlorine gas /
hydrochloric acid, which is toxic and destroys optics and mechanics. Use PVC-free sticker paper
or PET/PP sticker film (xTool sticker paper is made for this). Use a **matte** surface for the
write-in fields, permanent marker holds on it.

Engraving the PETG lid: PETG is fine to laser (no chlorine), still use extraction. Test on a
scrap piece first: dark PETG with low power, several passes and slightly defocused; too much
power melts instead of marking.

## Rebuild

```bash
pip install fonttools cairosvg
python3 src/build.py
```

Needs the [Inter](https://rsms.me/inter/) font as OTF (set `INTER_FONT_DIR` if it is not in
`/usr/share/fonts/opentype/inter/`). Writes `svg/`, `xtool/` and `preview/`.
