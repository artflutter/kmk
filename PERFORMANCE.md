# Performance round — 2026-12-07

The main improvement is designer interaction on large panels. Hover now redraws
only the preview layer. The panel retains its rendered layer, and unchanged
pattern paths, triangle outlines, and lattice geometry are reused between edits.
The screenshots captured at the same designer, export, and assembly states are
pixel-identical before and after the change.

## Measurements

Flutter **3.50.0**, `flutter build web --profile --no-wasm-dry-run`, JavaScript /
CanvasKit, Chrome **158.0.8127.108**, macOS, 1440×1000 viewport. Baseline source:
`dcfe58c`. Both runs used an isolated browser profile, reset app storage, the same
script, and no concurrent builds or tests during capture.

Designer workload: the **18×24 preset, 882 cells**, filled with Sakura Sunset;
120 hover moves followed by a 50-move paint drag. Export and assembly used an
8×8 panel. Numbers are from the baseline and final matched runs, not a population
benchmark. CPU profiling and accessibility semantics were enabled in both.

| Metric | Before | Final | Change |
| --- | ---: | ---: | ---: |
| Hover: main-thread task time | 4,336 ms | 1,615 ms | **62.8% less** |
| Hover: p95 animation-frame interval | 50.0 ms | 16.8 ms | **66.4% shorter** |
| Hover: intervals over 32 ms | 120 | 1 | **119 fewer** |
| Paint drag: main-thread task time | 2,612 ms | 2,367 ms | **9.4% less** |
| Paint drag: p95 animation-frame interval | 50.0 ms | 33.4 ms | **33.2% shorter** |
| Paint drag: browser long tasks (>50 ms) | 43 | 9 | **79.1% fewer** |

`TaskDuration` measures browser main-thread work during each scenario; it is not
wall-clock loading time. Frame intervals come from `requestAnimationFrame`, not
Flutter's native build/raster timing API. The final hover scenario lasted 4.39 s;
most of that time was idle rather than rendering. These results do not establish
mobile-device performance.

| Other scenario: main-thread task time | Before | Final |
| --- | ---: | ---: |
| First export preview | 1,845 ms | 1,958 ms |
| First assembly view | 392 ms | 448 ms |
| Seven assembly step transitions | 2,488 ms | 2,417 ms |

No speedup is claimed for first export or assembly. Packing collision checks are
still the leading export CPU cost. Assembly opening still has an approximately
104 ms long task, and its transitions reach roughly 33 ms p95 intervals. Large
paint drags also remain above a 16.7 ms frame budget. These are candidates for a
subsequent round; this change does not alter packing or mesh geometry algorithms.

## Changes

- Separate `RepaintBoundary` layers for the panel and live hover projection.
- Conditional repainting, including selection snapshots so mutable selection
  changes cannot leave stale highlights.
- Per-canvas path caches, bounded to one pattern variant per grid cell. Changing
  the lattice clears the cache; changing a cell's rotation or mirror replaces
  its paths. Color changes reuse paths without retaining old color variants.
- Reuse the controller's lattice while editing cells instead of reconstructing
  every grid cell on each paint/rotate/undo operation.
- One constant-time compilation key shared by Export and Assembly. Save state,
  checklist changes, and step navigation preserve it. Design changes, all export
  options, project identity/name, and replacement template bytes invalidate it.
  This also covers rotation/mirroring and configuration fields omitted by the
  previous key. Controller operations replace configuration/cell snapshots;
  callers should continue editing through those operations.
- Snapshot project/template inputs before asynchronous compilation loads, so the
  compiled result stays associated with the inputs used to identify it.
- Three regression tests and a reusable browser profiling script.

## Verification and coverage

- **35/35 native Flutter tests pass**, including the existing complete workflow,
  3MF archive assertions, packing checks, and assembly geometry coverage.
- **3/3 new regressions pass in Chrome**, covering lattice reuse, cache
  invalidation, retained hover rendering, and selection/paint updates.
- Static analysis: **no errors or warnings**. Flutter 3.50 reports 20 informational
  Material import deprecations, including the new test's import.
- Browser walkthrough: all five panel presets, printer presets/custom mode,
  dimensions/exact-fit controls, advanced geometry, all 39 catalog entries
  (38 shapes plus Empty), category/search filters, all 116 wood swatches,
  filament presets, paint/select/background/eyedropper tools, rotation, mirroring,
  auto-flower, fill/clear, undo/redo, all symmetry modes and design presets,
  LED/subpanel overlays, zoom/reset, all five export groups off/on, plate
  inspection, all eight assembly steps and five layers, checklist toggles,
  zoom/pan, project creation/duplication/deletion of a temporary copy, JSON
  download/import, persistence after reload, and a 390×844 setup smoke check.
- A separate raw-pointer pass painted all 38 shapes and checked their pattern
  IDs in saved project JSON; Empty was exercised too. Selected assembly pieces
  opened their linked plate inspector successfully.
- A real downloaded **2.8 MB 3MF** passed ZIP CRC and XML checks: **78 archive
  entries, 17 plates, 298 model items**. The native E2E test additionally checks
  the generated Bambu model structure and duplicate mesh IDs.
- No JavaScript page errors were recorded during the profile runs or successful
  browser sweeps. Three captured before/final screenshots have **zero changed
  pixels**.

Limits: authenticated Supabase connection/upload paths were not exercised because
no test credentials were supplied; its dialog and existing mocked tests were
checked. The asset-dependent `full_flow_e2e_test.dart` does not complete under
this SDK's Chrome widget-test harness: it times out around asset loading, and
both checked 3MF asset URLs on that test server returned 404. The test was left
unchanged. Its native run and the real profile-build browser/download workflow
pass. The interaction sweep does not cover every combination of app settings.

## Artifacts and reproduction

`build/performance/` contains the before/final JSON metrics, `.cpuprofile` files
(open in Chrome DevTools Performance/JavaScript Profiler), screenshots, visual
comparison, test logs, and interaction records. This directory is ignored by Git.

Use Flutter 3.50.0 for a comparable run. Start the server and isolated Chrome in
separate terminals from the repository root:

```sh
flutter build web --profile --no-wasm-dry-run --base-href /
python3 -m http.server 8765 --bind 127.0.0.1 --directory build/web
```

```sh
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  --headless=new --remote-debugging-port=9223 \
  --user-data-dir="$(mktemp -d /tmp/kmk-profile.XXXXXX)" \
  --no-first-run --no-default-browser-check --window-size=1440,1000 about:blank
```

```sh
npm install --prefix /tmp/kmk-profile-tools playwright
NODE_PATH=/tmp/kmk-profile-tools/node_modules node tool/profile_web.cjs comparison
```

The script uses the first tab in that dedicated Chrome session and clears storage
for `http://127.0.0.1:8765`. Run with no competing CPU-heavy work. For a before/after
comparison, rebuild each revision with the same SDK and repeat with distinct run
labels.
