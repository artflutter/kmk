import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/widgets/assembly_blowout_view.dart';

void main() {
  const config = PanelConfig(
    widthTriangles: 14,
    heightTriangles: 13,
    bedPreset: PrinterBedPreset.small180,
  );
  final grid = KumikoGrid.fromConfig(config);
  final calc = PanelCalculator.calculate(config, {});
  late AssemblyBlowoutPlan plan;

  setUpAll(() async {
    final project = KumikoProject(
      id: 'hover',
      name: 'Hover',
      config: config,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final result = await MakerWorldAutomator.compileAsync(
      project: project,
      frameTemplateBytes: File('assets/makerworld/180by180_v1.3mf')
          .readAsBytesSync(),
      insertsTemplateBytes: File('assets/makerworld/Inserts.3mf')
          .readAsBytesSync(),
      encodeZip: false,
    );
    plan = await AssemblyBlowoutBuilder.buildAsync(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: result,
    );
  });

  testWidgets(
    'hover retains CAD scene, targets real parts, and survives zoom/layers',
    (tester) async {
      final zoom = TransformationController();
      addTearDown(zoom.dispose);
      BlowoutPiece? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssemblyBlowoutView(
              plan: plan,
              calc: calc,
              transformationController: zoom,
              onPieceSelected: (p) => selected = p,
            ),
          ),
        ),
      );
      final scene = find.byKey(const ValueKey('assembly-scene'));
      final focus = find.byKey(const ValueKey('assembly-focus'));
      CustomPainter painter(Finder f) => tester.widget<CustomPaint>(f).painter!;
      Offset screenPoint(Offset mm, AssemblyLayerFilter layer) {
        final size = tester.getSize(scene);
        final bounds = plan.sceneBoundsFor(layer);
        final availW = math.max(40.0, size.width - 48);
        final availH = math.max(40.0, size.height - 74);
        final scale = math.min(availW / bounds.width, availH / bounds.height);
        final child = Offset(
          (size.width - bounds.width * scale) * 0.5 +
              (mm.dx - bounds.left) * scale,
          18 +
              (availH - bounds.height * scale) * 0.5 +
              (mm.dy - bounds.top) * scale,
        );
        // CustomPaint is inside the InteractiveViewer transformation.
        return (tester.renderObject(scene) as RenderBox).localToGlobal(child);
      }

      final inner = plan.pieces.firstWhere(
        (p) => p.layer == AssemblyLayer.inner,
      );
      final target = screenPoint(inner.labelAnchorMm, AssemblyLayerFilter.all);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final before = painter(scene);
      final focusBefore = painter(focus);
      await mouse.moveTo(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final after = painter(scene);
      expect(after.shouldRepaint(before), isFalse);
      expect(painter(focus).shouldRepaint(focusBefore), isTrue);
      // Animation ticks must not even recreate the base scene painter.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(painter(scene), same(after));
      }
      await tester.tapAt(target);
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected?.id, inner.id);

      final priorZoom = painter(scene);
      zoom.value = Matrix4.identity()..scaleByDouble(1.2, 1.2, 1, 1);
      await tester.pump();
      expect(painter(scene).shouldRepaint(priorZoom), isTrue);
      // Camera transforms must not break picking.
      await tester.tapAt(
        screenPoint(inner.labelAnchorMm, AssemblyLayerFilter.all),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, isNull); // same part toggles the selection off
      zoom.value = Matrix4.identity();
      await tester.pump();

      await tester.tap(find.textContaining('Seam Covers ('));
      await tester.pumpAndSettle();
      final seam = plan.pieces.firstWhere(
        (p) => p.layer == AssemblyLayer.seamCovers,
      );
      await tester.tapAt(
        screenPoint(seam.labelAnchorMm, AssemblyLayerFilter.seamCovers),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected?.id, seam.id);
      // A queued pointer update must be harmless if the view is disposed first.
      await mouse.moveTo(target);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await mouse.removePointer();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('scene raster follows zoom and releases images on disposal', (
    tester,
  ) async {
    final zoom = TransformationController();
    addTearDown(zoom.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssemblyBlowoutView(
            plan: plan,
            calc: calc,
            transformationController: zoom,
          ),
        ),
      ),
    );
    final scene = find.byKey(const ValueKey('assembly-scene'));
    dynamic raster() =>
        (tester.widget<CustomPaint>(scene).painter as dynamic).raster;
    Future<void> waitForRaster() async {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        final watch = Stopwatch()..start();
        while (raster().image == null && watch.elapsedMilliseconds < 5000) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(raster().image, isNotNull);
      await tester.pump();
    }

    await waitForRaster();
    final first = raster().image;
    zoom.value = Matrix4.identity()..translateByDouble(10, 10, 0, 1);
    await tester.pump();
    expect(raster().image, same(first)); // panning reuses the scene texture
    zoom.value = Matrix4.identity()..scaleByDouble(1.2, 1.2, 1, 1);
    await tester.pump();
    expect(raster().image, isNull);
    expect(first.debugDisposed, isTrue);
    await waitForRaster();
    final zoomed = raster().image;
    expect(zoomed.width, greaterThan(first.width));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(zoomed.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
  });
}
