# WROOM-1U MDB slave enclosure: clips + screws

PETG enclosure for the `mdb_slave_esp32s3-wroom-1u` board. The lid snaps on with
4 clips. Four optional M2.5 screws in external bosses hold it more firmly.
For a lid held by clips only, see [`../clips`](../clips).

![Exploded view](preview_exploded.png)

## Board mounting

Photo taken on the printed [clips](../clips) variant. The board sits on the same
four standoffs with M2.5 heat inserts in this variant.

![Board screwed in the base](../clips/screwed_assembly.png)

## Files

| File | Content |
|------|---------|
| `base.stl` / `base.step` | Base with board standoffs and mounting ears |
| `lid.stl` / `lid.step` | Lid. The STL is flipped: outer face on the bed, clips up |
| `build_case.py` | Parametric FreeCAD source for both parts |
| `case_wroom-u1_screw-clips.3mf` | Slicer project (base + lid) |
| `case_wroom-u1-screw-clips.FCStd` | FreeCAD model: one tree node per build step, dimensions in the `Params` spreadsheet |
| `case_wroom-u1-screw-clips.solidcraft` | SolidCraft design: parameters, dimensioned sketches, timeline folders |
| `case_wroom-u1-screw-clips.solidcraft.json` | The same SolidCraft design as a command script |

## Dimensions

- Base: 195 × 54.7 × 26 mm (mounting ears and screw bosses included).
- Closed height: 28 mm.
- Board bottom sits 7 mm above the bottom of the base.

## Openings

- **USB-C:** 10 × 4.6 mm window in the west wall, flush with the connector: ~0.5 mm
  around the receptacle. Only the plug shell enters the 2 mm wall, so an overmoulded
  plug still fits. The corners are 45° chamfers, so the top bridge is only 8 mm.
- **MDB (Mini-Fit 2×3):** 15.6 mm wide slot in the south wall, open to the wall rim
  so it needs no bridge. A tab on the lid closes it from 2 mm above the header down
  to the same 12.5 mm opening as before (the plug latch still fits).
- **Terminal blocks:** one 3.2 × 7.4 mm wire window per pole with a round top for the round cable (30 poles on the south,
  north and east walls), plus a Ø4 hole in the lid above each terminal screw. The poles
  sit 5.08 mm apart, so 3.2 mm leaves 1.88 mm webs between neighbouring openings: four
  lines with a 0.4 mm nozzle (`TERM_W` in the script; 4.0 mm left 1.08 mm webs that
  printed as fragile strands). The lid hole is `TERM_HOLE`.
- **LED D0 (WS2812B):** Ø4 hole in the lid.
- **Antenna:** 3 × 2 mm slot at the top of the north wall, under the lid, close to the
  ESP32 U.FL connector.
- **SMA antenna jack:** Ø6.6 mm hole in the north wall near the USB-C end (centre 22.6 mm
  from the west inner wall, 18 mm above the bottom), for a standard SMA bulkhead jack on a
  U.FL pigtail: 1/4-36 UNS thread, 8 mm hex, 6.5 mm panel cutout, panels up to 4.4 mm
  thick. The 2 mm wall leaves enough thread for nut and washer. The jack body sits above the
  ESP32 module, and the script checks that a 10.2 × 12 mm body behind the wall touches
  neither the board nor the lid. The top of the hole is a cut-off teardrop, so it prints
  without support. Set `SMA = None` for a closed wall.
- **LTE SMA antenna jack:** a second Ø6.6 mm hole of the same type in the west wall, above
  the USB-C window (centre 12.5 mm north of the board centre line, 18 mm above the bottom),
  for the antenna of the LTE add-on module (`kicad/lte-addon-sim7080g`, SIM7080G on
  J2) on a U.FL → SMA bulkhead pigtail from the module's U.FL (J3, about 80 mm cable run).
  The north wall next to the WiFi jack is not possible: right behind it sit the J1/J2 sockets
  and the add-on itself. At the west end nothing on the board is taller than 12.3 mm, so the
  jack body has room; the script checks it against the board, the lid and the plugged-in
  add-on, and that its nut leaves 1.3 mm next to a USB-C plug. Set `SMA_LTE = None` for a
  closed wall.
- **UART debug:** 8 × 2 mm slot at the top of the north wall, under the lid, above
  the J1 header (EN/TXD/RXD/IO0). Lets debug wires out with the lid closed.
- **Ventilation:** a row of 3.4 mm diamonds (45° sides) below the board in the long walls,
  and a honeycomb of 3 mm hexagons in the lid above the relays and the centre area
  (`VENT_D`, `LID_HEX`, `LID_VENT_ZONES` in the script). Air flows in at
  the bottom and out at the top.

## Closing

- **Clips:** 4 tabs (8 × 1.2 mm, 0.8 mm catch) snap into windows in the north and
  south walls. To open, push each catch inwards through its window with a small
  screwdriver.
- **Screws (optional):** 4 external bosses with M2.5 × 5 × Ø3.5 heat inserts. Use
  M2.5 × 8 pan-head screws.

## Mounting

Two 4 mm thick ears. Each has a 10 × 4.5 mm slot for an M4 screw and two 9 × 3.2 mm
zip-tie slots. The ears are solid underneath and sit flat on the print bed, so the
screw clamps solid plastic.

## Hardware

- 8 heat inserts M2.5 × 5 × Ø3.5: 4 for the board, 4 for the lid bosses.
- Insert bore: Ø3.3 × 5.6 mm with a lead-in chamfer. Validated on a test coupon:
  3.3 mm fits, 3.4 mm is too loose. Change `INSERT_BORE` if your inserts differ.
- 4 M2.5 × 6 screws for the board. Optional: 4 M2.5 × 8 screws for the lid.

## Printing

Starting point:
- PETG, 0.4 mm nozzle, 0.2 mm layers, 3 perimeters, 20 % infill, no supports.
- Wall webs between openings are at least 1.1 mm (vents) and 1.88 mm (terminal windows).
- Base flat on its bottom face. Lid as exported: outer face on the bed.
- Vents are 45° diamonds, terminal windows have round tops and the MDB slot is open at
  the top, so the base needs no supports. The only bridges left are the USB-C top (8 mm)
  and the clip windows (8.8 mm).

## Regenerating

Edit the parameters at the top of `build_case.py`, then run from this folder:

```bash
"C:\Program Files\FreeCAD 1.1\bin\freecadcmd.exe" build_case.py
```

The script reads the board model from [`../pcb_wroom-u1.step`](../pcb_wroom-u1.step)
(STEP export of `kicad/mdb_slave_esp32s3-wroom-1u`). It rewrites the STEP and STL files
and prints geometry checks: solid validity, base/lid overlap and collisions with the
board.

### Editable CAD models

The `.FCStd` and `.solidcraft` files are generated from `build_case.py` and give the same
base and lid. Open the `Params` spreadsheet (FreeCAD, then Recompute) or the Parameters panel
(SolidCraft) to change a dimension such as `Wall`/`wall`, `TermW`/`term_w` or `SmaZ`/`sma_z`.
Adding or removing whole features (another terminal block, a new opening) is a change to
`build_case.py`; regenerate both files from the parent folder afterwards:

```bash
freecadcmd build_fcstd.py                     # both variants; VARIANT=clips for one
python3 build_solidcraft.py                   # writes the .solidcraft.json scripts
solidcraft-cli run screw-clips/case_wroom-u1-screw-clips.solidcraft.json --save screw-clips/case_wroom-u1-screw-clips.solidcraft
```

`build_fcstd.py` checks nothing by itself: compare its `Base`/`Lid` with `base.step`/`lid.step`
after a change (they matched exactly when this was written; the SolidCraft model is within
1 mm³ per part).

## Limitations

- The collision check covers the geometry in the board STEP only. Mating plugs,
  cables and tools are not modelled.
- The WS2812B LED has no 3D model in the STEP. Its position comes from the
  `.kicad_pcb` file.
- The RST and BOOT buttons are only reachable with the lid off.
- Clip retention is a first estimate. Tune `BUMP` and `CLIP_T` after a test print.
