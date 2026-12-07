import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/panel_calculator.dart';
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
}
