import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:kmk/data/makerworld_templates.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/staggered_borders.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

import 'makerworld_automator_test.dart' show verifyBambuStudio3mf;

String shapeKey(Mesh3D mesh, int? component) {
  final slice = mesh.componentSlices
      .where((s) => s.componentIndex == component)
      .firstOrNull;
  final triangles = slice == null
      ? mesh.triangles
      : mesh.triangles.sublist(slice.triStart, slice.triStart + slice.triCount);
  final used = {
    for (final t in triangles) ...[t.v1, t.v2, t.v3],
  };
  final x = used.map((i) => mesh.vertices[i].x).reduce(math.min);
  final y = used.map((i) => mesh.vertices[i].y).reduce(math.min);
  final z = used.map((i) => mesh.vertices[i].z).reduce(math.min);
  String point(int i) {
    final p = mesh.vertices[i];
    return '${((p.x - x) * 1000).round()},${((p.y - y) * 1000).round()},${((p.z - z) * 1000).round()}';
  }

  final faces = [
    for (final t in triangles)
      ([point(t.v1), point(t.v2), point(t.v3)]..sort()).join(';'),
  ]..sort();
  return faces.join('|');
}

List<String> physicalShapes(ThreeMfExportResult result) => [
  for (final plate in result.plates)
    for (final item in plate.items)
      if (result.meshes[item.meshKey]!.componentSlices.length > 1)
        for (final slice in result.meshes[item.meshKey]!.componentSlices)
          shapeKey(result.meshes[item.meshKey]!, slice.componentIndex)
      else
        shapeKey(result.meshes[item.meshKey]!, null),
]..sort();

void main() {
  test(
    'outer-border inclusion is independent, with legacy defaults preserved',
    () {
      expect(
        const ThreeMfExportOptions(includeBordersAndSeams: false)
            .includeOuterBorders,
        isFalse,
      );
      expect(
        const ThreeMfExportOptions(
          includeBordersAndSeams: false,
          includeOuterBorders: true,
        ).includeOuterBorders,
        isTrue,
      );
      expect(
        const ThreeMfExportOptions(
          includeBordersAndSeams: true,
          includeOuterBorders: false,
        ).includeOuterBorders,
        isFalse,
      );
      expect(PanelConfig.fromJson({}).staggerBorderJoints, isTrue);
      final cfg = const PanelConfig().copyWith(staggerBorderJoints: false);
      expect(PanelConfig.fromJson(cfg.toJson()).staggerBorderJoints, isFalse);
    },
  );

  test('border-only and border-excluded exports select exact physical parts in both modes', () async {
    final small = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    final medium = File('assets/makerworld/250by250_v1.3mf').readAsBytesSync();
    final inserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
    for (final (bed, w, h) in [
      (PrinterBedPreset.small180, 6, 6),
      (PrinterBedPreset.small180, 7, 8), // Mixed six-component Plate 11 bundle.
      (PrinterBedPreset.medium250, 8, 8),
      (PrinterBedPreset.medium250, 11, 5),
    ]) {
      for (final stagger in [false, true]) {
        final cfg = PanelConfig(
          widthTriangles: w,
          heightTriangles: h,
          bedPreset: bed,
          staggerBorderJoints: stagger,
        );
        final project = KumikoProject(
          id: 'border-selection',
          name: 'Border selection',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          config: cfg,
        );
        final bytes = bed == PrinterBedPreset.small180 ? small : medium;
        ThreeMfExportResult compile(ThreeMfExportOptions options) =>
            MakerWorldAutomator.compile(
              project: project,
              frameTemplateBytes: bytes,
              insertsTemplateBytes: inserts,
              options: options,
              encodeZip: false,
            );
        final full = compile(
          ThreeMfExportOptions(
            includeBackgroundTriangles: false,
            includePatternInserts: false,
            staggerBorderJoints: stagger,
          ),
        );
        final plan = AssemblyBlowoutBuilder.build(
          project: project,
          grid: KumikoGrid.fromConfig(cfg),
          calc: PanelCalculator.calculate(cfg, {}),
          exportResult: full,
        );
        final expected = [
          for (final p in plan.pieces.where((p) => isOuterBorderRole(p.role)))
            shapeKey(full.meshes[p.meshKey]!, p.componentIndex),
        ]..sort();
        final options = ThreeMfExportOptions(
          includeFrameSubpanels: false,
          includeBordersAndSeams: false,
          includeOuterBorders: true,
          includeLedRails: false,
          includeWallHangers: false,
          includeBackgroundTriangles: false,
          includePatternInserts: false,
          staggerBorderJoints: stagger,
        );
        final only = await MakerWorldAutomator.compileAsync(
          project: project,
          frameTemplateBytes: bytes,
          insertsTemplateBytes: inserts,
          options: options,
        );
        expect(
          physicalShapes(only),
          expected,
          reason: '${bed.name} $w x $h stagger=$stagger',
        );
        expect(only.integratedBackgroundCount, 0);
        expect(
          only.plates.every((p) => p.category == 'Frame Components'),
          isTrue,
        );
        expect(
          only.plates
              .expand((p) => p.items)
              .every(
                (i) =>
                    (only.meshes[i.meshKey]!.borderPlacement != null) ==
                    stagger,
              ),
          isTrue,
        );
        final excluded = compile(
          ThreeMfExportOptions(
            includeOuterBorders: false,
            includeBackgroundTriangles: false,
            includePatternInserts: false,
            staggerBorderJoints: stagger,
          ),
        );
        final remaining = physicalShapes(full);
        for (final key in expected) {
          expect(remaining.remove(key), isTrue);
        }
        expect(physicalShapes(excluded), remaining);
        verifyBambuStudio3mf(
          bytes: only.bytes,
          expectedBedMm: only.bedSizeMm,
          expectedMinPlates: 1,
          forbiddenDiscIds: MakerWorldProfileSpec.forConfig(cfg)
              .discPlaceholderIds,
          caseName: 'borders-only-$w-$h-$stagger',
        );
        final zip = ZipDecoder().decodeBytes(only.bytes);
        final root = XmlDocument.parse(
          utf8.decode(zip.findFile('3D/3dmodel.model')!.content as List<int>),
        );
        if (!stagger) {
          expect(
            root.findAllElements('component').length,
            expected.length,
            reason: 'Mixed source assemblies must not retain frame or seam components',
          );
        }
        if (w == 7 && h == 8) {
          File('/tmp/kmk_borders_only_${stagger ? 'staggered' : 'stock'}.3mf')
              .writeAsBytesSync(only.bytes);
        }
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
