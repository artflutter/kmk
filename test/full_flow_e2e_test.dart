import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/data/makerworld_asset_loader.dart';
import 'package:kmk/data/makerworld_templates.dart';
import 'package:kmk/main.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/state/kumiko_controller.dart';
import 'package:kmk/storage/project_storage.dart';
import 'package:kmk/widgets/kumiko_panel_canvas.dart';
import 'package:xml/xml.dart';

class _InMemoryWebStorage implements ProjectStorage {
  final Map<String, String> _rawJson = {};
  Uint8List? lastDownloadedBytes;
  String? lastDownloadedName;

  @override
  bool get supportsCustomDirectory => false;

  @override
  Future<String?> chooseCustomDirectory() async => null;

  @override
  Future<String> getStorageLocationLabel() async =>
      'Browser Page Storage (localStorage)';

  @override
  Future<List<KumikoProject>> loadAllProjects() async {
    final list = _rawJson.values
        .map((s) => KumikoProject.fromJson(jsonDecode(s) as Map<String, dynamic>))
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Future<void> saveProject(KumikoProject project) async {
    _rawJson[project.id] = jsonEncode(project.toJson());
  }

  @override
  Future<void> deleteProject(String projectId) async {
    _rawJson.remove(projectId);
  }

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async {
    lastDownloadedBytes = bytes;
    lastDownloadedName = suggestedFileName;
    return 'Downloaded $suggestedFileName';
  }
}

void main() {
  testWidgets('Exhaustive E2E test of every feature across all 4 steps + storage + 3MF download', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final storage = _InMemoryWebStorage();
    final ctrl = KumikoController(storage: storage);
    await ctrl.initialize();

    await tester.pumpWidget(KumikoDesignerApp(controller: ctrl));
    await tester.pumpAndSettle();

    // =========================================================================
    // 1. STEP 1: PANEL SIZE & PRINTER SETUP
    // =========================================================================
    expect(find.text('1. Rectangular Panel Dimensions'), findsOneWidget);

    // Quick-size chip -> Compact (8x6)
    await tester.tap(find.text('Compact (8×6)'));
    await tester.pumpAndSettle();
    expect(ctrl.config.widthTriangles, 8);
    expect(ctrl.config.heightTriangles, 6);

    // Switch printer bed to Small (180x180)
    await tester.tap(find.text('Small (180×180 mm)'));
    await tester.pumpAndSettle();
    expect(ctrl.config.bedPreset, PrinterBedPreset.small180);
    expect(ctrl.calc.maxSubpanelCols, 2);
    expect(ctrl.calc.maxSubpanelRows, 3);

    // Switch to Dimensions mode and back to Triangles
    await tester.tap(find.text('By Size (mm)'));
    await tester.pumpAndSettle();
    expect(find.text('Make Exact Dimensions'), findsOneWidget);
    await tester.tap(find.text('By Triangles'));
    await tester.pumpAndSettle();

    // Expand Advanced Geometry Parameters
    final advFinder = find.text(
      'Advanced Geometry Parameters (Pitch, Depth, Clearance)',
    );
    await tester.ensureVisible(advFinder);
    await tester.pumpAndSettle();
    await tester.tap(advFinder);
    await tester.pumpAndSettle();
    expect(find.text('Grid Pitch'), findsOneWidget);

    // Continue via CTA button
    await tester.tap(find.text('Design Your Kumiko Pattern →'));
    await tester.pumpAndSettle();

    // =========================================================================
    // 2. STEP 2: INTERACTIVE KUMIKO DESIGNER
    // =========================================================================
    expect(find.text('3D-Printable Patterns'), findsOneWidget);

    // Filter pattern search -> Rindo asa-no-ha (#20/21)
    await tester.enterText(find.byType(TextField).first, 'Rind');
    await tester.pumpAndSettle();
    expect(find.text('Rindō asa-no-ha'), findsOneWidget);
    await tester.tap(find.text('Rindō asa-no-ha'));
    await tester.pumpAndSettle();
    expect(ctrl.activePatternId, 'rindoasanoha');

    // Clear search
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();

    // Clear all inserts first via presets menu, then paint with click-corner!
    await tester.tap(find.byTooltip('Presets & Actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear All Inserts'));
    await tester.pumpAndSettle();
    expect(ctrl.calc.totalDesignedInserts, 0);

    // Click on the KumikoPanelCanvas center to paint a triangle with corner orientation!
    final canvasFinder = find.byType(KumikoPanelCanvas);
    expect(canvasFinder, findsOneWidget);
    final canvasRect = tester.getRect(canvasFinder);
    await tester.tapAt(canvasRect.center);
    await tester.pumpAndSettle();
    expect(ctrl.calc.totalDesignedInserts, greaterThanOrEqualTo(1));

    final paintedEntry = ctrl.project.cells.entries.first;
    final paintedKey = paintedEntry.key;
    final initialRot = paintedEntry.value.rotationSteps;

    // Right-click (secondary tap) at same point -> rotates +120°!
    final gesture = await tester.startGesture(
      canvasRect.center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      ctrl.project.cells[paintedKey]!.rotationSteps,
      (initialRot + 1) % 3,
    );

    // Undo restores previous rotation!
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(ctrl.project.cells[paintedKey]!.rotationSteps, initialRot);

    // Redo re-applies rotation!
    await tester.tap(find.byTooltip('Redo'));
    await tester.pumpAndSettle();
    expect(
      ctrl.project.cells[paintedKey]!.rotationSteps,
      (initialRot + 1) % 3,
    );

    // Double-click at same cell cleans up its shape!
    await tester.tapAt(canvasRect.center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(canvasRect.center);
    await tester.pumpAndSettle();
    expect(
      ctrl.project.cells[paintedKey] == null ||
          ctrl.project.cells[paintedKey]!.isEmpty,
      isTrue,
    );

    // Undo restores cleared cell shape!
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(ctrl.project.cells[paintedKey]?.isEmpty, isFalse);

    // Apply Sakura Sunset Medallion preset
    await tester.tap(find.byTooltip('Presets & Actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preset: Sakura Sunset Medallion'));
    await tester.pumpAndSettle();
    expect(ctrl.calc.totalDesignedInserts, ctrl.config.totalCellCount);

    // Toggle LED Backlight & Subpanel Overlay
    await tester.tap(find.byTooltip('Toggle LED Backlight Preview'));
    await tester.pumpAndSettle();
    expect(ctrl.backlightPreview, isTrue);
    await tester.tap(find.byTooltip('Toggle Subpanel Tiling Overlay'));
    await tester.pumpAndSettle();
    expect(ctrl.showSubpanelOverlay, isTrue);

    // Auto-Flower, Rotate, Mirror tools
    await tester.tap(find.byTooltip('Auto-Flower (6-fold radial orientation)'));
    await tester.pumpAndSettle();

    // Navigate to Step 3: 3MF Export
    await tester.tap(find.text('Export 3MF Plates →'));
    await tester.pumpAndSettle();

    // Preload bundled MakerWorld .3mf assets in real async zone (needed for Chrome HTTP asset fetch)
    await tester.runAsync(() async {
      await MakerWorldAssetLoader.loadAsset(
        MakerWorldProfileSpec.small180.assetPath,
      );
      await MakerWorldAssetLoader.loadInsertsTemplate();
    });

    // =========================================================================
    // 3. STEP 3: 3MF EXPORT & BUILD PLATE PREVIEW
    // =========================================================================
    expect(find.text('Official MakerWorld .3mf Compiler'), findsOneWidget);
    expect(find.text('P1'), findsOneWidget);

    // Click Plate 1 card to open Plate Inspector modal!
    await tester.tap(find.text('P1'));
    await tester.pumpAndSettle();
    expect(find.text('Plate 1'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    // Download .3mf and verify the REAL downloaded ZIP/XML/Bambu structure!
    await tester.tap(find.textContaining('Download .3mf'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(storage.lastDownloadedBytes, isNotNull);
    expect(storage.lastDownloadedName, endsWith('_BambuStudio.3mf'));

    final arc = ZipDecoder().decodeBytes(storage.lastDownloadedBytes!);
    final modelDoc = XmlDocument.parse(
      utf8.decode(arc.findFile('3D/3dmodel.model')!.content as List<int>),
    );
    final cfgDoc = XmlDocument.parse(
      utf8.decode(
        arc.findFile('Metadata/model_settings.config')!.content as List<int>,
      ),
    );
    final plateCount = cfgDoc.findAllElements('plate').length;
    expect(plateCount, greaterThanOrEqualTo(6));
    expect(modelDoc.findAllElements('item').length, greaterThan(50));

    // Verify zero duplicate mesh IDs in downloaded official MakerWorld 3MF
    final seenSubIds = <int>{};
    for (final f in arc.files) {
      if (f.name.startsWith('3D/Objects/') && f.name.endsWith('.model')) {
        final d = XmlDocument.parse(utf8.decode(f.content as List<int>));
        for (final obj in d.findAllElements('object')) {
          final id = int.parse(obj.getAttribute('id')!);
          expect(seenSubIds.add(id), isTrue);
        }
      }
    }

    // =========================================================================
    // 4. STEP 4: INTERACTIVE 8-STEP ASSEMBLY GUIDE
    // =========================================================================
    await tester.tap(find.text('4. Assembly Guide'));
    await tester.pumpAndSettle();
    expect(find.text('STEP 1 OF 8'), findsOneWidget);

    // Check off first print plate in checklist
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(ctrl.project.completedPlates.length, 1);

    // Walk through ALL remaining steps (Step 2 -> Step 8)
    for (var expectedStep = 2; expectedStep <= 8; expectedStep++) {
      await tester.tap(find.text('Next Step'));
      await tester.pumpAndSettle();
      expect(find.text('STEP $expectedStep OF 8'), findsOneWidget);

      // On Step 6 (Interactive Pattern Insert Map), test spotlight filtering!
      if (expectedStep == 6) {
        await tester.tap(find.byType(ListTile).first);
        await tester.pumpAndSettle();
        expect(find.text('Show All'), findsOneWidget);
        await tester.tap(find.text('Show All'));
        await tester.pumpAndSettle();
      }
    }

    // =========================================================================
    // 5. PROJECTS DRAWER & STORAGE PERSISTENCE
    // =========================================================================
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.text('Browser Page Storage (localStorage)'), findsOneWidget);
    expect(find.text('My First Kumiko Panel'), findsWidgets);

    // Wait for debounced auto-save to flush into storage
    await tester.pump(const Duration(milliseconds: 700));
    final savedProjects = await storage.loadAllProjects();
    expect(savedProjects.length, 1);
    expect(savedProjects.first.config.widthTriangles, ctrl.config.widthTriangles);
    expect(savedProjects.first.completedPlates.length, 1);
    expect(savedProjects.first.assemblyStepIndex, 7);
  });
}
