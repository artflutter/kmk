import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

void main() {
  late Uint8List bytes180;
  late Uint8List bytes250;
  late Uint8List bytesInserts;

  setUpAll(() {
    bytes180 = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    bytes250 = File('assets/makerworld/250by250_v1.3mf').readAsBytesSync();
    bytesInserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
  });

  void verifyBlowoutPlan({
    required PanelConfig config,
    required Uint8List frameBytes,
    required String label,
  }) {
    final grid = KumikoGrid.fromConfig(config);
    final cells = <String, TriangleCellDesign>{
      for (final c in grid.cells)
        c.key: const TriangleCellDesign(
          patternId: 'asanoha',
          color: Color(0xFFD3B7A7),
        ),
    };
    final project = KumikoProject(
      id: 'blowout_$label',
      name: 'Blowout $label',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      config: config,
      cells: cells,
    );
    final calc = PanelCalculator.calculate(config, cells);
    final res = MakerWorldAutomator.compile(
      project: project,
      frameTemplateBytes: frameBytes,
      insertsTemplateBytes: bytesInserts,
      encodeZip: false,
    );

    final plan = AssemblyBlowoutBuilder.build(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: res,
    );

    expect(plan.countForLayer(AssemblyLayer.inner), greaterThan(0), reason: label);
    expect(plan.countForLayer(AssemblyLayer.outerFrame), greaterThan(0), reason: label);
    expect(plan.countForLayer(AssemblyLayer.seamCovers), greaterThan(0), reason: label);

    for (final p in plan.pieces) {
      final plate = plan.plateById[p.plateId];
      expect(plate, isNotNull, reason: '$label missing plate ${p.plateId}');
      expect(
        p.itemIndex,
        inInclusiveRange(0, plate!.items.length - 1),
        reason: '$label invalid itemIndex for ${p.id}',
      );
      final item = plate.items[p.itemIndex];
      expect(item.meshKey, equals(p.meshKey), reason: '$label mesh mismatch');
      final mesh = plan.meshes[p.meshKey];
      expect(mesh, isNotNull, reason: '$label missing mesh ${p.meshKey}');
      if (p.componentIndex != null) {
        expect(
          mesh!.componentSlices.any((s) => s.componentIndex == p.componentIndex),
          isTrue,
          reason: '$label missing componentSlice ${p.componentIndex}',
        );
      }
      final bounds = p.rectForSpread(0.75);
      expect(bounds.width, greaterThan(0), reason: '$label empty width');
      expect(bounds.height, greaterThan(0), reason: '$label empty height');
    }

    // Verify BG triangles & pattern inserts also have exact plate references
    expect(plan.bgLocationsByColorHex, isNotEmpty, reason: label);
    expect(plan.insertLocationsByGroupKey, isNotEmpty, reason: label);

    // Verify front vs rear separation and tight assembled bounds (no giant radial orbits)
    final frontOuter = plan.piecesForLayer(AssemblyLayerFilter.outerFrame);
    final rearParts = plan.piecesForLayer(AssemblyLayerFilter.rearMount);
    expect(frontOuter, isNotEmpty, reason: '$label front outer empty');
    expect(frontOuter.every((p) => !p.isRearPart), isTrue, reason: label);
    expect(rearParts.every((p) => p.isRearPart), isTrue, reason: label);

    final frontBounds = plan.sceneBoundsFor(AssemblyLayerFilter.all);
    expect(
      frontBounds.width,
      lessThan(plan.panelWidthMm * 1.9),
      reason: '$label front schema width should stay compact around panel',
    );

    // Verify unified stable front scene bounds across ALL 4 front stack layers (0.0mm jump!)
    for (final filter in const [
      AssemblyLayerFilter.all,
      AssemblyLayerFilter.inner,
      AssemblyLayerFilter.outerFrame,
      AssemblyLayerFilter.seamCovers,
    ]) {
      expect(
        plan.sceneBoundsFor(filter),
        equals(plan.stableFrontSceneBounds),
        reason: '$label $filter must share identical stable front scene bounds',
      );
    }
    expect(
      plan.sceneBoundsFor(AssemblyLayerFilter.rearMount),
      equals(plan.stableSceneBounds),
    );
    for (final filter in AssemblyLayerFilter.values) {
      final activeIds = plan.piecesForLayer(filter).map((p) => p.id).toSet();
      final contextIds =
          plan.contextPiecesForLayer(filter).map((p) => p.id).toSet();
      expect(
        activeIds.intersection(contextIds),
        isEmpty,
        reason: '$label $filter active and grayed-out context pieces must not overlap',
      );
    }
    expect(plan.contextPiecesForLayer(AssemblyLayerFilter.inner), isEmpty);
    expect(
      plan.contextPiecesForLayer(AssemblyLayerFilter.outerFrame).length,
      equals(plan.piecesForLayer(AssemblyLayerFilter.inner).length),
      reason: '$label Outer Frame must keep Inner layer grayed out underneath',
    );
    expect(
      plan.contextPiecesForLayer(AssemblyLayerFilter.seamCovers).length,
      equals(
        plan.piecesForLayer(AssemblyLayerFilter.inner).length +
            plan.piecesForLayer(AssemblyLayerFilter.outerFrame).length,
      ),
      reason: '$label Seam Covers must keep Inner + Outer Frame grayed out underneath',
    );
    expect(plan.contextPiecesForLayer(AssemblyLayerFilter.all), isEmpty);

    // Verify every single piece carries a real projected CAD mesh Path!
    for (final p in plan.pieces) {
      expect(p.meshTriCount, greaterThan(0), reason: '$label ${p.id} empty mesh');
    }

    // Verify distinct per-part highlight colors & exact real CAD mesh hit-testing
    final distinctColors = frontOuter.map((p) => p.highlightColor).toSet();
    expect(distinctColors.length, greaterThanOrEqualTo(4), reason: label);

    final tlBorder = frontOuter
        .where((p) =>
            p.role == BlowoutPartRole.cornerBorder &&
            p.side == BlowoutSide.topLeft)
        .firstOrNull;
    if (tlBorder != null) {
      expect(
        tlBorder.containsPointMm(tlBorder.labelAnchorMm, toleranceMm: 2.0),
        isTrue,
        reason: '$label TL real CAD corner border should hit its solid arm',
      );
      expect(
        tlBorder.containsPointMm(
          Offset(tlBorder.assembledBoundsMm.right - 8, tlBorder.assembledBoundsMm.bottom - 8),
        ),
        isFalse,
        reason: '$label TL real CAD L-border must NOT capture hollow interior space',
      );
    }
  }

  test('Blowout schema classifies all 3 layers & links 1-to-1 to packed plates across Small 5x4, Small 7x7 (multi-component P11!), and Medium 16x14', () {
    verifyBlowoutPlan(
      config: const PanelConfig(
        widthTriangles: 5,
        heightTriangles: 4,
        bedPreset: PrinterBedPreset.small180,
      ),
      frameBytes: bytes180,
      label: 'Small_5x4',
    );
    verifyBlowoutPlan(
      config: const PanelConfig(
        widthTriangles: 7,
        heightTriangles: 7,
        bedPreset: PrinterBedPreset.small180,
      ),
      frameBytes: bytes180,
      label: 'Small_7x7',
    );
    verifyBlowoutPlan(
      config: const PanelConfig(
        widthTriangles: 16,
        heightTriangles: 14,
        bedPreset: PrinterBedPreset.medium250,
      ),
      frameBytes: bytes250,
      label: 'Medium_16x14',
    );
  });

  test('Small Plate 11 retains Outer Frame (4) + Seam Covers (2) after border re-segmentation', () {
    // Use 7x8 (rowIdx = 2) so both top & bottom borders use 1-row 29.73mm seams
    // (requiring both Plate 11's top-handed & bottom-handed seam components!).
    const cfg = PanelConfig(
      widthTriangles: 7,
      heightTriangles: 8,
      bedPreset: PrinterBedPreset.small180,
    );
    final grid = KumikoGrid.fromConfig(cfg);
    final project = KumikoProject(
      id: 'p11_split',
      name: 'P11 Split',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      config: cfg,
    );
    final calc = PanelCalculator.calculate(cfg, const {});
    final res = MakerWorldAutomator.compile(
      project: project,
      frameTemplateBytes: bytes180,
      insertsTemplateBytes: bytesInserts,
      encodeZip: false,
    );
    final plan = AssemblyBlowoutBuilder.build(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: res,
    );

    final p11Pieces = plan.pieces.where((p) => p.sourcePlateId == 11).toList();
    expect(p11Pieces.length, equals(6));
    expect(
      p11Pieces.where((p) => p.layer == AssemblyLayer.outerFrame).length,
      equals(4),
    );
    expect(
      p11Pieces.where((p) => p.layer == AssemblyLayer.seamCovers).length,
      equals(2),
    );
    final standaloneBorders = p11Pieces.where((p) => plan.meshes[p.meshKey]!.borderPlacement != null).toList();
    expect(standaloneBorders.length, 2);
    expect(standaloneBorders.every((p) => p.componentIndex == null), isTrue);
    expect(p11Pieces.where((p) => p.componentIndex != null).map((p) => p.componentIndex).toSet().length, 4);
    for (final p in p11Pieces) {
      expect(plan.plateById[p.plateId]!.items[p.itemIndex].meshKey, p.meshKey);
    }
  });

  test('Outer borders & structural frames connect end-to-end with 0 gap & 0 overlap across Small 5x4, 5x5, 6x6, 7x7, 8x8 and Medium 8x8, 12x14, 16x14 (including shuffled plate order)', () {
    void verifyPerimeterInvariants({
      required PanelConfig config,
      required Uint8List frameBytes,
      required String label,
      bool reversePlates = false,
    }) {
      final grid = KumikoGrid.fromConfig(config);
      final project = KumikoProject(
        id: 'perim_$label',
        name: 'Perim $label',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: config,
      );
      final calc = PanelCalculator.calculate(config, const {});
      var res = MakerWorldAutomator.compile(
        project: project,
        frameTemplateBytes: frameBytes,
        insertsTemplateBytes: bytesInserts,
        encodeZip: false,
      );
      if (reversePlates) {
        final reversed = [
          for (final pl in res.plates.reversed)
            BuildPlatePlan(
              plateId: pl.plateId,
              name: pl.name,
              category: pl.category,
              filamentColor: pl.filamentColor,
              filamentName: pl.filamentName,
              settings: pl.settings,
              items: pl.items.reversed.toList(),
            ),
        ];
        res = ThreeMfExportResult(
          bytes: res.bytes,
          plates: reversed,
          meshes: res.meshes,
          bedSizeMm: res.bedSizeMm,
          filamentHexes: res.filamentHexes,
          totalObjectInstances: res.totalObjectInstances,
          uniqueMeshCount: res.uniqueMeshCount,
        );
      }

      final plan = AssemblyBlowoutBuilder.build(
        project: project,
        grid: grid,
        calc: calc,
        exportResult: res,
      );

      final frontOuter = plan.piecesForLayer(AssemblyLayerFilter.outerFrame);

      // Helper to verify an edge's contiguous intervals [start .. end]
      void checkBorderEdge({
        required String edgeName,
        required double startCoord,
        required double endCoord,
        required List<(double, double)> railIntervals,
      }) {
        final sorted = List<(double, double)>.from(railIntervals)
          ..sort((a, b) => a.$1.compareTo(b.$1));
        if (sorted.isEmpty) {
          expect(
            (endCoord - startCoord).abs(),
            lessThanOrEqualTo(0.5),
            reason: '$label $edgeName border gap without rails: $startCoord..$endCoord',
          );
          return;
        }
        expect(
          (sorted.first.$1 - startCoord).abs(),
          lessThanOrEqualTo(0.5),
          reason: '$label $edgeName first border rail start mismatch (${sorted.first.$1} vs $startCoord)',
        );
        for (var i = 0; i + 1 < sorted.length; i++) {
          expect(
            (sorted[i + 1].$1 - sorted[i].$2).abs(),
            lessThanOrEqualTo(0.5),
            reason: '$label $edgeName border rails $i..${i + 1} gap/overlap (${sorted[i].$2} vs ${sorted[i + 1].$1})',
          );
        }
        expect(
          (sorted.last.$2 - endCoord).abs(),
          lessThanOrEqualTo(0.5),
          reason: '$label $edgeName last border rail end mismatch (${sorted.last.$2} vs $endCoord)',
        );
      }

      BlowoutPiece cornerBy(BlowoutPartRole role, BlowoutSide side) =>
          frontOuter.firstWhere((p) => p.role == role && p.side == side);

      final tlB = cornerBy(BlowoutPartRole.cornerBorder, BlowoutSide.topLeft).assembledBoundsMm;
      final trB = cornerBy(BlowoutPartRole.cornerBorder, BlowoutSide.topRight).assembledBoundsMm;
      final blB = cornerBy(BlowoutPartRole.cornerBorder, BlowoutSide.bottomLeft).assembledBoundsMm;
      final brB = cornerBy(BlowoutPartRole.cornerBorder, BlowoutSide.bottomRight).assembledBoundsMm;

      final leftVB = frontOuter
          .where((p) => p.role == BlowoutPartRole.vertBorder && p.side == BlowoutSide.left)
          .map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom))
          .toList();
      final rightVB = frontOuter
          .where((p) => p.role == BlowoutPartRole.vertBorder && p.side == BlowoutSide.right)
          .map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom))
          .toList();
      final topHB = frontOuter
          .where((p) => p.role == BlowoutPartRole.horizBorder && p.side == BlowoutSide.top)
          .map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right))
          .toList();
      final botHB = frontOuter
          .where((p) => p.role == BlowoutPartRole.horizBorder && p.side == BlowoutSide.bottom)
          .map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right))
          .toList();

      checkBorderEdge(edgeName: 'Left', startCoord: tlB.bottom, endCoord: blB.top, railIntervals: leftVB);
      checkBorderEdge(edgeName: 'Right', startCoord: trB.bottom, endCoord: brB.top, railIntervals: rightVB);
      checkBorderEdge(edgeName: 'Top', startCoord: tlB.right, endCoord: trB.left, railIntervals: topHB);
      checkBorderEdge(edgeName: 'Bottom', startCoord: blB.right, endCoord: brB.left, railIntervals: botHB);

      // Structural frame mating datum checks (outer dovetails overhang outward
      // by 1.69165mm, so interior corner-to-rail end joints butt flush at 0.0mm!)
      const frameOverhang = 0.0;
      final tlF = cornerBy(BlowoutPartRole.cornerFrame, BlowoutSide.topLeft).assembledBoundsMm;
      final trF = cornerBy(BlowoutPartRole.cornerFrame, BlowoutSide.topRight).assembledBoundsMm;
      final blF = cornerBy(BlowoutPartRole.cornerFrame, BlowoutSide.bottomLeft).assembledBoundsMm;
      final brF = cornerBy(BlowoutPartRole.cornerFrame, BlowoutSide.bottomRight).assembledBoundsMm;

      void checkFrameEdge({
        required String edgeName,
        required double startDatum,
        required double endDatum,
        required List<(double, double)> railIntervals,
      }) {
        final sorted = List<(double, double)>.from(railIntervals)
          ..sort((a, b) => a.$1.compareTo(b.$1));
        if (sorted.isEmpty) {
          expect(
            (endDatum - startDatum).abs(),
            lessThanOrEqualTo(0.8),
            reason: '$label $edgeName frame datum gap without rails: $startDatum..$endDatum',
          );
          return;
        }
        expect(
          (sorted.first.$1 - startDatum).abs(),
          lessThanOrEqualTo(0.8),
          reason: '$label $edgeName first frame rail mismatch (${sorted.first.$1} vs $startDatum)',
        );
        for (var i = 0; i + 1 < sorted.length; i++) {
          expect(
            (sorted[i + 1].$1 - sorted[i].$2).abs(),
            lessThanOrEqualTo(0.8),
            reason: '$label $edgeName frame rails $i..${i + 1} gap/overlap',
          );
        }
        expect(
          (sorted.last.$2 - endDatum).abs(),
          lessThanOrEqualTo(0.8),
          reason: '$label $edgeName last frame rail mismatch (${sorted.last.$2} vs $endDatum)',
        );
      }

      final leftVF = frontOuter
          .where((p) => p.role == BlowoutPartRole.vertFrame && p.side == BlowoutSide.left)
          .map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom))
          .toList();
      final rightVF = frontOuter
          .where((p) => p.role == BlowoutPartRole.vertFrame && p.side == BlowoutSide.right)
          .map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom))
          .toList();
      final topHF = frontOuter
          .where((p) => p.role == BlowoutPartRole.horizFrame && p.side == BlowoutSide.top)
          .map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right))
          .toList();
      final botHF = frontOuter
          .where((p) => p.role == BlowoutPartRole.horizFrame && p.side == BlowoutSide.bottom)
          .map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right))
          .toList();

      checkFrameEdge(
        edgeName: 'Left',
        startDatum: tlF.bottom - frameOverhang,
        endDatum: blF.top + frameOverhang,
        railIntervals: leftVF,
      );
      checkFrameEdge(
        edgeName: 'Right',
        startDatum: trF.bottom - frameOverhang,
        endDatum: brF.top + frameOverhang,
        railIntervals: rightVF,
      );
      checkFrameEdge(
        edgeName: 'Top',
        startDatum: tlF.right - frameOverhang,
        endDatum: trF.left + frameOverhang,
        railIntervals: topHF,
      );
      checkFrameEdge(
        edgeName: 'Bottom',
        startDatum: blF.right - frameOverhang,
        endDatum: brF.left + frameOverhang,
        railIntervals: botHF,
      );
    }

    for (final (w, h) in const [(5, 4), (5, 5), (6, 6), (7, 7), (8, 8)]) {
      final cfg = PanelConfig(
        widthTriangles: w,
        heightTriangles: h,
        bedPreset: PrinterBedPreset.small180,
      );
      verifyPerimeterInvariants(config: cfg, frameBytes: bytes180, label: 'Small_${w}x$h');
      verifyPerimeterInvariants(
        config: cfg,
        frameBytes: bytes180,
        label: 'Small_${w}x${h}_rev',
        reversePlates: true,
      );
    }
    for (final (w, h) in const [(8, 8), (12, 14), (16, 14)]) {
      final cfg = PanelConfig(
        widthTriangles: w,
        heightTriangles: h,
        bedPreset: PrinterBedPreset.medium250,
      );
      verifyPerimeterInvariants(config: cfg, frameBytes: bytes250, label: 'Medium_${w}x$h');
      verifyPerimeterInvariants(
        config: cfg,
        frameBytes: bytes250,
        label: 'Medium_${w}x${h}_rev',
        reversePlates: true,
      );
    }
  });

  test(
    'Seam covers sit 100% on true inter-piece joint edges with 0 overlaps & exact border-stub alignment across Small & Medium panels',
    () {
      bool pathCoversPt(Path path, Offset pt, double tol) {
        if (path.contains(pt)) return true;
        return path.contains(Offset(pt.dx + tol, pt.dy)) ||
            path.contains(Offset(pt.dx - tol, pt.dy)) ||
            path.contains(Offset(pt.dx, pt.dy + tol)) ||
            path.contains(Offset(pt.dx, pt.dy - tol)) ||
            path.contains(Offset(pt.dx + tol * 0.707, pt.dy + tol * 0.707)) ||
            path.contains(Offset(pt.dx - tol * 0.707, pt.dy + tol * 0.707)) ||
            path.contains(Offset(pt.dx + tol * 0.707, pt.dy - tol * 0.707)) ||
            path.contains(Offset(pt.dx - tol * 0.707, pt.dy - tol * 0.707));
      }

      bool pointInTris(List<Offset> tris, Offset p, {double eps = 1e-4}) {
        for (var i = 0; i + 2 < tris.length; i += 3) {
          final a = tris[i];
          final b = tris[i + 1];
          final c = tris[i + 2];
          final d1 = (b.dx - a.dx) * (p.dy - a.dy) - (b.dy - a.dy) * (p.dx - a.dx);
          final d2 = (c.dx - b.dx) * (p.dy - b.dy) - (c.dy - b.dy) * (p.dx - b.dx);
          final d3 = (a.dx - c.dx) * (p.dy - c.dy) - (a.dy - c.dy) * (p.dx - c.dx);
          final hasNeg = d1 < -eps || d2 < -eps || d3 < -eps;
          final hasPos = d1 > eps || d2 > eps || d3 > eps;
          if (!(hasNeg && hasPos)) return true;
        }
        return false;
      }

      void verifySeamInvariants({
        required PanelConfig config,
        required Uint8List frameBytes,
        required String label,
        required double minCoverageRatio,
      }) {
        final grid = KumikoGrid.fromConfig(config);
        final cells = <String, TriangleCellDesign>{
          for (final c in grid.cells)
            c.key: const TriangleCellDesign(
              patternId: 'asanoha',
              color: Color(0xFFD3B7A7),
            ),
        };
        final project = KumikoProject(
          id: 'seam_$label',
          name: 'Seam $label',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          config: config,
          cells: cells,
        );
        final calc = PanelCalculator.calculate(config, cells);
        final res = MakerWorldAutomator.compile(
          project: project,
          frameTemplateBytes: frameBytes,
          insertsTemplateBytes: bytesInserts,
          encodeZip: false,
        );
        final plan = AssemblyBlowoutBuilder.build(
          project: project,
          grid: grid,
          calc: calc,
          exportResult: res,
        );

        // Reconstruct diagonal lattice edges from grid (with endpoints & unit normals!)
        final edges = <({Offset a, Offset b, Offset p25, Offset p50, Offset p75, Offset n})>[];
        final seen = <String>{};
        String pk(Offset p) => '${(p.dx * 10).round()},${(p.dy * 10).round()}';
        for (final c in grid.cells) {
          final v = c.outlineVertices;
          for (final (u, w) in [(v[0], v[1]), (v[1], v[2]), (v[2], v[0])]) {
            if ((u.dx - w.dx).abs() < 10.0 || (u.dy - w.dy).abs() < 5.0) continue;
            final ku = pk(u), kw = pk(w);
            final k = ku.compareTo(kw) <= 0 ? '$ku|$kw' : '$kw|$ku';
            if (!seen.add(k)) continue;
            final dx = w.dx - u.dx;
            final dy = w.dy - u.dy;
            final len = math.sqrt(dx * dx + dy * dy);
            edges.add((
              a: u,
              b: w,
              p25: Offset.lerp(u, w, 0.25)!,
              p50: Offset.lerp(u, w, 0.50)!,
              p75: Offset.lerp(u, w, 0.75)!,
              n: Offset(-dy / len, dx / len),
            ));
          }
        }

        // Compute true shared joint edges S = { e : ownerCount >= 2 }
        final owners = List.generate(edges.length, (_) => <String>{});
        for (final p in plan.pieces) {
          if (p.layer == AssemblyLayer.inner ||
              p.role == BlowoutPartRole.cornerFrame ||
              p.role == BlowoutPartRole.horizFrame ||
              p.role == BlowoutPartRole.vertFrame) {
            final inf = p.assembledBoundsMm.inflate(4.6);
            for (var i = 0; i < edges.length; i++) {
              final e = edges[i];
              if (!inf.contains(e.p50)) continue;
              if (pathCoversPt(p.meshPathMm, e.p50, 2.6) &&
                  pathCoversPt(p.meshPathMm, e.p25, 2.6) &&
                  pathCoversPt(p.meshPathMm, e.p75, 2.6)) {
                owners[i].add(p.id);
              }
            }
          }
        }
        final jointSet = <int>{
          for (var i = 0; i < edges.length; i++)
            if (owners[i].length >= 2) i,
        };
        expect(jointSet, isNotEmpty, reason: '$label should have shared joints');

        final seams = plan.piecesForLayer(AssemblyLayerFilter.seamCovers);
        expect(
          seams.any((s) => s.shortLabel == 'Spare Seam'),
          isFalse,
          reason: '$label must not emit floating Spare Seam pieces',
        );
        final placed = seams;
        expect(placed, isNotEmpty, reason: '$label should place seams');

        final coveredJoints = <int>{};
        final coverBy = <int, int>{};
        var nonJointHits = 0;
        var overlapHits = 0;
        var offCenterHits = 0;

        for (var sIdx = 0; sIdx < placed.length; sIdx++) {
          final s = placed[sIdx];
          // Physical rigid-only invariant: NO optional mirrorX reflection!
          expect(
            s.mirrorX,
            isFalse,
            reason: '$label seam ${s.id} must use fixed front turnover + rigid rotation only (mirrorX=false)',
          );
          expect(
            s.assembledTriPtsMm,
            isNotEmpty,
            reason: '$label seam ${s.id} must expose assembled 2D cap triangles',
          );

          final r = s.assembledBoundsMm;
          // LAW 1: No seam may ever protrude past the inner frame walls!
          final frameLeft = -config.gridThicknessMm * 0.5;
          final frameRight = grid.innerWidthMm + config.gridThicknessMm * 0.5;
          final frameTop = -config.gridThicknessMm;
          final frameBottom = grid.innerHeightMm + config.gridThicknessMm;
          expect(
            r.left,
            greaterThanOrEqualTo(frameLeft - 0.15),
            reason: '$label seam ${s.id} protrudes past left frame wall ($frameLeft): left=${r.left.toStringAsFixed(2)}',
          );
          expect(
            r.right,
            lessThanOrEqualTo(frameRight + 0.15),
            reason: '$label seam ${s.id} protrudes past right frame wall ($frameRight): right=${r.right.toStringAsFixed(2)}',
          );
          expect(
            r.top,
            greaterThanOrEqualTo(frameTop - 0.25),
            reason: '$label seam ${s.id} protrudes past top frame wall ($frameTop): top=${r.top.toStringAsFixed(2)}',
          );
          expect(
            r.bottom,
            lessThanOrEqualTo(frameBottom + 0.25),
            reason: '$label seam ${s.id} protrudes past bottom frame wall ($frameBottom): bottom=${r.bottom.toStringAsFixed(2)}',
          );

          // LAW 2: Any horizontal seam's ~1.73mm vertical flat double-cut end
          // must sit flush on frameLeft or frameRight, NEVER in the interior!
          if (r.width > r.height + 5.0) {
            final edgeCnt = <String, int>{};
            final edgePts = <String, (Offset, Offset)>{};
            String qp(Offset p) =>
                '${(p.dx * 1000).round()},${(p.dy * 1000).round()}';
            final tPts = s.assembledTriPtsMm;
            for (var ti = 0; ti + 2 < tPts.length; ti += 3) {
              for (final (u, v) in [
                (tPts[ti], tPts[ti + 1]),
                (tPts[ti + 1], tPts[ti + 2]),
                (tPts[ti + 2], tPts[ti]),
              ]) {
                final qu = qp(u), qv = qp(v);
                if (qu == qv) continue;
                final ek = qu.compareTo(qv) <= 0 ? '$qu|$qv' : '$qv|$qu';
                edgeCnt[ek] = (edgeCnt[ek] ?? 0) + 1;
                edgePts[ek] = (u, v);
              }
            }
            edgeCnt.forEach((ek, cnt) {
              if (cnt != 1) return;
              final (u, v) = edgePts[ek]!;
              if ((u.dx - v.dx).abs() > 0.03) return;
              final dy = (u.dy - v.dy).abs();
              if (dy < 1.2 || dy > 2.2) return;
              final x = (u.dx + v.dx) * 0.5;
              final onWall = (x - frameLeft).abs() <= 0.25 ||
                  (x - frameRight).abs() <= 0.25;
              expect(
                onWall,
                isTrue,
                reason:
                    '$label horizontal seam ${s.id} (${s.meshKey}) has double-cut vertical flat end in interior at x=${x.toStringAsFixed(2)} (must be on frameLeft=$frameLeft or frameRight=$frameRight)',
              );
            });
          }

          final inf = r.inflate(2.5);
          var pieceCov = 0;
          for (var i = 0; i < edges.length; i++) {
            final e = edges[i];
            if (!inf.contains(e.p50)) continue;
            // Exact dead-center containment (tol = 0.0mm via exact triangle test!)
            if (pointInTris(s.assembledTriPtsMm, e.p50) &&
                pointInTris(s.assembledTriPtsMm, e.p25) &&
                pointInTris(s.assembledTriPtsMm, e.p75)) {
              pieceCov++;
              // Verify 3.0mm strut is centered within < 0.05mm on BOTH flanks!
              final inPos = pointInTris(s.assembledTriPtsMm, e.p50 + e.n * 1.45);
              final inNeg = pointInTris(s.assembledTriPtsMm, e.p50 - e.n * 1.45);
              final outPos = pointInTris(s.assembledTriPtsMm, e.p50 + e.n * 1.55);
              final outNeg = pointInTris(s.assembledTriPtsMm, e.p50 - e.n * 1.55);
              if (!inPos || !inNeg || outPos || outNeg) {
                offCenterHits++;
              }
              if (!jointSet.contains(i)) {
                nonJointHits++;
              } else if (!coveredJoints.add(i)) {
                overlapHits++;
              } else {
                coverBy[i] = sIdx;
              }
            }
          }
          expect(pieceCov, greaterThan(0),
              reason: '$label ${s.id} (${s.shortLabel}) must cover >= 1 joint');

          // Border-stubbed seams must sit strictly at top or bottom border
          if (r.height <= r.width + 2.0) {
            final rem = r.height - (r.height / 25.0).floor() * 25.0;
            if (rem > 4.1 && rem < 8.0) {
              final atTop = r.top <= 4.0;
              final atBot = r.bottom >= grid.innerHeightMm - 4.0;
              expect(atTop || atBot, isTrue,
                  reason:
                      '$label border-stubbed seam ${s.id} (${r.width.toStringAsFixed(1)}x${r.height.toStringAsFixed(1)}) must sit on top or bottom border, got y=${r.top.toStringAsFixed(1)}..${r.bottom.toStringAsFixed(1)}');
            }
          }
        }

        // Exact pairwise 2D triangle-clipping ZERO-OVERLAP invariant (0.0 mm²)!
        var maxPairOverlapMm2 = 0.0;
        String worstPair = '';
        for (var i = 0; i < placed.length; i++) {
          final a = placed[i];
          for (var j = i + 1; j < placed.length; j++) {
            final b = placed[j];
            if (!a.assembledBoundsMm.overlaps(b.assembledBoundsMm)) continue;
            final ov = AssemblyBlowoutBuilder.meshPairOverlapAreaMm2(
              a.assembledTriPtsMm,
              b.assembledTriPtsMm,
            );
            if (ov > maxPairOverlapMm2) {
              maxPairOverlapMm2 = ov;
              worstPair = '${a.id} vs ${b.id}';
            }
          }
        }

        // Exact miter-junction gap invariant: at EVERY lattice vertex where >= 2
        // seams meet, uncovered area inside the 3mm strut strips (r = 3.6mm) must
        // stay <= 0.50 mm² (only the designed 0.025-0.05mm CAD clearance — ZERO
        // 1.5mm² slivers, 6.7mm² split bends, or 10.6mm² collinear diamond gaps!).
        final vertexEdges = <String, ({Offset pos, List<int> eIdxs, Set<int> sIdxs})>{};
        for (final eIdx in coveredJoints) {
          final e = edges[eIdx];
          final sIdx = coverBy[eIdx]!;
          for (final p in [e.a, e.b]) {
            final vk = pk(p);
            final entry = vertexEdges.putIfAbsent(
              vk,
              () => (pos: p, eIdxs: <int>[], sIdxs: <int>{}),
            );
            entry.eIdxs.add(eIdx);
            entry.sIdxs.add(sIdx);
          }
        }
        var maxJunctionGapMm2 = 0.0;
        String worstVertex = '';
        const jRadius = 3.6;
        const jStep = 0.15;
        final jHalf = config.gridThicknessMm * 0.5;
        final jSteps = (jRadius / jStep).floor();
        for (final entry in vertexEdges.values) {
          if (entry.sIdxs.length < 2) continue;
          final v = entry.pos;
          final dirs = <Offset>[];
          for (final eIdx in entry.eIdxs) {
            final e = edges[eIdx];
            final o = pk(e.a) == pk(v) ? e.b : e.a;
            final d = o - v;
            dirs.add(d / d.distance);
          }
          var open = 0.0;
          for (var ix = -jSteps; ix <= jSteps; ix++) {
            final x = ix * jStep;
            for (var iy = -jSteps; iy <= jSteps; iy++) {
              final y = iy * jStep;
              if (x * x + y * y > jRadius * jRadius) continue;
              final inStrip = dirs.any(
                (d) => x * d.dx + y * d.dy >= 0.0 && (y * d.dx - x * d.dy).abs() <= jHalf,
              );
              if (!inStrip) continue;
              final q = Offset(v.dx + x, v.dy + y);
              final covered = entry.sIdxs.any(
                (si) => pointInTris(placed[si].assembledTriPtsMm, q),
              );
              if (!covered) open += jStep * jStep;
            }
          }
          if (open > maxJunctionGapMm2) {
            maxJunctionGapMm2 = open;
            worstVertex = '(${v.dx.toStringAsFixed(1)}, ${v.dy.toStringAsFixed(1)})';
          }
        }

        expect(maxJunctionGapMm2, lessThanOrEqualTo(0.50),
            reason:
                '$label must have ZERO visible miter-junction gaps (worst vertex $worstVertex = ${maxJunctionGapMm2.toStringAsFixed(2)} mm² > 0.50 mm²)');
        expect(offCenterHits, equals(0),
            reason: '$label must align every seam strut dead-center (< 0.05mm) on the Kumiko lattice');
        expect(maxPairOverlapMm2, lessThanOrEqualTo(1e-4),
            reason:
                '$label must have ZERO pairwise 2D solid overlap (worst: $worstPair = ${maxPairOverlapMm2.toStringAsFixed(4)} mm²)');
        expect(nonJointHits, equals(0),
            reason: '$label must have ZERO seam bars on non-joint struts');
        expect(overlapHits, equals(0),
            reason: '$label must have ZERO overlapping seam covers');
        final ratio = coveredJoints.length / jointSet.length;
        expect(
          ratio,
          greaterThanOrEqualTo(minCoverageRatio),
          reason:
              '$label covered ${coveredJoints.length}/${jointSet.length} (${(ratio * 100).toStringAsFixed(1)}%) < ${(minCoverageRatio * 100).toStringAsFixed(1)}%',
        );
      }

      // All 5 Small 180mm bed configs achieve 100.0% cover, 0.0 mm² overlap & <= 0.50 mm² junction gap!
      verifySeamInvariants(
        config: const PanelConfig(
            widthTriangles: 5,
            heightTriangles: 4,
            bedPreset: PrinterBedPreset.small180),
        frameBytes: bytes180,
        label: 'Small_5x4',
        minCoverageRatio: 1.0 - 1e-6,
      );
      verifySeamInvariants(
        config: const PanelConfig(
            widthTriangles: 5,
            heightTriangles: 5,
            bedPreset: PrinterBedPreset.small180),
        frameBytes: bytes180,
        label: 'Small_5x5',
        minCoverageRatio: 1.0 - 1e-6,
      );
      verifySeamInvariants(
        config: const PanelConfig(
            widthTriangles: 6,
            heightTriangles: 6,
            bedPreset: PrinterBedPreset.small180),
        frameBytes: bytes180,
        label: 'Small_6x6',
        minCoverageRatio: 1.0 - 1e-6,
      );
      verifySeamInvariants(
        config: const PanelConfig(
            widthTriangles: 7,
            heightTriangles: 7,
            bedPreset: PrinterBedPreset.small180),
        frameBytes: bytes180,
        label: 'Small_7x7',
        minCoverageRatio: 1.0 - 1e-6,
      );
      verifySeamInvariants(
        config: const PanelConfig(
            widthTriangles: 8,
            heightTriangles: 8,
            bedPreset: PrinterBedPreset.small180),
        frameBytes: bytes180,
        label: 'Small_8x8',
        minCoverageRatio: 1.0 - 1e-6,
      );

      // All 3 Medium 250mm bed configs achieve exact 100.0% cover with 0.0 mm² overlap!
      for (final (w, h) in const [(8, 8), (12, 14), (16, 14)]) {
        verifySeamInvariants(
          config: PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.medium250,
          ),
          frameBytes: bytes250,
          label: 'Medium_${w}x$h',
          minCoverageRatio: 1.0 - 1e-6,
        );
      }
    },
  );

  test(
    'Inner subpanels mate tightly on exact Kumiko lattice datums with 0 gap across Small & Medium panels',
    () {
      void verifyInnerTightFit({
        required PanelConfig config,
        required Uint8List frameBytes,
        required String label,
      }) {
        final grid = KumikoGrid.fromConfig(config);
        final colW = grid.colWidthMm;
        final cells = <String, TriangleCellDesign>{
          for (final c in grid.cells)
            c.key: const TriangleCellDesign(
              patternId: 'asanoha',
              color: Color(0xFFD3B7A7),
            ),
        };
        final project = KumikoProject(
          id: 'tight_$label',
          name: 'Tight $label',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          config: config,
          cells: cells,
        );
        final calc = PanelCalculator.calculate(config, cells);
        final res = MakerWorldAutomator.compile(
          project: project,
          frameTemplateBytes: frameBytes,
          insertsTemplateBytes: bytesInserts,
          encodeZip: false,
        );
        final plan = AssemblyBlowoutBuilder.build(
          project: project,
          grid: grid,
          calc: calc,
          exportResult: res,
        );

        final inners = plan.piecesForLayer(AssemblyLayerFilter.inner);
        expect(inners, isNotEmpty, reason: label);

        // 1. Every inner subpanel's left edge must sit within 0.05mm of an
        //    exact integer multiple of colW (never shifted ±1.5mm!).
        for (final p in inners) {
          final colFloat = p.assembledBoundsMm.left / colW;
          final colErr = (colFloat - colFloat.round()).abs() * colW;
          expect(
            colErr,
            lessThan(0.05),
            reason:
                '$label ${p.id} (${p.shortLabel}) left=${p.assembledBoundsMm.left.toStringAsFixed(3)} off lattice colW by ${colErr.toStringAsFixed(3)}mm',
          );
        }

        // 2. Every shared diagonal Kumiko lattice edge between two adjacent
        //    inner subpanels must be covered tightly (< 0.4mm!) by BOTH pieces!
        final edges = <({Offset p25, Offset p50, Offset p75})>[];
        final seen = <String>{};
        String pk(Offset p) => '${(p.dx * 10).round()},${(p.dy * 10).round()}';
        for (final c in grid.cells) {
          final v = c.outlineVertices;
          for (final (u, w) in [(v[0], v[1]), (v[1], v[2]), (v[2], v[0])]) {
            if ((u.dx - w.dx).abs() < 10.0 || (u.dy - w.dy).abs() < 5.0) continue;
            final ku = pk(u), kw = pk(w);
            final k = ku.compareTo(kw) <= 0 ? '$ku|$kw' : '$kw|$ku';
            if (!seen.add(k)) continue;
            edges.add((
              p25: Offset.lerp(u, w, 0.25)!,
              p50: Offset.lerp(u, w, 0.50)!,
              p75: Offset.lerp(u, w, 0.75)!,
            ));
          }
        }

        bool coversTight(Path path, Offset pt, double tol) {
          if (path.contains(pt)) return true;
          return path.contains(Offset(pt.dx + tol, pt.dy)) ||
              path.contains(Offset(pt.dx - tol, pt.dy)) ||
              path.contains(Offset(pt.dx, pt.dy + tol)) ||
              path.contains(Offset(pt.dx, pt.dy - tol));
        }

        var tightInnerJoints = 0;
        var looseInnerJoints = 0;
        for (final e in edges) {
          var tightOwners = 0;
          var looseOwners = 0;
          for (final p in inners) {
            if (!p.assembledBoundsMm.inflate(3.0).contains(e.p50)) continue;
            if (coversTight(p.meshPathMm, e.p50, 0.35) &&
                coversTight(p.meshPathMm, e.p25, 0.35) &&
                coversTight(p.meshPathMm, e.p75, 0.35)) {
              tightOwners++;
            }
            if (coversTight(p.meshPathMm, e.p50, 2.4) &&
                coversTight(p.meshPathMm, e.p25, 2.4) &&
                coversTight(p.meshPathMm, e.p75, 2.4)) {
              looseOwners++;
            }
          }
          if (tightOwners >= 2) tightInnerJoints++;
          if (looseOwners >= 2) looseInnerJoints++;
        }

        expect(tightInnerJoints, greaterThan(0),
            reason: '$label must have tightly mated inner subpanel joints');
        expect(tightInnerJoints, equals(looseInnerJoints),
            reason:
                '$label every adjacent inner joint must mate tightly (<0.35mm): tight=$tightInnerJoints vs loose=$looseInnerJoints');
      }

      for (final (w, h) in const [(5, 4), (5, 5), (6, 6), (7, 7), (8, 8)]) {
        verifyInnerTightFit(
          config: PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.small180,
          ),
          frameBytes: bytes180,
          label: 'Small_${w}x$h',
        );
      }
      for (final (w, h) in const [(8, 8), (12, 14), (16, 14)]) {
        verifyInnerTightFit(
          config: PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.medium250,
          ),
          frameBytes: bytes250,
          label: 'Medium_${w}x$h',
        );
      }
    },
  );

  test(
    'Rear BB perimeter rails close end-to-end with 0 overlap, and hangers/cleats/templates are upright & non-overlapping across Small & Medium panels',
    () {
      void verifyRearInvariants({
        required PanelConfig config,
        required Uint8List frameBytes,
        required String label,
      }) {
        final grid = KumikoGrid.fromConfig(config);
        final cells = <String, TriangleCellDesign>{
          for (final c in grid.cells)
            c.key: const TriangleCellDesign(
              patternId: 'asanoha',
              color: Color(0xFFD3B7A7),
            ),
        };
        final project = KumikoProject(
          id: 'rear_$label',
          name: 'Rear $label',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          config: config,
          cells: cells,
        );
        final calc = PanelCalculator.calculate(config, cells);
        final res = MakerWorldAutomator.compile(
          project: project,
          frameTemplateBytes: frameBytes,
          insertsTemplateBytes: bytesInserts,
          encodeZip: false,
        );
        final plan = AssemblyBlowoutBuilder.build(
          project: project,
          grid: grid,
          calc: calc,
          exportResult: res,
        );

        final rear = plan.piecesForLayer(AssemblyLayerFilter.rearMount);
        final bbs = rear.where((p) => p.role == BlowoutPartRole.borderBg).toList();
        final hangers = rear.where((p) => p.role == BlowoutPartRole.wallHanger).toList();
        final cleats = rear.where((p) => p.role == BlowoutPartRole.wallCleat).toList();
        final templates = rear.where((p) => p.role == BlowoutPartRole.drillTemplate).toList();

        expect(hangers.length, equals(2), reason: '$label should have 2 hangers');
        expect(cleats.length, equals(2), reason: '$label should have 2 cleats');
        expect(templates.length, equals(2), reason: '$label should have 2 templates');

        // 1. Rear BB rails close all 4 runs with 3mm profile and 0 gap / 0 overlap
        final rearLeft = -config.gridThicknessMm * 1.5;
        final rearRight = grid.innerWidthMm + config.gridThicknessMm * 1.5;
        final frameTop = -config.gridThicknessMm;
        final frameBottom = grid.innerHeightMm + config.gridThicknessMm;

        void checkRun(String name, List<(double, double)> segs, double start, double end) {
          expect(segs, isNotEmpty, reason: '$label $name rear BB empty');
          final sorted = List<(double, double)>.from(segs)
            ..sort((a, b) => a.$1.compareTo(b.$1));
          expect((sorted.first.$1 - start).abs(), lessThan(0.5),
              reason: '$label $name start mismatch ${sorted.first.$1} vs $start');
          for (var i = 0; i + 1 < sorted.length; i++) {
            expect((sorted[i + 1].$1 - sorted[i].$2).abs(), lessThan(0.5),
                reason: '$label $name seg $i..${i + 1} gap/overlap');
          }
          expect((sorted.last.$2 - end).abs(), lessThan(0.5),
              reason: '$label $name end mismatch ${sorted.last.$2} vs $end');
        }

        for (final bb in bbs) {
          final r = bb.assembledBoundsMm;
          final isHoriz = bb.side == BlowoutSide.top || bb.side == BlowoutSide.bottom;
          final thick = isHoriz ? r.height : r.width;
          expect(thick, inInclusiveRange(2.5, 3.5),
              reason: '$label rear BB must stand on edge (~3mm thick), got $thick');
        }

        checkRun(
          'Top BB',
          bbs.where((p) => p.side == BlowoutSide.top).map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right)).toList(),
          rearLeft,
          rearRight,
        );
        checkRun(
          'Bottom BB',
          bbs.where((p) => p.side == BlowoutSide.bottom).map((p) => (p.assembledBoundsMm.left, p.assembledBoundsMm.right)).toList(),
          rearLeft,
          rearRight,
        );
        checkRun(
          'Left BB',
          bbs.where((p) => p.side == BlowoutSide.left).map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom)).toList(),
          frameTop,
          frameBottom,
        );
        checkRun(
          'Right BB',
          bbs.where((p) => p.side == BlowoutSide.right).map((p) => (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom)).toList(),
          frameTop,
          frameBottom,
        );

        // 2. Hangers, cleats, templates must ALL be upright (height > width) and non-overlapping!
        final allHardware = [...hangers, ...cleats, ...templates];
        for (final hw in allHardware) {
          final r = hw.assembledBoundsMm;
          expect(r.height, greaterThan(r.width * 2.0),
              reason: '$label ${hw.shortLabel} must be upright, got ${r.width}x${r.height}');
        }
        for (var i = 0; i < allHardware.length; i++) {
          for (var j = i + 1; j < allHardware.length; j++) {
            final a = allHardware[i].assembledBoundsMm;
            final b = allHardware[j].assembledBoundsMm;
            expect(a.overlaps(b), isFalse,
                reason: '$label ${allHardware[i].shortLabel} overlaps ${allHardware[j].shortLabel}');
          }
        }
      }

      for (final (w, h) in const [(5, 4), (5, 5), (6, 6), (7, 7), (8, 8)]) {
        verifyRearInvariants(
          config: PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.small180,
          ),
          frameBytes: bytes180,
          label: 'Small_${w}x$h',
        );
      }
      for (final (w, h) in const [(8, 8), (12, 14), (16, 14)]) {
        verifyRearInvariants(
          config: PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.medium250,
          ),
          frameBytes: bytes250,
          label: 'Medium_${w}x$h',
        );
      }
    },
  );
}
