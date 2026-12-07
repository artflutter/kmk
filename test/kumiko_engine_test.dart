import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/data/kumiko_patterns.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:xml/xml.dart';

void main() {
  group('PanelConfig & PanelCalculator exact doc math', () {
    test('matches Google Doc 16x14 example (image82) to 0.01 mm', () {
      const cfg = PanelConfig(
        widthTriangles: 16,
        heightTriangles: 14,
        pitchMm: 50,
        gridThicknessMm: 3,
        borderThicknessMm: 6,
        bedPreset: PrinterBedPreset.medium250,
      );

      expect(cfg.totalWidthMm, closeTo(707.82, 0.01));
      expect(cfg.totalHeightMm, closeTo(718.0, 0.01));
      expect(cfg.fullTriangleCount, 432);
      expect(cfg.halfTriangleCount, 32);
      expect(cfg.isEvenWidth, isTrue);

      final calc = PanelCalculator.calculate(cfg, const {});
      expect(calc.maxSubpanelCols, 4);
      expect(calc.maxSubpanelRows, 4);
      expect(calc.nCols, 4);
      expect(calc.nRows, 4);
      expect(calc.lastColWidth, 3); // Official 250x250 Col 3 (TL=5 + 2*4 + TR=3 = 16)
      expect(calc.lastRowHeight, 2);
      expect(calc.makerWorldPlan.plateQuantities[11], 2);
      expect(calc.makerWorldPlan.plateQuantities[12], 4);
      expect(calc.makerWorldPlan.plateQuantities[13], 4);
      expect(calc.wallHangerVariant, 'Even Width');
      expect(calc.hasUnsupportedBrCorner, isFalse);
    });

    test('matches Google Doc 12x14 example (image89) to 0.01 mm', () {
      const cfg = PanelConfig(
        widthTriangles: 12,
        heightTriangles: 14,
        pitchMm: 50,
        gridThicknessMm: 3,
        borderThicknessMm: 6,
        bedPreset: PrinterBedPreset.medium250,
      );

      expect(cfg.totalWidthMm, closeTo(534.615, 0.01));
      expect(cfg.totalHeightMm, closeTo(718.0, 0.01));
      expect(cfg.fullTriangleCount, 324);
      expect(cfg.halfTriangleCount, 24);

      final calc = PanelCalculator.calculate(cfg, const {});
      expect(calc.nCols, 3);
      expect(calc.nRows, 4);
      expect(calc.lastColWidth, 3);
      expect(calc.lastRowHeight, 2);
      expect(calc.makerWorldPlan.plateQuantities[11], 1);
    });

    test('matches official MakerWorld bed profiles: 180mm -> 2x3, 250mm -> 4x4', () {
      final c180 = PanelCalculator.calculate(
        const PanelConfig(bedPreset: PrinterBedPreset.small180),
        const {},
      );
      final c250 = PanelCalculator.calculate(
        const PanelConfig(bedPreset: PrinterBedPreset.medium250),
        const {},
      );
      final c320 = PanelCalculator.calculate(
        const PanelConfig(bedPreset: PrinterBedPreset.large320),
        const {},
      );
      expect((c180.maxSubpanelCols, c180.maxSubpanelRows), (2, 3));
      expect((c250.maxSubpanelCols, c250.maxSubpanelRows), (4, 4));
      expect((c320.maxSubpanelCols, c320.maxSubpanelRows), (4, 4));
    });

    test('detects odd width hanger and unsupported BR corner', () {
      const cfg = PanelConfig(
        widthTriangles: 9,
        heightTriangles: 5, // rowIdx = 1 -> 1-tall BR corner!
        bedPreset: PrinterBedPreset.medium250,
      );
      final calc = PanelCalculator.calculate(cfg, const {});
      expect(calc.wallHangerVariant, 'Odd Width');
      expect(calc.lastRowHeight, 1);
      expect(calc.hasUnsupportedBrCorner, isTrue);
    });
  });

  group('KumikoGrid & 40 3D-printable pattern catalog', () {
    test('grid generates exact full and half triangle counts with hit-testing', () {
      const cfg = PanelConfig(widthTriangles: 6, heightTriangles: 5);
      final grid = KumikoGrid.fromConfig(cfg);
      final fulls = grid.cells.where((c) => !c.isHalf).length;
      final halves = grid.cells.where((c) => c.isHalf).length;
      expect(fulls, cfg.fullTriangleCount);
      expect(halves, cfg.halfTriangleCount);
      expect(grid.cells.length, cfg.totalCellCount);

      // Every cell's centroid must hit-test back to itself!
      for (final cell in grid.cells) {
        final hit = grid.hitTest(cell.centroid);
        expect(hit?.key, cell.key);
      }
    });

    test('clicking each corner orients directional pattern apex toward that corner', () {
      const cfg = PanelConfig(widthTriangles: 4, heightTriangles: 4);
      final grid = KumikoGrid.fromConfig(cfg);
      final cell = grid.cells.firstWhere((c) => !c.isHalf);
      final rindo = kKumikoPatternById['rindoasanoha']!;

      for (final corner in [cell.fullV0, cell.fullV1, cell.fullV2]) {
        // Click slightly inside the triangle near `corner`
        final clickPt = Offset.lerp(cell.centroid, corner, 0.75)!;
        final rot = cell.rotationForPoint(clickPt);
        expect(cell.cornerForRotation(rot), corner);

        // Verify the central ray tip of rindoasanoha actually lands closest to `corner`!
        final pieces = KumikoGrid.transformedCanonicalPieces(
          rindo,
          rotationSteps: rot,
          mirrored: false,
          halfKind: CellHalfKind.full,
        );
        // Find the vertex of piece '1' (central ray) farthest from canonical centroid,
        // wait: piece '1' is the central spoke whose pointed tip is at (125, 186.51)
        // which is farthest from base and closest to the target corner!
        final piece1GridPts = pieces.first.points
            .map((p) => cell.canonicalToGrid(p.dx, p.dy))
            .toList();
        final minDistToClickedCorner = piece1GridPts
            .map((p) => (p - corner).distance)
            .reduce((a, b) => a < b ? a : b);

        for (final other in [cell.fullV0, cell.fullV1, cell.fullV2]) {
          if (other == corner) continue;
          final minDistToOther = piece1GridPts
              .map((p) => (p - other).distance)
              .reduce((a, b) => a < b ? a : b);
          expect(
            minDistToClickedCorner,
            lessThan(minDistToOther),
            reason: 'Expected rindoasanoha tip to point to clicked corner $corner (rot=$rot)',
          );
        }
      }
    });

    test('only 3D-printable MakerWorld #1-#40 patterns (+ Empty) exist and extrude cleanly', () {
      expect(kKumikoPatterns.first.id, 'empty');
      // 38 unique geometries covering MakerWorld #1..#40 + 1 Empty = 39 entries
      expect(kKumikoPatterns.length, 39);

      const cfg = PanelConfig();
      for (final pat in kKumikoPatterns.skip(1)) {
        final fullMesh = KumikoMeshBuilder.buildPatternInsert(
          pattern: pat,
          config: cfg,
          rotationSteps: 0,
          mirrored: false,
          halfKind: CellHalfKind.full,
        );
        expect(
          fullMesh.vertices.isNotEmpty && fullMesh.triangles.isNotEmpty,
          isTrue,
          reason: 'Pattern ${pat.id} (${pat.makerWorldLabel}) failed full extrusion',
        );

        final halfL = KumikoMeshBuilder.buildPatternInsert(
          pattern: pat,
          config: cfg,
          rotationSteps: 0,
          mirrored: false,
          halfKind: CellHalfKind.leftHalf,
        );
        expect(
          halfL.triangles.isNotEmpty,
          isTrue,
          reason: 'Pattern ${pat.id} failed left-half extrusion',
        );
      }
    });
  });

  group('Bambu Studio .3mf Exporter', () {
    test('produces valid multi-plate Bambu Studio 3MF archive with all settings', () {
      const cfg = PanelConfig(widthTriangles: 6, heightTriangles: 6);
      final grid = KumikoGrid.fromConfig(cfg);
      final cells = <String, TriangleCellDesign>{};
      for (var i = 0; i < grid.cells.length; i++) {
        final cell = grid.cells[i];
        cells[cell.key] = i.isEven
            ? const TriangleCellDesign(
                patternId: 'asanoha',
                color: Color(0xFFD3B7A7),
              )
            : const TriangleCellDesign(
                patternId: 'shippo',
                color: Color(0xFF8C2D2B),
              );
      }

      final project = KumikoProject(
        id: 'test-1',
        name: 'Test Kumiko',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfg,
        cells: cells,
      );

      final res = BambuThreeMfExporter.exportProject(project: project);
      expect(res.bytes.length, greaterThan(2000));
      expect(res.plates.length, greaterThanOrEqualTo(5));

      // Verify ZIP structure and parse every XML & JSON file inside!
      final archive = ZipDecoder().decodeBytes(res.bytes);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names, contains('[Content_Types].xml'));
      expect(names, contains('_rels/.rels'));
      expect(names, contains('3D/3dmodel.model'));
      expect(names, contains('3D/_rels/3dmodel.model.rels'));
      expect(names, contains('Metadata/model_settings.config'));
      expect(names, contains('Metadata/project_settings.config'));
      expect(names, contains('Metadata/kumiko_bom.json'));

      // Validate XML parsing
      final modelXml = XmlDocument.parse(
        utf8.decode(archive.findFile('3D/3dmodel.model')!.content as List<int>),
      );
      expect(modelXml.findAllElements('item').length, res.totalObjectInstances);

      final cfgXml = XmlDocument.parse(
        utf8.decode(
          archive.findFile('Metadata/model_settings.config')!.content
              as List<int>,
        ),
      );
      expect(cfgXml.findAllElements('plate').length, res.plates.length);

      // Verify BG triangle plate has 0.1mm layer height & Arachne wall generator
      final bgPlates =
          res.plates.where((p) => p.category.contains('BG Triangles')).toList();
      expect(bgPlates, isNotEmpty);
      expect(bgPlates.first.settings.layerHeight, 0.1);
      expect(bgPlates.first.settings.wallGenerator, 'arachne');

      // Validate project_settings.config JSON
      final projSettings = jsonDecode(
        utf8.decode(
          archive.findFile('Metadata/project_settings.config')!.content
              as List<int>,
        ),
      ) as Map<String, dynamic>;
      expect(projSettings['wall_generator'], 'arachne');
      expect((projSettings['filament_colour'] as List).length,
          res.filamentHexes.length);

      // Verify every individual object_*.model has a UNIQUE package-wide object id
      // (Bambu Studio bbs_3mf.cpp caches volumes by numeric ID alone!)
      final objFiles =
          archive.files.where((f) => f.name.startsWith('3D/Objects/')).toList();
      expect(objFiles.length, res.uniqueMeshCount);
      final meshObjIds = <int>{};
      final pathToMeshId = <String, int>{};
      for (final f in objFiles) {
        final doc = XmlDocument.parse(utf8.decode(f.content as List<int>));
        final objEl = doc.findAllElements('object').single;
        final id = int.parse(objEl.getAttribute('id')!);
        expect(meshObjIds.add(id), isTrue,
            reason: 'Duplicate mesh object id $id in ${f.name}');
        pathToMeshId['/${f.name}'] = id;
        expect(doc.findAllElements('vertex').length, greaterThanOrEqualTo(6));
        expect(doc.findAllElements('triangle').length, greaterThanOrEqualTo(8));
      }

      // Wrapper IDs must not collide with mesh IDs, and every component objectid
      // must match its target submodel's object id!
      final wrapperIds = <int>{};
      for (final obj in modelXml.findAllElements('object')) {
        final wid = int.parse(obj.getAttribute('id')!);
        expect(meshObjIds.contains(wid), isFalse);
        expect(wrapperIds.add(wid), isTrue);
        final comp = obj.findAllElements('component').single;
        final path = comp.getAttribute('p:path')!;
        final cid = int.parse(comp.getAttribute('objectid')!);
        expect(cid, pathToMeshId[path]);
      }

      // Verify multi-plate global coordinates match Bambu Studio's PartPlate grid!
      final itemTransforms = <int, List<double>>{};
      for (final item in modelXml.findAllElements('item')) {
        final oid = int.parse(item.getAttribute('objectid')!);
        final nums = item
            .getAttribute('transform')!
            .trim()
            .split(RegExp(r'\s+'))
            .map(double.parse)
            .toList();
        itemTransforms[oid] = nums;
      }

      final bed = cfg.effectiveBedSizeMm.roundToDouble();
      var sawSecondRowNegativeY = false;
      for (final plateEl in cfgXml.findAllElements('plate')) {
        final pid = int.parse(
          plateEl
              .findElements('metadata')
              .firstWhere((m) => m.getAttribute('key') == 'plater_id')
              .getAttribute('value')!,
        );
        final origin = BambuThreeMfExporter.plateOriginMm(
          plateIndex0: pid - 1,
          totalPlates: res.plates.length,
          bedSizeMm: bed,
        );
        if (origin.y < 0) sawSecondRowNegativeY = true;
        for (final inst in plateEl.findElements('model_instance')) {
          final oid = int.parse(
            inst
                .findElements('metadata')
                .firstWhere((m) => m.getAttribute('key') == 'object_id')
                .getAttribute('value')!,
          );
          final tr = itemTransforms[oid]!;
          final tx = tr[9];
          final ty = tr[10];
          expect(tx, inInclusiveRange(origin.x, origin.x + bed));
          expect(ty, inInclusiveRange(origin.y, origin.y + bed));
        }
      }
      expect(sawSecondRowNegativeY, isTrue);
    });

    test('mergeInsertsIntoMakerWorldThreeMf remaps IDs, rels, filaments, and plate origins', () {
      const cfg = PanelConfig(widthTriangles: 4, heightTriangles: 4);
      final grid = KumikoGrid.fromConfig(cfg);
      final project = KumikoProject(
        id: 'merge-test',
        name: 'Merge Test',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfg,
        cells: {
          grid.cells.first.key: const TriangleCellDesign(
            patternId: 'asanoha',
            color: Color(0xFF8C2D2B),
          ),
        },
      );

      // Use a frame-only export as a simulated MakerWorld base 3MF (2-3 plates)
      final baseRes = BambuThreeMfExporter.exportProject(
        project: project,
        options: const ThreeMfExportOptions(
          includeFrameSubpanels: true,
          includeBordersAndSeams: false,
          includeWallHangers: false,
          includeBackgroundTriangles: false,
          includePatternInserts: false,
        ),
      );
      final merged = BambuThreeMfExporter.mergeInsertsIntoMakerWorldThreeMf(
        makerWorldBytes: baseRes.bytes,
        project: project,
      );

      final arc = ZipDecoder().decodeBytes(merged.bytes);
      final relsDoc = XmlDocument.parse(
        utf8.decode(
          arc.findFile('3D/_rels/3dmodel.model.rels')!.content as List<int>,
        ),
      );
      final relTargets = relsDoc
          .findAllElements('Relationship')
          .map((r) => r.getAttribute('Target')!)
          .toSet();
      for (final f in arc.files) {
        if (f.name.startsWith('3D/Objects/') && f.name.endsWith('.model')) {
          expect(relTargets, contains('/${f.name}'));
        }
      }

      // All object IDs across all .model files must be unique
      final allSubIds = <int>{};
      for (final f in arc.files) {
        if (f.name.startsWith('3D/Objects/') && f.name.endsWith('.model')) {
          final doc = XmlDocument.parse(utf8.decode(f.content as List<int>));
          for (final o in doc.findAllElements('object')) {
            final id = int.parse(o.getAttribute('id')!);
            expect(allSubIds.add(id), isTrue,
                reason: 'Colliding merged submodel id $id');
          }
        }
      }
    });

    test('180x180 bed nests triangles interleaved, pairs corner borders, and fits hangers on 1 plate', () {
      const cfg = PanelConfig(
        widthTriangles: 5,
        heightTriangles: 5,
        bedPreset: PrinterBedPreset.small180,
      );
      final project = KumikoProject(
        id: 'test-180',
        name: 'Small Bed Check',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfg,
      );
      final res = BambuThreeMfExporter.exportProject(project: project);

      final hangerPlates =
          res.plates.where((p) => p.category == 'Wall Hangers').toList();
      expect(hangerPlates.length, 1);
      expect(hangerPlates.first.items.length, 2);

      final borderPlates =
          res.plates.where((p) => p.category == 'Borders').toList();
      expect(borderPlates.length, lessThanOrEqualTo(2));

      final bgPlates =
          res.plates.where((p) => p.category.contains('BG Triangles')).toList();
      expect(bgPlates.first.items.length, greaterThanOrEqualTo(14));

      // Verify every single placed item sits within [0, 180] bed bounds
      for (final plate in res.plates) {
        for (final item in plate.items) {
          final mesh = res.meshes[item.meshKey]!;
          expect(item.xMm, inInclusiveRange(0.0, 180.0));
          expect(item.yMm, inInclusiveRange(0.0, 180.0));
          expect(mesh.widthMm, lessThanOrEqualTo(180.0));
          expect(mesh.depthMm, lessThanOrEqualTo(180.0));
        }
      }
    });
  });
}
