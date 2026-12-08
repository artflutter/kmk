import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/integrated_triangle_backing.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

import 'integrated_triangle_backing_test.dart'
    show edgeDefects, signedVolume, projectFor;

void main() {
  test('every physical ridge maps to exactly one painted cell; added colour volumes are closed', () {
    for (final (bed, w, h, file) in [
      (PrinterBedPreset.small180, 6, 6, '180by180_v1'),
      (PrinterBedPreset.small180, 8, 9, '180by180_v1'),
      (PrinterBedPreset.medium250, 8, 8, '250by250_v1'),
      (PrinterBedPreset.medium250, 12, 12, '250by250_v1'),
      (PrinterBedPreset.medium250, 11, 5, '250by250_v1'),
    ]) {
      final cfg = PanelConfig(
        widthTriangles: w,
        heightTriangles: h,
        bedPreset: bed,
      );
      final project = projectFor(cfg), grid = KumikoGrid.fromConfig(cfg);
      final base = MakerWorldAutomator.compile(
        project: project,
        frameTemplateBytes: File('assets/makerworld/$file.3mf')
            .readAsBytesSync(),
        insertsTemplateBytes: File('assets/makerworld/Inserts.3mf')
            .readAsBytesSync(),
        options: const ThreeMfExportOptions(
          includeBackgroundTriangles: false,
          includePatternInserts: false,
        ),
        encodeZip: false,
      );
      final expanded = ThreeMfExportResult(
        bytes: base.bytes,
        meshes: base.meshes,
        plates: [
          for (var i = 0; i < base.plates.length; i++)
            base.plates[i].copyWith(plateId: i + 1, copyIndex: 1),
        ],
        filamentHexes: base.filamentHexes,
        totalObjectInstances: base.totalObjectInstances,
        uniqueMeshCount: base.uniqueMeshCount,
        bedSizeMm: base.bedSizeMm,
      );
      final plan = AssemblyBlowoutBuilder.build(
        project: project,
        grid: grid,
        calc: PanelCalculator.calculate(cfg, {}),
        exportResult: expanded,
      );
      final seen = <String>{};
      final owners = <String, String>{};
      for (final piece in plan.pieces) {
        final mesh = plan.meshes[piece.meshKey]!;
        final slice = mesh.componentSlices
            .where((s) => s.componentIndex == piece.componentIndex)
            .firstOrNull;
        final component = Mesh3D(
          name: mesh.name,
          vertices: mesh.vertices,
          triangles: slice == null
              ? mesh.triangles
              : mesh.triangles.sublist(
                  slice.triStart,
                  slice.triStart + slice.triCount,
                ),
          widthMm: slice?.widthMm ?? mesh.widthMm,
          depthMm: slice?.depthMm ?? mesh.depthMm,
          heightMm: slice?.heightMm ?? mesh.heightMm,
        );
        final result = integrateTriangleBackings(
          component,
          backgroundThicknessMm: .8,
          includeMaterials: true,
        );
        for (final backing in result.backings) {
          final point = AssemblyBlowoutBuilder.meshPointInPanel(
            mesh,
            piece,
            backing.center,
          );
          final cell = grid.hitTest(point);
          expect(cell, isNotNull, reason: '$w x $h ${piece.title} $point');
          expect(cell!.isHalf, backing.isHalf, reason: cell.key);
          expect(
            seen.add(cell.key),
            isTrue,
            reason:
                'duplicate ${cell.key} at ${piece.title} '
                '${piece.meshKey} ${piece.assembledBoundsMm} rot=${piece.displayRotDeg} '
                'point=$point previous=${owners[cell.key]}',
          );
          owners[cell.key] =
              '${piece.title} ${piece.meshKey} ${piece.assembledBoundsMm} '
              'rot=${piece.displayRotDeg} point=$point';
          expect(edgeDefects(backing.addedMaterial), (0, 0));
          final expected = backing.isHalf
              ? 353.943 * .4 + 80.668 * .8
              : 765.019 * .4 + 104.202 * .8;
          expect(signedVolume(backing.addedMaterial), closeTo(expected, .005));
        }
      }
      expect(seen, grid.cells.map((c) => c.key).toSet(), reason: '$w x $h');
    }
  });
}
