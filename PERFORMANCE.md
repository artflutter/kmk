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

## Assembly guide responsiveness — 2026-12-08

The guide previously called the full assembly seam solver synchronously, including
when reusing an already packed export. A cold native test of the reported 14×13
panel on the Small 180 mm bed spent 2,877 ms packing, then blocked for another
3,142 ms building the assembly diagram.

The seam search now uses an explicit depth-first continuation stack. Its async
runner yields to the event loop on an 8 ms work budget and checks cancellation
between continuations. The synchronous validation entry point drains the same
solver. Candidate ranking, search budgets, geometry, and plate references are
preserved. CAD preparation and final materialization remain synchronous; the
budget is not a hard bound on every operation.

Completed diagrams are weakly cached by compiled result and design snapshots.
Checklist/step changes preserve that cache. The screen snapshots its inputs,
rejects stale completions, and clears old results when a new design starts.
The print checklist appears as soon as packing finishes; the diagram's finishing
indicator remains animated while seams are solved. Checklist rows and thumbnails
are created lazily with a sliver list.

The new 14×13 regression checks mid-search cancellation, event-loop heartbeats,
identical synchronous/async part placement, cache reuse, and invalidation. In a
Flutter 3.50 native debug run, the resumable build took 3,459 ms with 418 timer
heartbeats and a longest observed timer gap of 34 ms. That run follows a cancelled
build, so it is **not a matched cold-start speed benchmark**. This change targets
responsiveness and repeated opens, rather than reducing cold packing time.
A separate 200-plate widget test verifies lazy thumbnail creation and safe screen
disposal. The original solver and the revised solver produced identical positions,
rotations, component references, and seam triangles for all 171 parts of the
reported panel. Logs are in the ignored `build/performance/assembly-*.txt` files.

Final verification: **37/37 tests pass** with Flutter 3.50 in an isolated copy,
including the six assembly geometry cases and full application workflow. The web
profile build succeeds. Analysis reports no errors or warnings (21 informational
Material import deprecations). Browser/device frame timing was not measured for
this change.

## Assembly hover — 2026-12-08

Assembly hover used to repaint and replay the entire CAD scene for every focus
animation frame. Retained Flutter layers alone still left CanvasKit spending
most of its time replaying Skia pictures. The settled scene now has one explicit,
resolution-matched raster cache; hover/selection animate in a separate layer
containing only the focused parts. Layer transitions use vectors. Zoom/size/plan
changes invalidate the raster; pan reuses it. Raster allocation is capped at
8 million pixels / 4096 pixels per side, with vector rendering beyond that cap.
Images are disposed when replaced, when stale async work completes, or on exit.

Pointer moves are coalesced to one hit test per frame. A spatial index, cached
paint order, and cached scene bounds avoid scanning/sorting the whole model.
Exact CAD-path picking and thin-part tolerance remain. Non-focused colors now
stay steady during hover, and the focus outline replaces the blurred halo.

Matched Chrome 158.0.8127.108, Flutter 3.50 profile/CanvasKit runs at 1440×1000:
14×13 Small 180 mm panel, All Front, 120 pointer positions, fresh isolated browser
storage, identical sweep, and no concurrent build/test work during measurement.

| Hover metric | Before | After |
| --- | ---: | ---: |
| Browser main-thread work | 3,830 ms | 1,684 ms (**56% less**) |
| p95 animation-frame interval | 49.9 ms | 16.8 ms |
| Frame intervals over 32 ms | 109 | 2 |
| Long tasks over 50 ms | 0 | 1 (62 ms) |

These are single-run browser measurements, not mobile-device guarantees. The
remaining long task is included rather than claiming every frame meets budget.
`tool/profile_assembly_hover.cjs` reproduces the sweep against before/after builds
served on ports 8767/8768; set `NODE_PATH` to an installation of Playwright and
optionally `CHROME_PATH` to the browser executable. Artifacts, screenshots, and a
CPU profile are in the ignored `build/performance/hover-*` files.

Two real-geometry regressions cover retained hover painting, exact selection,
zoom, layer switching, pending-hover disposal, raster reuse, raster invalidation,
and image disposal. All eight selected hover/UI/workflow regressions pass.
The final web profile build succeeds. Analysis has no errors or warnings;
only the SDK's Material import deprecation notices remain.
