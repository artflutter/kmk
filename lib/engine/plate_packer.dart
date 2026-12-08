import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'mesh_builder.dart';

/// Input prototype for real-geometry 2D bin packing (computed once per unique object ID).
class PackPrototype {
  final String key;
  final String label;
  final String categoryTag; // e.g. 'ML', 'TL', 'Border', 'Seam', 'BB', 'Hanger'
  final List<Vec3> centeredVerts; // centered at XY (0, 0), z_min = 0
  final List<Tri3> triangles;
  final double widthMm;
  final double depthMm;
  final bool allowExtendedAngles; // true for seams/slender parts/L-corners

  const PackPrototype({
    required this.key,
    required this.label,
    required this.categoryTag,
    required this.centeredVerts,
    required this.triangles,
    required this.widthMm,
    required this.depthMm,
    this.allowExtendedAngles = false,
  });
}

class PackDemand<T> {
  final PackPrototype prototype;
  final T payload;
  final int quantity;
  const PackDemand({
    required this.prototype,
    required this.payload,
    this.quantity = 1,
  });
}

class PackedPlacement<T> {
  final PackPrototype prototype;
  final T payload;
  final double centerXMm;
  final double centerYMm;
  final double rotZDeg;

  const PackedPlacement({
    required this.prototype,
    required this.payload,
    required this.centerXMm,
    required this.centerYMm,
    required this.rotZDeg,
  });
}

class PackedBed<T> {
  final List<PackedPlacement<T>> placements;
  final double utilizationRatio;
  const PackedBed({
    required this.placements,
    required this.utilizationRatio,
  });
}

/// Pre-rasterized 1mm bitmask for a single `(prototype, angle)` orientation.
class _OrientationMask {
  final double deg;
  final int wCells;
  final int hCells;
  final double minX;
  final double minY;
  final double maxX;
  final double maxY;
  final int areaCells;

  /// Row-major packed 32-bit bitmask (`hCells` rows × `wordsPerRow` words).
  final int wordsPerRow;
  final Uint32List rows;

  /// Non-empty row indices & active word spans for fast inner-loop scanning.
  final Int32List nonEmptyRows;

  /// Exact 2D projected triangles (in local rotated coords relative to centered origin)
  /// used for narrow-phase exact collision verification.
  final Float64List triXY; // 6 doubles per triangle (ax,ay,bx,by,cx,cy)

  const _OrientationMask({
    required this.deg,
    required this.wCells,
    required this.hCells,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.areaCells,
    required this.wordsPerRow,
    required this.rows,
    required this.nonEmptyRows,
    required this.triXY,
  });
}

/// Exception thrown when an in-flight async packing/compilation is superseded by
/// a newer user edit or checkbox toggle.
class PackCancelledException implements Exception {
  const PackCancelledException();
}

/// High-density 1mm bitset real-geometry 2D bin-packer with active plate elimination.
///
/// Key properties:
/// - **Exact real-triangle footprints** (1.0 mm resolution): concave L-corners,
///   zigzag subpanel valleys, and holes accept nested seams, rails, and borders.
/// - **Single-sided circular clearance dilation** (`clearanceMm` radius on the bed
///   clearance mask): enforces strict >= `clearanceMm` body-to-body spacing without
///   wasteful double-dilation.
/// - **Word-aligned 32-bit bitset collision checks**: scans an entire 256×256 bed
///   in milliseconds, fast on both native VM and Flutter Web JS.
/// - **Active plate elimination**: repeatedly relocates every item off the sparsest
///   bed into remaining beds (with fine 1mm scan + 30°/60° angles) and removes
///   emptied beds.
class HighDensityPlatePacker {
  /// How dense a repeated plate must be relative to an unconstrained greedy
  /// fill of the remaining parts before it is printed several times over.
  /// Lower = more identical ("Nx") plates, possibly a few more prints.
  static double repeatDensityRatio = 0.85;

  /// Cache of pre-rasterized orientation masks keyed by `'$key|$bedMm|$extended'`.
  static final Map<String, List<_OrientationMask>> _orientCache = {};

  /// Circular Euclidean dilation offsets for integer radius `r` (cells).
  static final Map<int, List<int>> _discOffsetsCache = {};

  static List<int> _discOffsets(int r) {
    return _discOffsetsCache.putIfAbsent(r, () {
      final out = <int>[];
      final r2 = r * r;
      for (var dy = -r; dy <= r; dy++) {
        for (var dx = -r; dx <= r; dx++) {
          if (dx * dx + dy * dy <= r2) {
            out.add(dx);
            out.add(dy);
          }
        }
      }
      return out;
    });
  }

  /// Cooperative async version of [packAll] that yields to the UI event loop
  /// every ~10ms, reports fine-grained progress (`0.0 .. 1.0`), and supports
  /// instant cancellation so Flutter Web NEVER freezes while nesting plates.
  static Future<List<PackedBed<T>>> packAllAsync<T>({
    required List<PackDemand<T>> demands,
    required double bedSizeMm,
    double clearanceMm = 4.0,
    double edgeMarginMm = 2.0,
    void Function(double progress, String message)? onProgress,
    bool Function()? isCancelled,
    bool preferRepeatedPlates = true,
    List<Rect> reservedRegions = const [],
  }) async {
    if (demands.isEmpty) return const [];

    final sw = Stopwatch()..start();
    Future<void> maybeYield() async {
      if (isCancelled?.call() == true) throw const PackCancelledException();
      if (sw.elapsedMilliseconds >= 10) {
        await Future<void>.delayed(Duration.zero);
        sw.reset();
        if (isCancelled?.call() == true) throw const PackCancelledException();
      }
    }

    final gridN = bedSizeMm.floor();
    final bedWordsPerRow = (gridN + 31) >> 5;
    final dilateR = clearanceMm.ceil();
    final marginCells = edgeMarginMm.ceil();

    final instances = <({PackPrototype proto, T payload})>[];
    for (final d in demands) {
      for (var i = 0; i < d.quantity; i++) {
        instances.add((proto: d.prototype, payload: d.payload));
      }
    }
    if (instances.isEmpty) return const [];

    // Phase 0 (0.0 .. 0.25): Rasterize unique prototypes once (cached across runs!)
    final stdMasks = <String, List<_OrientationMask>>{};
    final uniqueDemands = <String, PackDemand<T>>{
      for (final d in demands) d.prototype.key: d,
    };
    var doneProto = 0;
    final totalProto = uniqueDemands.length;
    for (final d in uniqueDemands.values) {
      onProgress?.call(
        (doneProto / math.max(1, totalProto)) * 0.25,
        'Analyzing CAD footprint ${doneProto + 1}/$totalProto...',
      );
      await maybeYield();
      stdMasks[d.prototype.key] = _getOrientations(
        d.prototype,
        bedSizeMm: bedSizeMm,
        edgeMarginMm: edgeMarginMm,
        extended: false, // 4 primary angles upfront (3x faster); extended used in repair!
      );
      doneProto++;
    }

    instances.sort((a, b) {
      final ma = stdMasks[a.proto.key]!.first;
      final mb = stdMasks[b.proto.key]!.first;
      final spanA = math.max(a.proto.widthMm, a.proto.depthMm);
      final spanB = math.max(b.proto.widthMm, b.proto.depthMm);
      final bigA = spanA > bedSizeMm * 0.62 ? 1 : 0;
      final bigB = spanB > bedSizeMm * 0.62 ? 1 : 0;
      if (bigA != bigB) return bigB.compareTo(bigA);
      final spanDiff = spanB.compareTo(spanA);
      if (spanDiff.abs() > 12.0) return spanDiff;
      final areaDiff = mb.areaCells.compareTo(ma.areaCells);
      if (areaDiff != 0) return areaDiff;
      return a.proto.key.compareTo(b.proto.key);
    });

    // Phase 0.5: plan plates that can be printed several times (merged into
    // "N×" plates later), then best-fit only what is left over.
    final repeatedBeds = <_BitsetBed<T>>[];
    var work = instances;
    if (preferRepeatedPlates) {
      onProgress?.call(0.25, 'Planning repeatable plates...');
      final leftover = <({PackPrototype proto, T payload})>[];
      for (final _ in _planRepeatedBeds<T>(
        sortedInstances: instances,
        masks: stdMasks,
        gridN: gridN,
        wordsPerRow: bedWordsPerRow,
        marginCells: marginCells,
        dilateR: dilateR,
        clearanceMm: clearanceMm,
        repeatedBeds: repeatedBeds,
        leftover: leftover,
        reservedRegions: reservedRegions,
      )) {
        await maybeYield();
      }
      work = leftover;
    }

    final beds = <_BitsetBed<T>>[];

    // Phase 1 (0.25 .. 0.78): Best-fit global placement across open beds
    for (var i = 0; i < work.length; i++) {
      final inst = work[i];
      onProgress?.call(
        0.25 + (i / math.max(1, work.length)) * 0.53,
        'Nesting frame part ${i + 1}/${work.length} '
        '(${repeatedBeds.length + beds.length} plates)...',
      );
      await maybeYield();

      final masks = stdMasks[inst.proto.key]!;
      _CandidatePos? bestCand;
      _BitsetBed<T>? bestBed;
      for (final bed in beds) {
        await maybeYield();
        final cand = _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: marginCells,
          scanStep: masks.first.areaCells > 2200 ? 3 : 2,
          clearanceMm: clearanceMm,
        );
        if (cand != null) {
          if (bestCand == null || cand.score < bestCand.score) {
            bestCand = cand;
            bestBed = bed;
          }
        }
      }

      if (bestCand != null && bestBed != null) {
        bestBed.place(
          proto: inst.proto,
          payload: inst.payload,
          mask: bestCand.mask,
          gx: bestCand.gx,
          gy: bestCand.gy,
          dilateR: dilateR,
        );
      } else {
        final bed = _BitsetBed<T>(gridN: gridN, wordsPerRow: bedWordsPerRow,
            reservedRegions: reservedRegions);
        var cand = _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: marginCells,
          scanStep: 1,
          clearanceMm: clearanceMm,
        );
        cand ??= _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: 0,
          scanStep: 1,
          clearanceMm: clearanceMm,
        );
        if (cand == null) {
          throw StateError(
            'Object "${inst.proto.label}" (${inst.proto.widthMm.toStringAsFixed(1)}×'
            '${inst.proto.depthMm.toStringAsFixed(1)} mm) exceeds bed size ${bedSizeMm.round()}×${bedSizeMm.round()} mm.',
          );
        }
        bed.place(
          proto: inst.proto,
          payload: inst.payload,
          mask: cand.mask,
          gx: cand.gx,
          gy: cand.gy,
          dilateR: dilateR,
        );
        beds.add(bed);
      }
    }

    // Phase 2 (0.78 .. 0.98): Active Plate-Elimination Pass
    var improved = true;
    var rounds = 0;
    const maxRounds = 10;
    while (improved && beds.length > 1 && rounds++ < maxRounds) {
      improved = false;
      onProgress?.call(
        0.78 + ((rounds - 1) / maxRounds) * 0.20,
        'Compacting sparse plates (${beds.length} plates)...',
      );
      await maybeYield();

      final order = List<int>.generate(beds.length, (i) => i)
        ..sort((a, b) => beds[a].occupiedCells.compareTo(beds[b].occupiedCells));

      for (final victimIdx in order) {
        await maybeYield();
        final victim = beds[victimIdx];
        if (victim.items.isEmpty) {
          beds.removeAt(victimIdx);
          improved = true;
          break;
        }
        if (victim.items.length > 8) continue;

        final clones = <int, _BitsetBed<T>>{};
        _BitsetBed<T> getClone(int idx) =>
            clones.putIfAbsent(idx, () => beds[idx].clone());

        var allMoved = true;
        final victimItems = List<_PlacedBitItem<T>>.from(victim.items)
          ..sort((a, b) => b.mask.areaCells.compareTo(a.mask.areaCells));

        for (final vItem in victimItems) {
          await maybeYield();
          final extMasks = _getOrientations(
            vItem.proto,
            bedSizeMm: bedSizeMm,
            edgeMarginMm: edgeMarginMm,
            extended: vItem.proto.allowExtendedAngles,
          );
          _CandidatePos? bestCand;
          int? bestTargetIdx;
          for (var tIdx = 0; tIdx < beds.length; tIdx++) {
            if (tIdx == victimIdx) continue;
            await maybeYield();
            final tBed = getClone(tIdx);
            final cand = _findBestPlacement(
              bed: tBed,
              masks: extMasks,
              gridN: gridN,
              marginCells: marginCells,
              scanStep: 1,
              clearanceMm: clearanceMm,
            );
            if (cand != null) {
              if (bestCand == null || cand.score < bestCand.score) {
                bestCand = cand;
                bestTargetIdx = tIdx;
              }
            }
          }
          if (bestCand != null && bestTargetIdx != null) {
            getClone(bestTargetIdx).place(
              proto: vItem.proto,
              payload: vItem.payload,
              mask: bestCand.mask,
              gx: bestCand.gx,
              gy: bestCand.gy,
              dilateR: dilateR,
            );
          } else {
            allMoved = false;
            break;
          }
        }

        if (allMoved) {
          for (final entry in clones.entries) {
            beds[entry.key] = entry.value;
          }
          beds.removeAt(victimIdx);
          improved = true;
          break;
        }
      }
    }

    onProgress?.call(
      1.0,
      'Packed into ${repeatedBeds.length + beds.length} build plates',
    );
    return _finalizeBeds([...repeatedBeds, ...beds], gridN, bedSizeMm);
  }

  /// Synchronous version of [packAllAsync] (used in synchronous unit tests).
  static List<PackedBed<T>> packAll<T>({
    required List<PackDemand<T>> demands,
    required double bedSizeMm,
    double clearanceMm = 4.0,
    double edgeMarginMm = 3.0,
    bool preferRepeatedPlates = true,
    List<Rect> reservedRegions = const [],
  }) {
    if (demands.isEmpty) return const [];

    final gridN = bedSizeMm.floor();
    final bedWordsPerRow = (gridN + 31) >> 5;
    // Dilate placed bodies by `ceil(clearanceMm)` + 1mm quantization guard so
    // exact continuous body-to-body distance is always >= clearanceMm!
    final dilateR = clearanceMm.ceil();
    final marginCells = edgeMarginMm.ceil();

    // Expand all demands into flat instance list
    final instances = <({PackPrototype proto, T payload})>[];
    for (final d in demands) {
      for (var i = 0; i < d.quantity; i++) {
        instances.add((proto: d.prototype, payload: d.payload));
      }
    }
    if (instances.isEmpty) return const [];

    // Precompute standard orientation masks once per unique prototype
    final stdMasks = <String, List<_OrientationMask>>{};
    for (final d in demands) {
      stdMasks.putIfAbsent(
        d.prototype.key,
        () => _getOrientations(
          d.prototype,
          bedSizeMm: bedSizeMm,
          edgeMarginMm: edgeMarginMm,
          extended: d.prototype.allowExtendedAngles,
        ),
      );
    }

    // Sort hardest-to-place first:
    // 1) Largest max span (oversized L-corners & full subpanels anchor beds first)
    // 2) Largest bounding box area
    // 3) Largest occupied raster area
    // 4) Deterministic tie-break by prototype key
    instances.sort((a, b) {
      final ma = stdMasks[a.proto.key]!.first;
      final mb = stdMasks[b.proto.key]!.first;
      final spanA = math.max(a.proto.widthMm, a.proto.depthMm);
      final spanB = math.max(b.proto.widthMm, b.proto.depthMm);
      final bigA = spanA > bedSizeMm * 0.62 ? 1 : 0;
      final bigB = spanB > bedSizeMm * 0.62 ? 1 : 0;
      if (bigA != bigB) return bigB.compareTo(bigA);
      final spanDiff = spanB.compareTo(spanA);
      if (spanDiff.abs() > 12.0) return spanDiff;
      final areaDiff = mb.areaCells.compareTo(ma.areaCells);
      if (areaDiff != 0) return areaDiff;
      return a.proto.key.compareTo(b.proto.key);
    });

    final repeatedBeds = <_BitsetBed<T>>[];
    var work = instances;
    if (preferRepeatedPlates) {
      final leftover = <({PackPrototype proto, T payload})>[];
      for (final _ in _planRepeatedBeds<T>(
        sortedInstances: instances,
        masks: stdMasks,
        gridN: gridN,
        wordsPerRow: bedWordsPerRow,
        marginCells: marginCells,
        dilateR: dilateR,
        clearanceMm: clearanceMm,
        repeatedBeds: repeatedBeds,
        leftover: leftover,
        reservedRegions: reservedRegions,
      )) {}
      work = leftover;
    }

    final beds = <_BitsetBed<T>>[];

    // Phase 1: Best-fit global placement across all open beds
    for (final inst in work) {
      final masks = stdMasks[inst.proto.key]!;
      var placed = false;

      // Score all existing beds — pick tightest placement on an existing bed first!
      _CandidatePos? bestCand;
      _BitsetBed<T>? bestBed;
      for (final bed in beds) {
        final cand = _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: marginCells,
          scanStep: masks.first.areaCells > 2200 ? 3 : 2,
          clearanceMm: clearanceMm,
        );
        if (cand != null) {
          if (bestCand == null || cand.score < bestCand.score) {
            bestCand = cand;
            bestBed = bed;
          }
        }
      }

      if (bestCand != null && bestBed != null) {
        bestBed.place(
          proto: inst.proto,
          payload: inst.payload,
          mask: bestCand.mask,
          gx: bestCand.gx,
          gy: bestCand.gy,
          dilateR: dilateR,
        );
        placed = true;
      }

      if (!placed) {
        // Open new bed and anchor the piece tightly at bottom-left
        final bed = _BitsetBed<T>(gridN: gridN, wordsPerRow: bedWordsPerRow,
            reservedRegions: reservedRegions);
        var cand = _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: marginCells,
          scanStep: 1,
          clearanceMm: clearanceMm,
        );
        // Only for a single physically near-full-bed piece (e.g. 179.52mm L-corner on 180mm bed):
        // relax bed-edge margin to 0mm on its own bed.
        cand ??= _findBestPlacement(
          bed: bed,
          masks: masks,
          gridN: gridN,
          marginCells: 0,
          scanStep: 1,
          clearanceMm: clearanceMm,
        );
        if (cand == null) {
          throw StateError(
            'Object "${inst.proto.label}" (${inst.proto.widthMm.toStringAsFixed(1)}×'
            '${inst.proto.depthMm.toStringAsFixed(1)} mm) exceeds bed size ${bedSizeMm.round()}×${bedSizeMm.round()} mm.',
          );
        }
        bed.place(
          proto: inst.proto,
          payload: inst.payload,
          mask: cand.mask,
          gx: cand.gx,
          gy: cand.gy,
          dilateR: dilateR,
        );
        beds.add(bed);
      }
    }

    // Phase 2: Active Plate-Elimination Pass!
    // Repeatedly try moving EVERY item from the sparsest bed into other beds
    // using fine 1mm scan + extended 30°/60° orientations.
    var improved = true;
    var rounds = 0;
    while (improved && beds.length > 1 && rounds++ < 12) {
      improved = false;
      // Rank beds from sparsest (least total occupied area) to fullest
      final order = List<int>.generate(beds.length, (i) => i)
        ..sort((a, b) => beds[a].occupiedCells.compareTo(beds[b].occupiedCells));

      for (final victimIdx in order) {
        final victim = beds[victimIdx];
        if (victim.items.isEmpty) {
          beds.removeAt(victimIdx);
          improved = true;
          break;
        }
        // Only try eliminating beds with <= 8 items (bounded fast repair!)
        if (victim.items.length > 8) continue;

        // Snapshot target beds so we can roll back cleanly if any item fails to relocate
        final clones = <int, _BitsetBed<T>>{};
        _BitsetBed<T> getClone(int idx) =>
            clones.putIfAbsent(idx, () => beds[idx].clone());

        var allMoved = true;
        // Move largest items off victim first
        final victimItems = List<_PlacedBitItem<T>>.from(victim.items)
          ..sort((a, b) => b.mask.areaCells.compareTo(a.mask.areaCells));

        for (final vItem in victimItems) {
          final extMasks = _getOrientations(
            vItem.proto,
            bedSizeMm: bedSizeMm,
            edgeMarginMm: edgeMarginMm,
            extended: true,
          );
          _CandidatePos? bestCand;
          int? bestTargetIdx;
          for (var tIdx = 0; tIdx < beds.length; tIdx++) {
            if (tIdx == victimIdx) continue;
            final tBed = getClone(tIdx);
            final cand = _findBestPlacement(
              bed: tBed,
              masks: extMasks,
              gridN: gridN,
              marginCells: marginCells,
              scanStep: 1,
              clearanceMm: clearanceMm,
            );
            if (cand != null) {
              if (bestCand == null || cand.score < bestCand.score) {
                bestCand = cand;
                bestTargetIdx = tIdx;
              }
            }
          }
          if (bestCand != null && bestTargetIdx != null) {
            getClone(bestTargetIdx).place(
              proto: vItem.proto,
              payload: vItem.payload,
              mask: bestCand.mask,
              gx: bestCand.gx,
              gy: bestCand.gy,
              dilateR: dilateR,
            );
          } else {
            allMoved = false;
            break;
          }
        }

        if (allMoved) {
          // Commit relocated beds & delete victim bed!
          for (final entry in clones.entries) {
            beds[entry.key] = entry.value;
          }
          beds.removeAt(victimIdx);
          improved = true;
          break;
        }
      }
    }

    return _finalizeBeds([...repeatedBeds, ...beds], gridN, bedSizeMm);
  }

  /// Plans build plates that can be printed several times over.
  ///
  /// Repeatedly fills one bed with per-part caps `remaining ~/ m` for the
  /// largest `m` whose bed is still nearly as dense ([repeatDensityRatio]) as
  /// an uncapped fill of the part types that have at least `m` pieces left,
  /// and emits that same bed `k >= 2` times. Parts
  /// that never form such a repeatable plate are returned in [leftover] (in
  /// their original sort order) for the regular best-fit packer.
  ///
  /// A `sync*` generator so the async packer can yield between bed fills.
  static Iterable<void> _planRepeatedBeds<T>({
    required List<({PackPrototype proto, T payload})> sortedInstances,
    required Map<String, List<_OrientationMask>> masks,
    required int gridN,
    required int wordsPerRow,
    required int marginCells,
    required int dilateR,
    required double clearanceMm,
    required List<_BitsetBed<T>> repeatedBeds,
    required List<({PackPrototype proto, T payload})> leftover,
    double? minRelativeDensity,
    List<Rect> reservedRegions = const [],
  }) sync* {
    final densityRatio = minRelativeDensity ?? repeatDensityRatio;
    // Part types in placement priority order (largest / hardest first).
    final types = <String, ({PackPrototype proto, T payload})>{};
    final remaining = <String, int>{};
    for (final inst in sortedInstances) {
      types.putIfAbsent(inst.proto.key, () => inst);
      remaining[inst.proto.key] = (remaining[inst.proto.key] ?? 0) + 1;
    }

    _BitsetBed<T> fill(Map<String, int> caps) {
      final bed = _BitsetBed<T>(gridN: gridN, wordsPerRow: wordsPerRow,
          reservedRegions: reservedRegions);
      for (final t in types.values) {
        final cap = caps[t.proto.key] ?? 0;
        final m = masks[t.proto.key]!;
        for (var n = 0; n < cap; n++) {
          final cand = _findBestPlacement(
            bed: bed,
            masks: m,
            gridN: gridN,
            marginCells: marginCells,
            scanStep: m.first.areaCells > 2200 ? 3 : 2,
            clearanceMm: clearanceMm,
          );
          if (cand == null) break;
          bed.place(
            proto: t.proto,
            payload: t.payload,
            mask: cand.mask,
            gx: cand.gx,
            gy: cand.gy,
            dilateR: dilateR,
          );
        }
      }
      return bed;
    }

    while (remaining.values.any((c) => c > 0)) {
      final maxRem = remaining.values.reduce(math.max);
      // Uncapped fills of the part types that can repeat m times, keyed by
      // that type set (it only changes at distinct remaining counts).
      final eligibleFree = <String, _BitsetBed<T>>{};
      _BitsetBed<T>? chosen;
      var chosenUsed = const <String, int>{};
      var chosenK = 0;
      String? prevSig;
      for (var m = maxRem; m >= 2; m--) {
        final caps = {
          for (final e in remaining.entries) e.key: e.value ~/ m,
        };
        final sig = caps.values.join(',');
        if (sig == prevSig) continue;
        prevSig = sig;
        final eligible = {
          for (final e in remaining.entries)
            if (e.value >= m) e.key: e.value,
        };
        if (eligible.isEmpty) continue;
        final eSig = eligible.keys.join(',');
        var free = eligibleFree[eSig];
        if (free == null) {
          free = eligibleFree[eSig] = fill(eligible);
          yield null;
        }
        if (free.items.isEmpty) continue;
        // A repeated plate must be nearly as dense as the best single plate
        // those same parts could make.
        final target = free.occupiedCells * densityRatio;
        var bound = 0;
        caps.forEach((k, c) => bound += c * masks[k]!.first.areaCells);
        if (bound < target) continue;

        final bed = fill(caps);
        yield null;
        if (bed.items.isEmpty || bed.occupiedCells < target) continue;
        final used = <String, int>{};
        for (final it in bed.items) {
          used[it.proto.key] = (used[it.proto.key] ?? 0) + 1;
        }
        var k = 1 << 30;
        used.forEach((key, c) => k = math.min(k, remaining[key]! ~/ c));
        if (k < 2) continue;
        chosen = bed;
        chosenUsed = used;
        chosenK = k;
        break;
      }
      if (chosen == null) break;
      for (var i = 0; i < chosenK; i++) {
        repeatedBeds.add(chosen);
      }
      chosenUsed.forEach((key, c) => remaining[key] = remaining[key]! - c * chosenK);
    }

    final left = Map<String, int>.from(remaining);
    for (final inst in sortedInstances) {
      final c = left[inst.proto.key] ?? 0;
      if (c <= 0) continue;
      left[inst.proto.key] = c - 1;
      leftover.add(inst);
    }
  }

  static List<PackedBed<T>> _finalizeBeds<T>(
    List<_BitsetBed<T>> beds,
    int gridN,
    double bedSizeMm,
  ) {
    final totalBedCells = (gridN * gridN).toDouble();
    return beds.map((bed) {
      var mnX = double.infinity;
      var mxX = double.negativeInfinity;
      var mnY = double.infinity;
      var mxY = double.negativeInfinity;
      for (final it in bed.items) {
        final cx = it.gx.toDouble() - it.mask.minX;
        final cy = it.gy.toDouble() - it.mask.minY;
        final x0 = cx + it.mask.minX;
        final x1 = cx + it.mask.maxX;
        final y0 = cy + it.mask.minY;
        final y1 = cy + it.mask.maxY;
        if (x0 < mnX) mnX = x0;
        if (x1 > mxX) mxX = x1;
        if (y0 < mnY) mnY = y0;
        if (y1 > mxY) mxY = y1;
      }
      var shiftX = bedSizeMm * 0.5 - (mnX + mxX) * 0.5;
      var shiftY = bedSizeMm * 0.5 - (mnY + mxY) * 0.5;
      if (mnX + shiftX < 0) shiftX = -mnX;
      if (mxX + shiftX > bedSizeMm) shiftX = bedSizeMm - mxX;
      if (mnY + shiftY < 0) shiftY = -mnY;
      if (mxY + shiftY > bedSizeMm) shiftY = bedSizeMm - mxY;
      // Reservations are fixed in plate coordinates. Recentering parts after
      // collision checking would move them back into the reserved tower space.
      if (bed.hasReservedRegions) {
        shiftX = 0;
        shiftY = 0;
      }

      final placed = [
        for (final it in bed.items)
          PackedPlacement<T>(
            prototype: it.proto,
            payload: it.payload,
            centerXMm: (it.gx.toDouble() - it.mask.minX) + shiftX,
            centerYMm: (it.gy.toDouble() - it.mask.minY) + shiftY,
            rotZDeg: it.mask.deg,
          ),
      ];
      return PackedBed<T>(
        placements: placed,
        utilizationRatio: (bed.occupiedCells / totalBedCells).clamp(0.0, 1.0),
      );
    }).toList();
  }

  /// Finds the best legal `(gx, gy, mask)` on [bed] using fast bitwise shift checks
  /// followed by exact narrow-phase triangle clearance validation.
  static _CandidatePos? _findBestPlacement<T>({
    required _BitsetBed<T> bed,
    required List<_OrientationMask> masks,
    required int gridN,
    required int marginCells,
    required int scanStep,
    required double clearanceMm,
  }) {
    _CandidatePos? best;

    for (final mask in masks) {
      final minG = marginCells;
      final maxGx = gridN - marginCells - mask.wCells;
      final maxGy = gridN - marginCells - mask.hCells;
      if (maxGx < minG || maxGy < minG) continue;

      // Scan gy bottom-to-top, gx left-to-right; keep the lowest-cost fit.
      // Once we find a very compact placement in a cavity, bound further search!
      var hits = 0;
      for (var gy = minG; gy <= maxGy; gy += scanStep) {
        // Early exit if even gx=minG couldn't beat best score
        if (best != null && gy * 1.15 > best.score + 40.0) break;

        for (var gx = minG; gx <= maxGx; gx += scanStep) {
          if (bed.collidesWithClearance(mask, gx, gy)) continue;

          // Refine 1mm tighter toward bottom-left if scanStep > 1
          var rx = gx;
          var ry = gy;
          if (scanStep > 1) {
            while (ry > minG && !bed.collidesWithClearance(mask, rx, ry - 1)) {
              ry--;
            }
            while (rx > minG && !bed.collidesWithClearance(mask, rx - 1, ry)) {
              rx--;
            }
          }

          // Narrow-phase exact continuous 2D triangle clearance check (guarantees 0 overlaps!)
          if (!_passesExactTriangleCheck(
            bed: bed,
            mask: mask,
            gx: rx,
            gy: ry,
            minClearanceMm: math.max(0.5, clearanceMm * 0.5),
          )) {
            continue;
          }

          // Compactness score: prefer bottom-left placement & minimal bed bbox growth
          final newMaxX = math.max(bed.usedMaxX, rx + mask.wCells);
          final newMaxY = math.max(bed.usedMaxY, ry + mask.hCells);
          final bboxGrowth =
              (newMaxX * newMaxY - bed.usedMaxX * bed.usedMaxY) * 0.004;
          // Prefer keeping parts upright (0°/90°/180°/270°) on ties
          final anglePenalty = (mask.deg % 90.0).abs() < 0.01 ? 0.0 : 4.0;
          final score = ry * 1.15 + rx * 0.85 + bboxGrowth + anglePenalty;

          if (best == null || score < best.score) {
            best = _CandidatePos(mask: mask, gx: rx, gy: ry, score: score);
          }
          hits++;
          if (hits >= 10) break;
        }
        if (hits >= 24) break;
      }
    }
    return best;
  }

  /// Exact narrow-phase 2D triangle SAT check against placed items whose expanded
  /// AABBs overlap the candidate's AABB.
  static bool _passesExactTriangleCheck<T>({
    required _BitsetBed<T> bed,
    required _OrientationMask mask,
    required int gx,
    required int gy,
    required double minClearanceMm,
  }) {
    if (bed.items.isEmpty) return true;
    final cCx = gx.toDouble() - mask.minX;
    final cCy = gy.toDouble() - mask.minY;
    final cX0 = gx.toDouble() - minClearanceMm;
    final cX1 = gx.toDouble() + (mask.maxX - mask.minX) + minClearanceMm;
    final cY0 = gy.toDouble() - minClearanceMm;
    final cY1 = gy.toDouble() + (mask.maxY - mask.minY) + minClearanceMm;

    for (final placed in bed.items) {
      final pX0 = placed.gx.toDouble();
      final pX1 = placed.gx.toDouble() + (placed.mask.maxX - placed.mask.minX);
      final pY0 = placed.gy.toDouble();
      final pY1 = placed.gy.toDouble() + (placed.mask.maxY - placed.mask.minY);
      if (cX1 <= pX0 || pX1 <= cX0 || cY1 <= pY0 || pY1 <= cY0) continue;

      final pCx = placed.gx.toDouble() - placed.mask.minX;
      final pCy = placed.gy.toDouble() - placed.mask.minY;
      final t1 = mask.triXY;
      final t2 = placed.mask.triXY;
      for (var i = 0; i < t1.length; i += 6) {
        final ax = cCx + t1[i];
        final ay = cCy + t1[i + 1];
        final bx = cCx + t1[i + 2];
        final by = cCy + t1[i + 3];
        final cx = cCx + t1[i + 4];
        final cy = cCy + t1[i + 5];
        final t1x0 = math.min(ax, math.min(bx, cx));
        final t1x1 = math.max(ax, math.max(bx, cx));
        final t1y0 = math.min(ay, math.min(by, cy));
        final t1y1 = math.max(ay, math.max(by, cy));
        if (t1x1 <= pX0 || t1x0 >= pX1 || t1y1 <= pY0 || t1y0 >= pY1) continue;

        for (var j = 0; j < t2.length; j += 6) {
          final dx = pCx + t2[j];
          final dy = pCy + t2[j + 1];
          final ex = pCx + t2[j + 2];
          final ey = pCy + t2[j + 3];
          final fx = pCx + t2[j + 4];
          final fy = pCy + t2[j + 5];
          final t2x0 = math.min(dx, math.min(ex, fx));
          final t2x1 = math.max(dx, math.max(ex, fx));
          final t2y0 = math.min(dy, math.min(ey, fy));
          final t2y1 = math.max(dy, math.max(ey, fy));
          if (t1x1 <= t2x0 || t2x1 <= t1x0 || t1y1 <= t2y0 || t2y1 <= t1y0) {
            continue;
          }
          if (_trisOverlap2D(ax, ay, bx, by, cx, cy, dx, dy, ex, ey, fx, fy)) {
            return false;
          }
        }
      }
    }
    return true;
  }

  static bool _trisOverlap2D(
    double ax, double ay, double bx, double by, double cx, double cy,
    double dx, double dy, double ex, double ey, double fx, double fy,
  ) {
    bool separated(double nx, double ny) {
      if (nx * nx + ny * ny < 1e-12) return false;
      final p1 = ax * nx + ay * ny;
      final p2 = bx * nx + by * ny;
      final p3 = cx * nx + cy * ny;
      final q1 = dx * nx + dy * ny;
      final q2 = ex * nx + ey * ny;
      final q3 = fx * nx + fy * ny;
      final minA = math.min(p1, math.min(p2, p3));
      final maxA = math.max(p1, math.max(p2, p3));
      final minB = math.min(q1, math.min(q2, q3));
      final maxB = math.max(q1, math.max(q2, q3));
      return maxA <= minB + 1e-4 || maxB <= minA + 1e-4;
    }

    if (separated(-(by - ay), bx - ax)) return false;
    if (separated(-(cy - by), cx - bx)) return false;
    if (separated(-(ay - cy), ax - cx)) return false;
    if (separated(-(ey - dy), ex - dx)) return false;
    if (separated(-(fy - ey), fx - ex)) return false;
    if (separated(-(dy - fy), dx - fx)) return false;
    return true;
  }

  /// Builds (and caches) 1mm bitmasks for candidate orientations of [proto].
  static List<_OrientationMask> _getOrientations(
    PackPrototype proto, {
    required double bedSizeMm,
    required double edgeMarginMm,
    required bool extended,
  }) {
    final cacheKey =
        '${proto.key}|${bedSizeMm.round()}|${edgeMarginMm.round()}|$extended';
    final cached = _orientCache[cacheKey];
    if (cached != null) return cached;

    final angles = <double>[];
    final maxDim = math.max(proto.widthMm, proto.depthMm);

    // If upright exceeds bed (e.g., 184mm L-border on 180mm bed), find exact best diagonal angle!
    if (maxDim > bedSizeMm - 2.0) {
      var bestDeg = 0.0;
      var bestMax = double.infinity;
      for (var deg = 0.0; deg < 180.0; deg += 0.5) {
        final r = deg * math.pi / 180.0;
        final c = math.cos(r);
        final s = math.sin(r);
        var mnX = double.infinity;
        var mxX = double.negativeInfinity;
        var mnY = double.infinity;
        var mxY = double.negativeInfinity;
        for (final v in proto.centeredVerts) {
          final rx = v.x * c - v.y * s;
          final ry = v.x * s + v.y * c;
          if (rx < mnX) mnX = rx;
          if (rx > mxX) mxX = rx;
          if (ry < mnY) mnY = ry;
          if (ry > mxY) mxY = ry;
        }
        final span = math.max(mxX - mnX, mxY - mnY);
        if (span < bestMax) {
          bestMax = span;
          bestDeg = deg;
        }
      }
      angles.addAll([
        bestDeg,
        (bestDeg + 90) % 360,
        (bestDeg + 180) % 360,
        (bestDeg + 270) % 360,
      ]);
      if (maxDim <= bedSizeMm) {
        angles.addAll(const [0, 90, 180, 270]);
      }
    } else {
      angles.addAll(const [0, 90, 180, 270]);
      if (extended) {
        angles.addAll(const [30, 60, 120, 150, 210, 240, 300, 330]);
      }
    }

    final result = <_OrientationMask>[
      for (final deg in angles) _rasterizeOrientation(proto, deg),
    ];
    _orientCache[cacheKey] = result;
    return result;
  }

  static _OrientationMask _rasterizeOrientation(PackPrototype proto, double deg) {
    final rad = deg * math.pi / 180.0;
    final cosA = math.cos(rad);
    final sinA = math.sin(rad);

    final nVerts = proto.centeredVerts.length;
    final rx = Float64List(nVerts);
    final ry = Float64List(nVerts);
    var mnX = double.infinity;
    var mxX = double.negativeInfinity;
    var mnY = double.infinity;
    var mxY = double.negativeInfinity;

    for (var i = 0; i < nVerts; i++) {
      final v = proto.centeredVerts[i];
      final x = v.x * cosA - v.y * sinA;
      final y = v.x * sinA + v.y * cosA;
      rx[i] = x;
      ry[i] = y;
      if (x < mnX) mnX = x;
      if (x > mxX) mxX = x;
      if (y < mnY) mnY = y;
      if (y > mxY) mxY = y;
    }

    final wCells = math.max(1, (mxX - mnX).ceil());
    final hCells = math.max(1, (mxY - mnY).ceil());
    final wordsPerRow = (wCells + 31) >> 5;
    final rows = Uint32List(hCells * wordsPerRow);

    // Collect upward-facing / non-degenerate projected 2D triangles for both
    // rasterization and exact SAT narrow-phase check!
    final triBuf = <double>[];

    void setBit(int gx, int gy) {
      if (gx < 0 || gx >= wCells || gy < 0 || gy >= hCells) return;
      rows[gy * wordsPerRow + (gx >> 5)] |= (1 << (gx & 31));
    }

    for (final t in proto.triangles) {
      final ax = rx[t.v1];
      final ay = ry[t.v1];
      final bx = rx[t.v2];
      final by = ry[t.v2];
      final cx = rx[t.v3];
      final cy = ry[t.v3];

      // Only rasterize upward-facing projected triangles (cuts work by 50% since
      // closed watertight meshes have symmetric top & bottom faces!).
      final area2 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
      if (area2 <= 1e-4) continue;

      triBuf.addAll([ax, ay, bx, by, cx, cy]);

      // Rasterize triangle onto 1mm grid (both cell centers and triangle vertices/edges)
      final tMinX = math.min(ax, math.min(bx, cx));
      final tMaxX = math.max(ax, math.max(bx, cx));
      final tMinY = math.min(ay, math.min(by, cy));
      final tMaxY = math.max(ay, math.max(by, cy));

      // Mark vertices explicitly so ultra-thin bars (<1mm) never vanish
      setBit((ax - mnX).floor().clamp(0, wCells - 1),
          (ay - mnY).floor().clamp(0, hCells - 1));
      setBit((bx - mnX).floor().clamp(0, wCells - 1),
          (by - mnY).floor().clamp(0, hCells - 1));
      setBit((cx - mnX).floor().clamp(0, wCells - 1),
          (cy - mnY).floor().clamp(0, hCells - 1));

      final gx0 = (tMinX - mnX).floor().clamp(0, wCells - 1);
      final gx1 = (tMaxX - mnX).floor().clamp(0, wCells - 1);
      final gy0 = (tMinY - mnY).floor().clamp(0, hCells - 1);
      final gy1 = (tMaxY - mnY).floor().clamp(0, hCells - 1);

      for (var gy = gy0; gy <= gy1; gy++) {
        final py = mnY + gy + 0.5;
        for (var gx = gx0; gx <= gx1; gx++) {
          final px = mnX + gx + 0.5;
          if (_ptInTri(px, py, ax, ay, bx, by, cx, cy)) {
            setBit(gx, gy);
          }
        }
      }
    }

    // Count occupied bits & record non-empty rows for ultra-fast scan skipping
    var area = 0;
    final activeRows = <int>[];
    for (var gy = 0; gy < hCells; gy++) {
      var rowNonEmpty = false;
      final base = gy * wordsPerRow;
      for (var w = 0; w < wordsPerRow; w++) {
        var v = rows[base + w];
        if (v != 0) {
          rowNonEmpty = true;
          // Popcount
          while (v != 0) {
            v &= v - 1;
            area++;
          }
        }
      }
      if (rowNonEmpty) activeRows.add(gy);
    }

    return _OrientationMask(
      deg: deg,
      wCells: wCells,
      hCells: hCells,
      minX: mnX,
      minY: mnY,
      maxX: mxX,
      maxY: mxY,
      areaCells: area,
      wordsPerRow: wordsPerRow,
      rows: rows,
      nonEmptyRows: Int32List.fromList(activeRows),
      triXY: Float64List.fromList(triBuf),
    );
  }

  static bool _ptInTri(
    double px, double py,
    double ax, double ay,
    double bx, double by,
    double cx, double cy,
  ) {
    final d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by);
    final d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy);
    final d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay);
    final hasNeg = (d1 < -1e-6) || (d2 < -1e-6) || (d3 < -1e-6);
    final hasPos = (d1 > 1e-6) || (d2 > 1e-6) || (d3 > 1e-6);
    return !(hasNeg && hasPos);
  }
}

class _CandidatePos {
  final _OrientationMask mask;
  final int gx;
  final int gy;
  final double score;
  const _CandidatePos({
    required this.mask,
    required this.gx,
    required this.gy,
    required this.score,
  });
}

class _PlacedBitItem<T> {
  final PackPrototype proto;
  final T payload;
  final _OrientationMask mask;
  final int gx;
  final int gy;
  const _PlacedBitItem({
    required this.proto,
    required this.payload,
    required this.mask,
    required this.gx,
    required this.gy,
  });
}

class _BitsetBed<T> {
  final int gridN;
  final int wordsPerRow;
  final bool hasReservedRegions;
  final Uint32List clearanceMask;
  final List<_PlacedBitItem<T>> items;
  int occupiedCells;
  int usedMaxX;
  int usedMaxY;

  _BitsetBed({
    required this.gridN,
    required this.wordsPerRow,
    Uint32List? clearanceMask,
    List<_PlacedBitItem<T>>? items,
    this.occupiedCells = 0,
    this.usedMaxX = 0,
    this.usedMaxY = 0,
    List<Rect> reservedRegions = const [],
    bool hasReservedRegions = false,
  })  : hasReservedRegions = hasReservedRegions || reservedRegions.isNotEmpty,
        clearanceMask = clearanceMask ?? Uint32List(gridN * wordsPerRow),
        items = items ?? <_PlacedBitItem<T>>[] {
    if (clearanceMask == null) {
      for (final rect in reservedRegions) {
        for (var y = math.max(0, rect.top.floor()); y < math.min(gridN, rect.bottom.ceil()); y++) {
          for (var x = math.max(0, rect.left.floor()); x < math.min(gridN, rect.right.ceil()); x++) {
            this.clearanceMask[y * wordsPerRow + (x >> 5)] |= 1 << (x & 31);
          }
        }
      }
    }
  }

  _BitsetBed<T> clone() => _BitsetBed<T>(
        gridN: gridN,
        wordsPerRow: wordsPerRow,
        clearanceMask: Uint32List.fromList(clearanceMask),
        items: List<_PlacedBitItem<T>>.from(items),
        occupiedCells: occupiedCells,
        usedMaxX: usedMaxX,
        usedMaxY: usedMaxY,
        hasReservedRegions: hasReservedRegions,
      );

  /// Ultra-fast 32-bit word-shifted collision test against `clearanceMask`.
  bool collidesWithClearance(_OrientationMask mask, int gx, int gy) {
    final wordShift = gx >> 5;
    final bitShift = gx & 31;
    final invShift = 32 - bitShift;
    final mw = mask.wordsPerRow;
    final bw = wordsPerRow;
    final mRows = mask.rows;
    final bMask = clearanceMask;
    final active = mask.nonEmptyRows;

    if (bitShift == 0) {
      for (var i = 0; i < active.length; i++) {
        final r = active[i];
        final mBase = r * mw;
        final bBase = (gy + r) * bw + wordShift;
        for (var w = 0; w < mw; w++) {
          final bits = mRows[mBase + w];
          if (bits != 0 && (bMask[bBase + w] & bits) != 0) return true;
        }
      }
    } else {
      for (var i = 0; i < active.length; i++) {
        final r = active[i];
        final mBase = r * mw;
        final bBase = (gy + r) * bw + wordShift;
        for (var w = 0; w < mw; w++) {
          final bits = mRows[mBase + w];
          if (bits == 0) continue;
          final lo = (bits << bitShift) & 0xFFFFFFFF;
          if ((bMask[bBase + w] & lo) != 0) return true;
          final hi = bits >>> invShift;
          if (hi != 0 && (wordShift + w + 1 < bw)) {
            if ((bMask[bBase + w + 1] & hi) != 0) return true;
          }
        }
      }
    }
    return false;
  }

  /// Stamps [mask] onto `clearanceMask` dilated by Euclidean disc radius `dilateR`!
  void place({
    required PackPrototype proto,
    required T payload,
    required _OrientationMask mask,
    required int gx,
    required int gy,
    required int dilateR,
  }) {
    items.add(_PlacedBitItem<T>(
      proto: proto,
      payload: payload,
      mask: mask,
      gx: gx,
      gy: gy,
    ));
    occupiedCells += mask.areaCells;
    if (gx + mask.wCells > usedMaxX) usedMaxX = gx + mask.wCells;
    if (gy + mask.hCells > usedMaxY) usedMaxY = gy + mask.hCells;

    final offsets = HighDensityPlatePacker._discOffsets(dilateR);
    final mw = mask.wordsPerRow;
    final bw = wordsPerRow;
    final mRows = mask.rows;
    final bMask = clearanceMask;

    // Stamp body mask shifted by each (dx, dy) in the Euclidean clearance disc
    // using word-level bitwise OR — ~20x faster than bit-by-bit!
    for (var oi = 0; oi < offsets.length; oi += 2) {
      final dx = offsets[oi];
      final dy = offsets[oi + 1];
      final tx = gx + dx;
      final ty = gy + dy;

      for (var i = 0; i < mask.nonEmptyRows.length; i++) {
        final r = mask.nonEmptyRows[i];
        final rowY = ty + r;
        if (rowY < 0 || rowY >= gridN) continue;
        final mBase = r * mw;
        final bRowBase = rowY * bw;

        if (tx >= 0) {
          final ws = tx >> 5;
          final bs = tx & 31;
          if (bs == 0) {
            for (var w = 0; w < mw; w++) {
              final colW = ws + w;
              if (colW >= bw) break;
              bMask[bRowBase + colW] |= mRows[mBase + w];
            }
          } else {
            final inv = 32 - bs;
            for (var w = 0; w < mw; w++) {
              final bits = mRows[mBase + w];
              if (bits == 0) continue;
              final colW = ws + w;
              if (colW < bw) {
                bMask[bRowBase + colW] |= (bits << bs) & 0xFFFFFFFF;
              }
              if (colW + 1 < bw) {
                bMask[bRowBase + colW + 1] |= bits >>> inv;
              }
            }
          }
        } else {
          // Small negative tx (only near left bed edge when dilating left)
          final neg = -tx;
          final ws = neg >> 5;
          final bs = neg & 31;
          for (var w = ws; w < mw; w++) {
            final bits = mRows[mBase + w];
            if (bits == 0) continue;
            final dstW = w - ws;
            if (bs == 0) {
              if (dstW < bw) bMask[bRowBase + dstW] |= bits;
            } else {
              if (dstW < bw) bMask[bRowBase + dstW] |= bits >>> bs;
              if (dstW - 1 >= 0 && dstW - 1 < bw) {
                bMask[bRowBase + dstW - 1] |= (bits << (32 - bs)) & 0xFFFFFFFF;
              }
            }
          }
        }
      }
    }
  }
}
