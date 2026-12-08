# Kumiko Studio (`kmk`)

Flutter multi-platform **Rectangular Kumiko Panel Designer**, **Automatic Modular Frame & BOM Calculator**, **Bambu Studio `.3mf` Multi-Plate Generator**, and **Step-by-Step Interactive Assembly Guide**.

Built to eliminate the manual spreadsheet/OpenSCAD/MakerWorld/Kumiko-Designer copy-paste juggling workflow and turn it into one smooth 4-step experience:

1. **Pick Panel Size & Printer Bed** (`180×180` A1 Mini, `250×250` P1P/P1S/X1C/A1, `320×320` H2D, or custom) — enter triangle counts or target wall dimensions in mm; all subpanels (`TL`/`ML`/`BL`/`TR`/`MR`/`BR`), borders, seams, wall hanger parity (`Even`/`Odd`), LED perimeter, unsupported BR corner warnings, and Background (`FULL` + `HALF`) triangle counts calculate automatically.
2. **Design Your Panel** — interactive rectangular Kumiko canvas featuring **only the exact 40 3D-printable MakerWorld patterns (`#1`–`#40`)**, Bambu PLA Matte filament presets + 116-swatch wood palette, click-drag paint & select tools, symmetry modes (`Mirror X`, `Mirror Y`, `4-Way`, `Tile All`), 120° rotate, mirror, Auto-Flower radial orientation, LED backlight preview, and Undo/Redo.
3. **One-Click Bambu Studio `.3mf` Export** — generates a ready-to-slice multi-plate `.3mf` archive directly in Dart (Web & Native) containing:
   - Modular frame subpanels (`TL`/`ML`/`BL`/`TR`/`MR`/`BR`), outer borders, seams, LED border background rails, and auto-selected `Even`/`Odd` wall hangers
   - Dedicated `0.10mm` layer-height Background Triangle plates (`FULL` + `HALF`)
   - Experimental **Integrate backgrounds into combs** export option: prints full and half backings in the comb colour, with a solid 0.4 mm membrane and the existing decorative-insert seating height. Saved with the project; previews and assembly instructions follow the option. Requires the official 50 mm pitch / 12 mm deep templates and all subpanel, border and background groups. The compiler checks complete ridge coverage before removing loose backgrounds; the final bottom-row variants (Small heights divisible by 3, Medium heights divisible by 4, including 8×8) are currently rejected. Print and fit-test the [single-comb trial](artifacts/integrated-backing-trial.3mf) before a full panel (A1 Mini profile; select your printer/filament in Bambu Studio).
   - Designed Pattern Insert plates grouped by filament color (single-material plates, auto-clipped half-triangles for top/bottom edges, edge keepout margins, embedded `Arachne` wall generator + `Lightning`/`Gyroid` infill settings)
   - Optional **MakerWorld `.3mf` Merger** to combine your custom pattern inserts & BG triangles into an existing downloaded MakerWorld `#1614814` frame `.3mf`.
4. **Interactive Step-by-Step Assembly Guide** — 8 guided steps tailored to your panel, including persistent print checklist tracking, color-coded subpanel dovetail map, super-glue dot map, interactive pattern/color spotlight map for installing inserts without losing your place, LED strip routing, and wall cleat measurements.

## Storage Backends
- **Web Browser**: automatic persistence to browser page storage (`localStorage`), plus direct `.3mf` and `.kmk.json` downloads.
- **Native (macOS / Linux / Windows / iOS / Android)**: automatic persistence as `.kmk.json` files in a local folder (with a **"Change Native Folder Path"** picker in the Projects drawer) plus native save dialogs.

## Running

```bash
flutter pub get
flutter test
flutter run -d chrome   # Web (browser localStorage)
flutter run -d macos    # Native desktop (filesystem storage)
```
