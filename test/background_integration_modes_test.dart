import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:kmk/data/kumiko_palette.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/widgets/plate_minimap_painter.dart';

import 'makerworld_automator_test.dart' show verifyBambuStudio3mf;

import 'package:kmk/data/makerworld_templates.dart';

void main() {
  test('preserve-all exports per-cell material parts; matching-only leaves other colours loose', () async {
    const frame = Color(0xFF202022),
        green = Color(0xFF5CC585),
        darkGreen = Color(0xFF396B48);
    const config = PanelConfig(
      widthTriangles: 6,
      heightTriangles: 6,
      bedPreset: PrinterBedPreset.small180,
      frameColor: frame,
      defaultBgColor: frame,
    );
    final grid = KumikoGrid.fromConfig(config);
    final cells = <String, TriangleCellDesign>{
      for (var i = 0; i < grid.cells.length; i++)
        grid.cells[i].key: TriangleCellDesign(
          patternId: 'asanoha',
          color: const Color(0xFFF2F0E7),
          bgColor: [frame, green, darkGreen][i % 3],
        ),
    };
    final project = KumikoProject(
      id: 'colour-test',
      name: 'Backing colour verification',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      config: config,
      cells: cells,
    );
    final frames = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    final inserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
    for (final mode in BackgroundIntegrationMode.values) {
      final result = await MakerWorldAutomator.compileAsync(
        project: project,
        frameTemplateBytes: frames,
        insertsTemplateBytes: inserts,
        options: ThreeMfExportOptions(
          integrateBackgroundTriangles: true,
          backgroundIntegrationMode: mode,
        ),
      );
      final preserve = mode == BackgroundIntegrationMode.preserveColors;
      final expected = cells.entries
          .where((e) => preserve || e.value.bgColor == frame)
          .map((e) => e.key)
          .toSet();
      final patches = result.plates
          .expand((p) => p.items)
          .expand((i) => result.meshes[i.meshKey]!.colorPatches)
          .toList();
      expect(result.integratedBackgroundCount, expected.length);
      expect(patches.map((p) => p.cellKey).toSet(), expected);
      expect(
        patches.length,
        expected.length,
        reason: 'Each physical comb copy needs its own cell colours',
      );
      for (final patch in patches) {
        expect(
          patch.color,
          cells[patch.cellKey]!.bgColor,
          reason: patch.cellKey,
        );
      }
      final loose = result.plates.where(
        (p) => p.category == 'Background Inserts',
      );
      expect(
        loose.fold<int>(0, (n, p) => n + p.items.length),
        grid.cells.length - expected.length,
      );
      for (final plate in loose) {
        expect(plate.filamentColor, isNot(frame));
        final matching = grid.cells
            .where((c) => cells[c.key]!.bgColor == plate.filamentColor)
            .toList();
        final allOfColor = loose
            .where((p) => p.filamentColor == plate.filamentColor)
            .expand((p) => p.items)
            .toList();
        expect(allOfColor.length, matching.length);
        expect(
          allOfColor.where((i) => i.meshKey == 'bg_full').length,
          matching.where((c) => !c.isHalf).length,
        );
      }
      final archive = ZipDecoder().decodeBytes(result.bytes);
      final settingsJson = jsonDecode(utf8.decode(
          archive.findFile('Metadata/project_settings.config')!.content as List<int>));
      for (final key in ['wall_filament', 'solid_infill_filament', 'sparse_infill_filament']) {
        expect(settingsJson[key], '0', reason: '$key must follow the assigned part filament');
      }
      final settings = XmlDocument.parse(
        utf8.decode(
          archive.findFile('Metadata/model_settings.config')!.content
              as List<int>,
        ),
      );
      final materialCells = <String>{};
      for (final part in settings.findAllElements('part')) {
        final metadata = {
          for (final m in part.findElements('metadata'))
            m.getAttribute('key'): m.getAttribute('value'),
        };
        final name = metadata['name'] ?? '';
        if (!name.startsWith('Background ')) continue;
        final key = name.substring('Background '.length);
        materialCells.add(key);
        final extruder = int.parse(metadata['extruder']!);
        expect(
          result.filamentHexes[extruder - 1],
          colorToHex(cells[key]!.bgColor!),
          reason: key,
        );
      }
      expect(
        materialCells,
        preserve
            ? cells.entries
                  .where((e) => e.value.bgColor != frame)
                  .map((e) => e.key)
                  .toSet()
            : isEmpty,
      );
      verifyBambuStudio3mf(
        bytes: result.bytes,
        expectedBedMm: 180,
        expectedMinPlates: 1,
        forbiddenDiscIds: MakerWorldProfileSpec.small180.discPlaceholderIds,
        caseName: mode.name,
      );
      File('/tmp/kmk_background_${mode.name}.3mf')
          .writeAsBytesSync(result.bytes);
      final plate = result.plates.firstWhere(
        (p) => p.items.any(
          (i) => result.meshes[i.meshKey]!.colorPatches.isNotEmpty,
        ),
      );
      final recorder = ui.PictureRecorder();
      PlateMiniMapPainter(
        plate: plate,
        meshes: result.meshes,
        bedSizeMm: 180,
      ).paint(Canvas(recorder), const Size(800, 800));
      final picture = recorder.endRecording();
      final image = await picture.toImage(800, 800);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('/tmp/kmk_background_${mode.name}_plate.png')
          .writeAsBytesSync(png!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    }
  });
}
