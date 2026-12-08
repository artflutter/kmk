import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/data/makerworld_templates.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

import 'makerworld_automator_test.dart' show verifyBambuStudio3mf;

const backed = ThreeMfExportOptions(integrateBackgroundTriangles: true,
    backgroundIntegrationMode: BackgroundIntegrationMode.preserveColors);

KumikoProject projectFor(PanelConfig config) => KumikoProject(
  id: 'backing-test',
  name: 'Integrated backing trial',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  config: config,
);

double signedVolume(Mesh3D mesh) => mesh.triangles.fold(0, (sum, t) {
  final a = mesh.vertices[t.v1],
      b = mesh.vertices[t.v2],
      c = mesh.vertices[t.v3];
  return sum +
      (a.x * (b.y * c.z - b.z * c.y) +
              a.y * (b.z * c.x - b.x * c.z) +
              a.z * (b.x * c.y - b.y * c.x)) /
          6;
});

double upwardAreaAt(Mesh3D mesh, double z) => mesh.triangles.fold(0, (sum, t) {
  final a = mesh.vertices[t.v1],
      b = mesh.vertices[t.v2],
      c = mesh.vertices[t.v3];
  if ([a, b, c].any((v) => (v.z - z).abs() > 0.0001)) return sum;
  return sum +
      math.max(0, ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2);
});

// Every exported edge must have exactly two faces with opposite winding.
(int, int) edgeDefects(Mesh3D mesh) {
  final uses = <(int, int), int>{};
  final directions = <(int, int), int>{};
  for (final t in mesh.triangles) {
    for (final (a, b) in [(t.v1, t.v2), (t.v2, t.v3), (t.v3, t.v1)]) {
      final edge = a < b ? (a, b) : (b, a);
      uses[edge] = (uses[edge] ?? 0) + 1;
      directions[edge] = (directions[edge] ?? 0) + (a < b ? 1 : -1);
    }
  }
  return (
    uses.values.where((n) => n != 2).length,
    directions.values.where((n) => n != 0).length,
  );
}

int degenerateCount(Mesh3D mesh) => mesh.triangles.where((t) {
  final a = mesh.vertices[t.v1],
      b = mesh.vertices[t.v2],
      c = mesh.vertices[t.v3];
  final ux = b.x - a.x, uy = b.y - a.y, uz = b.z - a.z;
  final vx = c.x - a.x, vy = c.y - a.y, vz = c.z - a.z;
  return math.pow(uy * vz - uz * vy, 2) +
          math.pow(uz * vx - ux * vz, 2) +
          math.pow(ux * vy - uy * vx, 2) <
      1e-14;
}).length;

void main() {
  late Uint8List small, medium, inserts;
  setUpAll(() {
    small = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    medium = File('assets/makerworld/250by250_v1.3mf').readAsBytesSync();
    inserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
  });

  test('full and half backing is solid, seated, reversible, and serialized on both profiles', () async {
    for (final (bed, width, height, bytes, spec) in [
      (PrinterBedPreset.small180, 5, 5, small, MakerWorldProfileSpec.small180),
      (PrinterBedPreset.small180, 6, 6, small, MakerWorldProfileSpec.small180),
      (PrinterBedPreset.small180, 8, 9, small, MakerWorldProfileSpec.small180),
      (
        PrinterBedPreset.medium250,
        8,
        8,
        medium,
        MakerWorldProfileSpec.medium250,
      ),
      (
        PrinterBedPreset.medium250,
        12,
        12,
        medium,
        MakerWorldProfileSpec.medium250,
      ),
      (
        PrinterBedPreset.medium250,
        8,
        5,
        medium,
        MakerWorldProfileSpec.medium250,
      ),
    ]) {
      final config = PanelConfig(
        widthTriangles: width,
        heightTriangles: height,
        bedPreset: bed,
        integrateBackgroundTriangles: true,
      );
      final project = projectFor(config);
      final original = MakerWorldAutomator.compile(
        project: project,
        frameTemplateBytes: bytes,
        insertsTemplateBytes: inserts,
        encodeZip: false,
      );
      final result = await MakerWorldAutomator.compileAsync(
        project: project,
        frameTemplateBytes: bytes,
        insertsTemplateBytes: inserts,
        options: backed,
      );
      expect(
        result.integratedBackgroundCount,
        config.fullTriangleCount + config.halfTriangleCount,
      );
      expect(
        result.plates.where((p) => p.category == 'Background Inserts'),
        isEmpty,
      );
      var volumeAdded = 0.0, membraneArea = 0.0, seatArea = 0.0;
      for (final plate in result.plates) {
        for (final item in plate.items) {
          final mesh = result.meshes[item.meshKey]!;
          if (!mesh.name.contains('Integrated BG')) continue;
          final beforeItem = original.plates.expand((p) => p.items).firstWhere((i) =>
              i.sourceObjectId == item.sourceObjectId && original.meshes[i.meshKey]!.borderPlacement == null);
          final before = original.meshes[beforeItem.meshKey]!;
          expect(edgeDefects(mesh), (0, 0), reason: mesh.name);
          expect(mesh.widthMm, closeTo(before.widthMm, 0.00001));
          expect(mesh.depthMm, closeTo(before.depthMm, 0.00001));
          expect(mesh.heightMm, closeTo(before.heightMm, 0.00001));
          volumeAdded += signedVolume(mesh) - signedVolume(before);
          membraneArea += upwardAreaAt(mesh, 0.4) - upwardAreaAt(before, 0.4);
          seatArea +=
              upwardAreaAt(mesh, 0.4 + config.bgInsertThicknessMm) -
              upwardAreaAt(before, 0.4 + config.bgInsertThicknessMm);
          expect(
            degenerateCount(mesh),
            lessThanOrEqualTo(degenerateCount(before)),
            reason: 'new degenerate facet in ${mesh.name}',
          );
        }
      }
      final expectedMembrane =
          config.fullTriangleCount * 765.019 +
          config.halfTriangleCount * 353.943;
      final expectedSeat =
          config.fullTriangleCount * 104.202 +
          config.halfTriangleCount * 80.668;
      // Coordinates in the source CAD meshes and the analytical dimensions
      // above are rounded. Bound their accumulated area/volume error per cell.
      final geometryTolerance =
          0.005 * (config.fullTriangleCount + config.halfTriangleCount);
      expect(
        membraneArea,
        closeTo(expectedMembrane - expectedSeat, geometryTolerance),
      );
      expect(seatArea, closeTo(expectedSeat, geometryTolerance));
      expect(
        volumeAdded,
        closeTo(
          expectedMembrane * 0.4 + expectedSeat * config.bgInsertThicknessMm,
          geometryTolerance,
        ),
      );
      verifyBambuStudio3mf(
        bytes: result.bytes,
        expectedBedMm: spec.physicalBedSizeMm,
        expectedMinPlates: 1,
        forbiddenDiscIds: spec.discPlaceholderIds,
        caseName: 'integrated_${width}x$height',
      );
      final restored = MakerWorldAutomator.compile(
        project: project,
        frameTemplateBytes: bytes,
        insertsTemplateBytes: inserts,
        encodeZip: false,
      );
      expect(restored.integratedBackgroundCount, 0);
      for (final entry in original.meshes.entries) {
        final after = restored.meshes[entry.key]!;
        expect(
          after.vertices.map((v) => (v.x, v.y, v.z)),
          entry.value.vertices.map((v) => (v.x, v.y, v.z)),
        );
        expect(
          after.triangles.map((t) => (t.v1, t.v2, t.v3)),
          entry.value.triangles.map((t) => (t.v1, t.v2, t.v3)),
        );
      }
      final plan = AssemblyBlowoutBuilder.build(
        project: project,
        grid: KumikoGrid.fromConfig(config),
        calc: PanelCalculator.calculate(config, {}),
        exportResult: result,
      );
      expect(plan.bgLocationsByColorHex, isEmpty);
      expect(plan.countForLayer(AssemblyLayer.inner), greaterThan(0));
      expect(plan.countForLayer(AssemblyLayer.outerFrame), greaterThan(0));
      for (final p in plan.pieces) {
        expect(
          plan.plateById[p.plateId]!.items[p.itemIndex].meshKey,
          p.meshKey,
        );
      }
      File('/tmp/kmk_integrated_${width}x$height.3mf')
          .writeAsBytesSync(result.bytes);
    }
  });

  test('every official edge variant integrates every triangle, including frame bundles', () {
    for (final (bed, bytes, widths, heights) in [
      (PrinterBedPreset.small180, small, [5, 6], [4, 5, 6]),
      (PrinterBedPreset.medium250, medium, [8, 9, 10, 11], [5, 6, 7, 8]),
    ]) {
      for (final w in widths) {
        for (final h in heights) {
          final config = PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: bed,
          );
          final result = MakerWorldAutomator.compile(
            project: projectFor(config),
            frameTemplateBytes: bytes,
            insertsTemplateBytes: inserts,
            options: backed,
            encodeZip: false,
          );
          expect(
            result.integratedBackgroundCount,
            config.fullTriangleCount + config.halfTriangleCount,
            reason: '${bed.name} ${w}x$h',
          );
          expect(
            result.plates.where((p) => p.category == 'Background Inserts'),
            isEmpty,
          );
          if (h == heights.last) {
            final verticalFrameItems = result.plates
                .expand((p) => p.items)
                .where((i) => i.sourcePlateId == 12);
            expect(verticalFrameItems, isNotEmpty);
            expect(
              verticalFrameItems.every(
                (i) => result.meshes[i.meshKey]!.name.contains('Integrated BG'),
              ),
              isTrue,
            );
          }
        }
      }
    }
  });

  test('unsupported combinations fail rather than dropping backgrounds', () {
    for (final options in [
      const ThreeMfExportOptions(
        integrateBackgroundTriangles: true,
        includeFrameSubpanels: false,
      ),
      const ThreeMfExportOptions(
        integrateBackgroundTriangles: true,
        includeBordersAndSeams: false,
      ),
      const ThreeMfExportOptions(
        integrateBackgroundTriangles: true,
        includeBackgroundTriangles: false,
      ),
    ]) {
      expect(
        () => MakerWorldAutomator.compile(
          project: projectFor(const PanelConfig()),
          frameTemplateBytes: medium,
          insertsTemplateBytes: inserts,
          options: options,
          encodeZip: false,
        ),
        throwsArgumentError,
      );
    }
    for (final config in [
      const PanelConfig(pitchMm: 60),
      const PanelConfig(frameDepthMm: 24),
      const PanelConfig(bgInsertThicknessMm: 0.1),
      const PanelConfig(bgInsertThicknessMm: double.nan),
    ]) {
      expect(
        () => MakerWorldAutomator.compile(
          project: projectFor(config),
          frameTemplateBytes: medium,
          insertsTemplateBytes: inserts,
          options: backed,
          encodeZip: false,
        ),
        throwsArgumentError,
      );
    }
  });

  test(
    'backing preference persists and old projects default to separate pieces',
    () {
      expect(PanelConfig.fromJson({}).integrateBackgroundTriangles, isFalse);
      final config = const PanelConfig().copyWith(
        integrateBackgroundTriangles: true,
      );
      expect(
        PanelConfig.fromJson(config.toJson()).integrateBackgroundTriangles,
        isTrue,
      );
      for (final mode in BackgroundIntegrationMode.values) {
        expect(PanelConfig.fromJson(config.copyWith(backgroundIntegrationMode: mode).toJson())
            .backgroundIntegrationMode, mode);
      }
    },
  );
}
