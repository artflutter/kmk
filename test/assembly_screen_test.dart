import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/screens/assembly_screen.dart';
import 'package:kmk/state/kumiko_controller.dart';
import 'package:kmk/widgets/plate_minimap_painter.dart';

class _PreviewController extends KumikoController {
  final ready = Completer<ThreeMfExportResult>();

  @override
  Future<ThreeMfExportResult> compileOfficialThreeMf({
    required ThreeMfExportOptions options,
    bool encodeZip = true,
    void Function(double, String)? onProgress,
    bool Function()? isCancelled,
  }) => ready.future;
}

void main() {
  testWidgets('large assembly checklists build visible plates lazily', (
    tester,
  ) async {
    final ctrl = _PreviewController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssemblyScreen(controller: ctrl)),
      ),
    );
    expect(find.text('Preparing Assembly Schema'), findsOneWidget);
    ctrl.ready.complete(
      ThreeMfExportResult(
        bytes: Uint8List(0),
        plates: [
          for (var i = 1; i <= 200; i++)
            BuildPlatePlan(
              plateId: i,
              name: 'Test plate $i',
              category: 'Frame',
              filamentColor: Colors.white,
              filamentName: 'White',
              settings: ThreeMfPrintSettings.subpanel,
              items: const [],
            ),
        ],
        meshes: const {},
        filamentHexes: const ['#FFFFFF'],
        totalObjectInstances: 0,
        uniqueMeshCount: 0,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Test plate 1'), findsOneWidget);
    expect(find.text('Test plate 200'), findsNothing);
    final previews = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .where((paint) => paint.painter is PlateMiniMapPainter);
    expect(previews.length, inInclusiveRange(1, 15));

    // Disposing while assembly work is queued must cancel without updating a
    // dead widget or leaving a timer behind.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
