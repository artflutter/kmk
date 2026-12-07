import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/data/kumiko_patterns.dart';
import 'package:kmk/data/makerworld_templates.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/plate_packer.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:xml/xml.dart';

/// Validates every Bambu Studio invariant on a compiled `.3mf` archive.
void verifyBambuStudio3mf({
  required Uint8List bytes,
  required double expectedBedMm,
  required int expectedMinPlates,
  required Set<int> forbiddenDiscIds,
  required String caseName,
}) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final files = <String, ArchiveFile>{
    for (final f in archive.files)
      if (f.isFile) f.name: f,
  };

  expect(files.containsKey('3D/3dmodel.model'), isTrue, reason: caseName);
  expect(files.containsKey('3D/_rels/3dmodel.model.rels'), isTrue, reason: caseName);
  expect(files.containsKey('Metadata/model_settings.config'), isTrue, reason: caseName);
  expect(files.containsKey('Metadata/project_settings.config'), isTrue, reason: caseName);

  // 1) No stale thumbnails or slice_info.config
  for (final name in files.keys) {
    expect(name.startsWith('Metadata/plate_'), isFalse, reason: '$caseName stale $name');
    expect(name, isNot('Metadata/slice_info.config'), reason: '$caseName stale slice_info');
  }

  // 2) Every submodel has globally unique <object id> and is listed in rels
  final relsDoc = XmlDocument.parse(
    utf8.decode(files['3D/_rels/3dmodel.model.rels']!.content as List<int>),
  );
  final relTargets = relsDoc.rootElement
      .findElements('Relationship')
      .map((e) => e.getAttribute('Target')!)
      .toSet();

  final subObjectIds = <int>{};
  final subMeshes = <(String, int), List<({double x, double y, double z})>>{};
  for (final entry in files.entries) {
    if (entry.key.startsWith('3D/Objects/') && entry.key.endsWith('.model')) {
      final path = '/${entry.key}';
      expect(relTargets.contains(path), isTrue, reason: '$caseName missing rel for $path');
      final subDoc = XmlDocument.parse(utf8.decode(entry.value.content as List<int>));
      for (final obj in subDoc.findAllElements('object')) {
        final sid = int.parse(obj.getAttribute('id')!);
        expect(
          subObjectIds.add(sid),
          isTrue,
          reason: '$caseName duplicate package-wide sub-mesh id=$sid in $path',
        );
        final verts = [
          for (final v in obj.findAllElements('vertex'))
            (
              x: double.parse(v.getAttribute('x')!),
              y: double.parse(v.getAttribute('y')!),
              z: double.parse(v.getAttribute('z')!),
            ),
        ];
        expect(verts, isNotEmpty, reason: '$caseName empty mesh $path:$sid');
        subMeshes[(path, sid)] = verts;
      }
    }
  }

  // 3) Root model references resolve cleanly & all build items are printable="1"
  final modelDoc = XmlDocument.parse(
    utf8.decode(files['3D/3dmodel.model']!.content as List<int>),
  );
  final rootComps = <int, List<({String path, int sid, List<double> tr})>>{};
  for (final obj in modelDoc.rootElement.findElements('resources').first.findElements('object')) {
    final rid = int.parse(obj.getAttribute('id')!);
    final list = <({String path, int sid, List<double> tr})>[];
    for (final c in obj.findElements('components').first.findElements('component')) {
      final p = c.getAttribute(
            'path',
            namespaceUri: 'http://schemas.microsoft.com/3dmanufacturing/production/2015/06',
          ) ??
          c.getAttribute('p:path')!;
      final sid = int.parse(c.getAttribute('objectid')!);
      expect(subMeshes.containsKey((p, sid)), isTrue, reason: '$caseName broken comp $p:$sid');
      final tr = (c.getAttribute('transform') ?? '1 0 0 0 1 0 0 0 1 0 0 0')
          .trim()
          .split(RegExp(r'\s+'))
          .map(double.parse)
          .toList();
      list.add((path: p, sid: sid, tr: tr));
    }
    rootComps[rid] = list;
  }

  final buildItems = <int, List<double>>{};
  for (final it in modelDoc.rootElement.findElements('build').first.findElements('item')) {
    final oid = int.parse(it.getAttribute('objectid')!);
    expect(it.getAttribute('printable'), '1', reason: '$caseName non-printable item $oid');
    expect(rootComps.containsKey(oid), isTrue, reason: '$caseName missing root object $oid');
    buildItems[oid] = it
        .getAttribute('transform')!
        .trim()
        .split(RegExp(r'\s+'))
        .map(double.parse)
        .toList();
  }

  // 4) Plates & model_settings consistency + exact Bambu Studio global grid bounds!
  final msDoc = XmlDocument.parse(
    utf8.decode(files['Metadata/model_settings.config']!.content as List<int>),
  );
  // Bambu Studio rejects `<>:/\|?*"` (and XML escapes) in plate/object/part names!
  final forbiddenBambuChars = RegExp(r'[<>:/\\|?*"]');
  for (final md in msDoc.findAllElements('metadata')) {
    final k = md.getAttribute('key');
    if (k == 'name' || k == 'plater_name') {
      final v = md.getAttribute('value') ?? '';
      expect(
        forbiddenBambuChars.hasMatch(v),
        isFalse,
        reason: '$caseName Bambu Studio forbidden char in $k="$v"',
      );
      expect(
        v.contains('&'),
        isFalse,
        reason: '$caseName unescaped/entity ampersand in $k="$v"',
      );
    }
  }
  final objectNames = <int, String>{};
  for (final obj in msDoc.rootElement.findElements('object')) {
    final oid = int.parse(obj.getAttribute('id')!);
    final nm = obj
            .findElements('metadata')
            .where((m) => m.getAttribute('key') == 'name')
            .firstOrNull
            ?.getAttribute('value') ??
        '';
    expect(nm, isNot('Disc'), reason: '$caseName leftover Disc placeholder oid=$oid!');
    objectNames[oid] = nm;
  }

  final plates = msDoc.rootElement.findElements('plate').toList();
  expect(plates.length, greaterThanOrEqualTo(expectedMinPlates), reason: caseName);
  final gridCols = math.max(1, math.sqrt(plates.length).ceil());
  final stride = expectedBedMm * 1.2;

  List<double> applyMat(List<double> m, double x, double y, double z) => [
        m[0] * x + m[3] * y + m[6] * z + m[9],
        m[1] * x + m[4] * y + m[7] * z + m[10],
        m[2] * x + m[5] * y + m[8] * z + m[11],
      ];

  final referencedInPlates = <int>{};
  for (var i = 0; i < plates.length; i++) {
    final pl = plates[i];
    final pid = int.parse(
      pl
          .findElements('metadata')
          .firstWhere((m) => m.getAttribute('key') == 'plater_id')
          .getAttribute('value')!,
    );
    expect(pid, i + 1, reason: '$caseName non-sequential plater_id');
    final origX = (i % gridCols) * stride;
    final origY = -(i ~/ gridCols) * stride;

    final instances = pl.findElements('model_instance').toList();
    expect(instances, isNotEmpty, reason: '$caseName empty plate $pid');

    for (final mi in instances) {
      final oid = int.parse(
        mi
            .findElements('metadata')
            .firstWhere((m) => m.getAttribute('key') == 'object_id')
            .getAttribute('value')!,
      );
      referencedInPlates.add(oid);
      final itr = buildItems[oid]!;

      var mnX = double.infinity;
      var mxX = double.negativeInfinity;
      var mnY = double.infinity;
      var mxY = double.negativeInfinity;
      for (final c in rootComps[oid]!) {
        for (final v in subMeshes[(c.path, c.sid)]!) {
          final cp = applyMat(c.tr, v.x, v.y, v.z);
          final wp = applyMat(itr, cp[0], cp[1], cp[2]);
          if (wp[0] < mnX) mnX = wp[0];
          if (wp[0] > mxX) mxX = wp[0];
          if (wp[1] < mnY) mnY = wp[1];
          if (wp[1] > mxY) mxY = wp[1];
        }
      }
      // Every vertex must sit inside the plate's bed footprint [origX, origX+bed] × [origY, origY+bed]
      // (allow 2.5mm tolerance for 180.3mm diagonal L-corner on 180mm A1 Mini bed)
      expect(
        mnX,
        greaterThanOrEqualTo(origX - 2.5),
        reason: '$caseName P$pid oid=$oid (${objectNames[oid]}) minX=$mnX < origX=$origX',
      );
      expect(
        mxX,
        lessThanOrEqualTo(origX + expectedBedMm + 2.5),
        reason: '$caseName P$pid oid=$oid (${objectNames[oid]}) maxX=$mxX > ${origX + expectedBedMm}',
      );
      expect(
        mnY,
        greaterThanOrEqualTo(origY - 2.5),
        reason: '$caseName P$pid oid=$oid (${objectNames[oid]}) minY=$mnY < origY=$origY',
      );
      expect(
        mxY,
        lessThanOrEqualTo(origY + expectedBedMm + 2.5),
        reason: '$caseName P$pid oid=$oid (${objectNames[oid]}) maxY=$mxY > ${origY + expectedBedMm}',
      );
    }
  }

  // ZERO off-plate leftover objects!
  expect(
    referencedInPlates.length,
    buildItems.length,
    reason: '$caseName has unreferenced off-plate build items!',
  );

  // 5) Filament array reconciliation in Metadata/project_settings.config
  final ps = jsonDecode(
    utf8.decode(files['Metadata/project_settings.config']!.content as List<int>),
  ) as Map<String, dynamic>;
  final nFil = (ps['filament_colour'] as List).length;
  expect((ps['filament_type'] as List).length, nFil, reason: caseName);
  expect((ps['filament_settings_id'] as List).length, nFil, reason: caseName);
  expect((ps['flush_volumes_matrix'] as List).length, nFil * nFil, reason: caseName);
  final expectedCompatCount = expectedBedMm < 200 ? 9 : 3;
  expect(
    (ps['upward_compatible_machine'] as List).length,
    expectedCompatCount,
    reason: '$caseName must not corrupt upward_compatible_machine',
  );
}

void main() {
  late Uint8List bytes180;
  late Uint8List bytes250;
  late Uint8List bytesInserts;

  setUpAll(() {
    bytes180 = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    bytes250 = File('assets/makerworld/250by250_v1.3mf').readAsBytesSync();
    bytesInserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
  });

  group('Official MakerWorld 21-plate formulas & every (colIdx, rowIdx) compilation', () {
    test('exact manual hero examples (16x14, 12x14, 18x24) match Paper View manual 100%', () {
      final p16x14 = MakerWorldProfileSpec.medium250.planFor(16, 14);
      expect(p16x14.isSupportedByProfile, isTrue);
      expect(p16x14.nCols, 4);
      expect(p16x14.nRows, 4);
      expect(p16x14.colIdx, 3);
      expect(p16x14.rowIdx, 2);
      expect(p16x14.plateQuantities, {
        1: 6, 2: 3, 3: 1, 4: 1, 5: 1, 6: 2, 7: 1, 8: 1, 9: 3, 10: 1,
        11: 2, 12: 4, 13: 4, 14: 9, 15: 6, 16: 2, 17: 2, 18: 2,
        19: 1, 20: 1, 21: 0,
      });

      final p18x24 = MakerWorldProfileSpec.medium250.planFor(18, 24);
      expect(p18x24.nCols, 5);
      expect(p18x24.nRows, 6);
      expect(p18x24.colIdx, 1);
      expect(p18x24.rowIdx, 4);
      expect(p18x24.plateQuantities[11], 2);
      expect(p18x24.plateQuantities[12], 9);
      expect(p18x24.plateQuantities[13], 10);
      expect(p18x24.plateQuantities[20], 1);
      expect(p18x24.plateQuantities[21], 0);
    });

    test('ALL 6 (colIdx, rowIdx) combinations compile cleanly on Small 180x180', () {
      for (final w in [5, 6, 7, 8]) {
        for (final h in [4, 5, 6]) {
          final cfg = PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.small180,
          );
          final project = KumikoProject(
            id: 't180_${w}x$h',
            name: 'Small ${w}x$h',
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            config: cfg,
          );
          final res = MakerWorldAutomator.compile(
            project: project,
            frameTemplateBytes: bytes180,
            insertsTemplateBytes: bytesInserts,
            options: const ThreeMfExportOptions(
              includeBackgroundTriangles: false,
              includePatternInserts: false,
            ),
          );
          verifyBambuStudio3mf(
            bytes: res.bytes,
            expectedBedMm: 180.0,
            expectedMinPlates: 4,
            forbiddenDiscIds: MakerWorldProfileSpec.small180.discPlaceholderIds,
            caseName: '180_${w}x$h',
          );
          if (w == 5 && h == 5) {
            File('/tmp/test_5x5_small.3mf').writeAsBytesSync(res.bytes);
            // ignore: avoid_print
            print('>>> 5x5 Small frame-only: ${res.plates.length} plates (was 14!)');
          }
        }
      }
    });

    test('ALL 16 (colIdx, rowIdx) combinations compile cleanly on Medium 256x256', () {
      for (final w in [8, 9, 10, 11]) {
        for (final h in [5, 6, 7, 8]) {
          final cfg = PanelConfig(
            widthTriangles: w,
            heightTriangles: h,
            bedPreset: PrinterBedPreset.medium250,
          );
          final project = KumikoProject(
            id: 't180_${w}x$h',
            name: 'Small ${w}x$h',
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            config: cfg,
          );
          final res = MakerWorldAutomator.compile(
            project: project,
            frameTemplateBytes: bytes250,
            insertsTemplateBytes: bytesInserts,
            options: const ThreeMfExportOptions(
              includeBackgroundTriangles: false,
              includePatternInserts: false,
            ),
          );
          verifyBambuStudio3mf(
            bytes: res.bytes,
            expectedBedMm: 256.0,
            expectedMinPlates: 4,
            forbiddenDiscIds: MakerWorldProfileSpec.medium250.discPlaceholderIds,
            caseName: '250_${w}x$h',
          );
        }
      }
    });

    test('Full panel + ALL 40 real Inserts.3mf patterns + half-cuts + BG triangles compile & write audit samples', () {
      // 1) Medium 16x14 with multi-color patterns covering #1..#40 + half cells
      const cfgMed = PanelConfig(
        widthTriangles: 16,
        heightTriangles: 14,
        bedPreset: PrinterBedPreset.medium250,
      );
      final gridMed = KumikoGrid.fromConfig(cfgMed);
      final cellsMed = <String, TriangleCellDesign>{};
      final realPats = kKumikoPatterns.where((p) => p.makerWorldNumber > 0).toList();
      final colors = [
        const Color(0xFF8C2D2B),
        const Color(0xFF1E3A5F),
        const Color(0xFFAE835B),
        const Color(0xFFF3EFE6),
      ];
      for (var i = 0; i < gridMed.cells.length; i++) {
        final cell = gridMed.cells[i];
        final pat = realPats[i % realPats.length];
        cellsMed[cell.key] = TriangleCellDesign(
          patternId: pat.id,
          color: colors[i % colors.length],
        );
      }
      final projMed = KumikoProject(
        id: 'audit-16x14',
        name: 'Manual Hero 16x14',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfgMed,
        cells: cellsMed,
      );
      final resMed = MakerWorldAutomator.compile(
        project: projMed,
        frameTemplateBytes: bytes250,
        insertsTemplateBytes: bytesInserts,
      );
      verifyBambuStudio3mf(
        bytes: resMed.bytes,
        expectedBedMm: 256.0,
        expectedMinPlates: 25,
        forbiddenDiscIds: MakerWorldProfileSpec.medium250.discPlaceholderIds,
        caseName: 'Full_250_16x14_All40Patterns',
      );
      File('/tmp/test_16x14_medium.3mf').writeAsBytesSync(resMed.bytes);
      // ignore: avoid_print
      print('>>> 16x14 Medium full: ${resMed.plates.length} plates (was 83!)');

      // 2) Small 7x7 (Odd width -> Plate 21 Odd TR Hanger!) + multi-color inserts + BG
      const cfgSmall = PanelConfig(
        widthTriangles: 7,
        heightTriangles: 7,
        bedPreset: PrinterBedPreset.small180,
      );
      final gridSmall = KumikoGrid.fromConfig(cfgSmall);
      final cellsSmall = <String, TriangleCellDesign>{
        for (var i = 0; i < gridSmall.cells.length; i++)
          gridSmall.cells[i].key: TriangleCellDesign(
            patternId: realPats[i % realPats.length].id,
            color: colors[i % 2],
          ),
      };
      final projSmall = KumikoProject(
        id: 'audit-7x7',
        name: 'Small Odd 7x7',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfgSmall,
        cells: cellsSmall,
      );
      final resSmall = MakerWorldAutomator.compile(
        project: projSmall,
        frameTemplateBytes: bytes180,
        insertsTemplateBytes: bytesInserts,
      );
      verifyBambuStudio3mf(
        bytes: resSmall.bytes,
        expectedBedMm: 180.0,
        expectedMinPlates: 12,
        forbiddenDiscIds: MakerWorldProfileSpec.small180.discPlaceholderIds,
        caseName: 'Full_180_7x7_OddHanger',
      );
      File('/tmp/test_7x7_small.3mf').writeAsBytesSync(resSmall.bytes);
      // ignore: avoid_print
      print('>>> 7x7 Small full: ${resSmall.plates.length} plates (was 48!)');
    });

    test('compileAsync reports monotonic progress, supports deferred ZIP & instant cancellation', () async {
      const cfg = PanelConfig(
        widthTriangles: 8,
        heightTriangles: 8,
        bedPreset: PrinterBedPreset.medium250,
      );
      final grid = KumikoGrid.fromConfig(cfg);
      final cells = <String, TriangleCellDesign>{
        for (var i = 0; i < grid.cells.length; i++)
          grid.cells[i].key: const TriangleCellDesign(
            patternId: 'asanoha',
            color: Color(0xFFD3B7A7),
          ),
      };
      final proj = KumikoProject(
        id: 'async-8x8',
        name: 'Async 8x8',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfg,
        cells: cells,
      );

      final previewProgress = <double>[];
      final previewRes = await MakerWorldAutomator.compileAsync(
        project: proj,
        frameTemplateBytes: bytes250,
        insertsTemplateBytes: bytesInserts,
        encodeZip: false,
        onProgress: (p, _) => previewProgress.add(p),
      );
      expect(previewRes.bytes, isEmpty);
      expect(previewRes.plates.length, greaterThanOrEqualTo(5));
      expect(previewProgress.length, greaterThan(3));
      expect(previewProgress.last, closeTo(1.0, 1e-6));
      for (var i = 1; i < previewProgress.length; i++) {
        expect(previewProgress[i], greaterThanOrEqualTo(previewProgress[i - 1] - 1e-9));
      }

      final zipProgress = <double>[];
      final zipRes = await MakerWorldAutomator.compileAsync(
        project: proj,
        frameTemplateBytes: bytes250,
        insertsTemplateBytes: bytesInserts,
        encodeZip: true,
        onProgress: (p, _) => zipProgress.add(p),
      );
      expect(zipRes.plates.length, equals(previewRes.plates.length));
      expect(zipRes.bytes.length, greaterThan(10000));
      expect(zipProgress.last, closeTo(1.0, 1e-6));
      verifyBambuStudio3mf(
        bytes: zipRes.bytes,
        expectedBedMm: 256.0,
        expectedMinPlates: 5,
        forbiddenDiscIds: MakerWorldProfileSpec.medium250.discPlaceholderIds,
        caseName: 'Async_250_8x8',
      );

      // Verify instant cancellation mid-compile
      var calls = 0;
      await expectLater(
        MakerWorldAutomator.compileAsync(
          project: proj,
          frameTemplateBytes: bytes250,
          insertsTemplateBytes: bytesInserts,
          encodeZip: false,
          isCancelled: () => ++calls >= 3,
        ),
        throwsA(isA<PackCancelledException>()),
      );
    });
  });
}
