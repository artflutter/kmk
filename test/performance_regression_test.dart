import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/state/kumiko_controller.dart';
import 'package:kmk/storage/project_storage.dart';
import 'package:kmk/widgets/kumiko_panel_canvas.dart';

class _Storage implements ProjectStorage {
  @override
  bool get supportsCustomDirectory => false;
  @override
  Future<String?> chooseCustomDirectory() async => null;
  @override
  Future<void> deleteProject(String projectId) async {}
  @override
  Future<String> getStorageLocationLabel() async => 'Test';
  @override
  Future<List<KumikoProject>> loadAllProjects() async => [];
  @override
  Future<void> saveProject(KumikoProject project) async {}
  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async => null;
}

void main() {
  test('cell edits retain the lattice; configuration edits replace it', () {
    final ctrl = KumikoController(storage: _Storage());
    addTearDown(ctrl.dispose);
    final grid = ctrl.grid;
    final cell = grid.cells.first;
    ctrl.interactWithCell(
      cell,
      clickMm: cell.centroid,
      isDragContinuation: false,
    );
    expect(ctrl.grid, same(grid));
    expect(ctrl.calc.totalDesignedInserts, 1);
    ctrl.rotateCellAt(cell);
    expect(ctrl.grid, same(grid));
    ctrl.undo();
    expect(ctrl.grid, same(grid));
    ctrl.updateConfig(ctrl.config.copyWith(widthTriangles: 12));
    expect(ctrl.grid, isNot(same(grid)));
    expect(ctrl.grid.config.widthTriangles, 12);
  });

  test('compilation key ignores UI metadata but covers all design inputs', () {
    final ctrl = KumikoController(storage: _Storage());
    addTearDown(ctrl.dispose);
    const options = ThreeMfExportOptions();
    String key() => ctrl.compilationFingerprint(options);
    final initial = key();
    ctrl.setAssemblyStep(4);
    ctrl.togglePlateCompleted('plate-1');
    ctrl.setActivePattern('sakura');
    ctrl.toggleBacklightPreview();
    expect(key(), initial);

    final cell = ctrl.grid.cells.first;
    ctrl.interactWithCell(
      cell,
      clickMm: cell.centroid,
      isDragContinuation: false,
    );
    final painted = key();
    expect(painted, isNot(initial));
    ctrl.rotateCellAt(cell);
    expect(key(), isNot(painted));
    final rotated = key();
    ctrl.selectAllCells();
    ctrl.mirrorSelection();
    expect(key(), isNot(rotated));
    // These dimensions were absent from the previous compilation key.
    for (final config in [
      ctrl.config.copyWith(gridThicknessMm: 4),
      ctrl.config.copyWith(borderThicknessMm: 10),
      ctrl.config.copyWith(insertClearanceMm: 0.4),
      ctrl.config.copyWith(bgInsertThicknessMm: 1.2),
      ctrl.config.copyWith(backgroundDepthMm: 15),
      ctrl.config.copyWith(makeExactDimensions: true, targetWidthMm: 600),
    ]) {
      final before = key();
      ctrl.updateConfig(config);
      expect(key(), isNot(before));
    }
    expect(
      ctrl.compilationFingerprint(const ThreeMfExportOptions(partSpacingMm: 8)),
      isNot(key()),
    );
    expect(
      ctrl.compilationFingerprint(
        const ThreeMfExportOptions(includePatternInserts: false),
      ),
      isNot(key()),
    );
  });

  testWidgets(
    'hover repaints only its layer; selection and edits update panel',
    (tester) async {
      final ctrl = KumikoController(storage: _Storage());
      addTearDown(ctrl.dispose);
      final selection = <String>{};
      Widget canvas() => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 600,
            height: 600,
            child: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: ctrl.calc,
              cells: ctrl.project.cells,
              selectedCells: selection,
              showCornerHoverGuide: true,
              previewPatternId: 'asanoha',
            ),
          ),
        ),
      );
      List<CustomPainter> painters() => tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(KumikoPanelCanvas),
              matching: find.byType(CustomPaint),
            ),
          )
          .map((w) => w.painter!)
          .toList();
      await tester.pumpWidget(canvas());
      final original = painters();
      expect(original, hasLength(2));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(KumikoPanelCanvas)));
      await tester.pump();
      final hovered = painters();
      expect(hovered[0].shouldRepaint(original[0]), isFalse);
      expect(hovered[1].shouldRepaint(original[1]), isTrue);
      // Selection is a mutable controller set; each painter must snapshot it.
      selection.add(ctrl.grid.cells.first.key);
      await tester.pumpWidget(canvas());
      final selected = painters();
      expect(selected[0].shouldRepaint(hovered[0]), isTrue);
      final cell = ctrl.grid.cells.first;
      ctrl.interactWithCell(
        cell,
        clickMm: cell.centroid,
        isDragContinuation: false,
      );
      await tester.pumpWidget(canvas());
      expect(painters()[0].shouldRepaint(selected[0]), isTrue);
      expect(tester.takeException(), isNull);
      await mouse.removePointer();
      await tester.pump(const Duration(milliseconds: 600)); // Flush the edit's autosave timer.
    },
  );
}
