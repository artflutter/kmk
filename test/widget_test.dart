import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/data/makerworld_asset_loader.dart';
import 'package:kmk/data/makerworld_templates.dart';
import 'package:kmk/main.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/state/kumiko_controller.dart';
import 'package:kmk/storage/project_storage.dart';

class _FakeStorage implements ProjectStorage {
  final Map<String, KumikoProject> store = {};

  @override
  bool get supportsCustomDirectory => false;

  @override
  Future<String?> chooseCustomDirectory() async => null;

  @override
  Future<void> deleteProject(String projectId) async => store.remove(projectId);

  @override
  Future<String> getStorageLocationLabel() async => 'Test Storage';

  @override
  Future<List<KumikoProject>> loadAllProjects() async => store.values.toList();

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async =>
      suggestedFileName;

  @override
  Future<void> saveProject(KumikoProject project) async {
    store[project.id] = project;
  }
}

void main() {
  testWidgets('Full 4-step workflow renders cleanly without errors', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final ctrl = KumikoController(storage: _FakeStorage());
    await ctrl.initialize();

    await tester.pumpWidget(KumikoDesignerApp(controller: ctrl));
    await tester.pumpAndSettle();

    // Step 1: Panel Size Setup
    expect(find.text('1. Rectangular Panel Dimensions'), findsOneWidget);
    expect(find.text('Auto-Calculated Specifications'), findsOneWidget);

    // Navigate to Step 2: Designer
    await tester.tap(find.text('2. Design'));
    await tester.pumpAndSettle();
    expect(find.text('3D-Printable Patterns'), findsOneWidget);
    expect(find.text('#1–#40'), findsOneWidget);

    // Preload bundled MakerWorld .3mf assets in real async zone (needed for Chrome HTTP asset fetch)
    await tester.runAsync(() async {
      await MakerWorldAssetLoader.loadAsset(
        MakerWorldProfileSpec.medium250.assetPath,
      );
      await MakerWorldAssetLoader.loadInsertsTemplate();
    });

    // Navigate to Step 3: 3MF Export
    await tester.tap(find.text('3. 3MF Export'));
    await tester.pumpAndSettle();
    expect(find.text('Official MakerWorld .3mf Compiler'), findsOneWidget);
    expect(find.textContaining('Download .3mf'), findsOneWidget);

    // Navigate to Step 4: Assembly Guide
    await tester.tap(find.text('4. Assembly Guide'));
    await tester.pumpAndSettle();
    expect(find.text('STEP 1 OF 8'), findsOneWidget);
  });
}
