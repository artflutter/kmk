import 'dart:io';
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

  test('Small Plate 11 (6-component root 27) splits cleanly into Outer Frame (4) + Seam Covers (2)', () {
    const cfg = PanelConfig(
      widthTriangles: 7,
      heightTriangles: 7,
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
    expect(
      p11Pieces.map((p) => p.componentIndex).toSet(),
      equals({0, 1, 2, 3, 4, 5}),
    );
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

      // Structural frame mating datum checks (1.6915mm corner miter overhang)
      const frameOverhang = 1.6915;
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
}
