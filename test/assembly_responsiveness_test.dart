import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/plate_packer.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

void main() {
  // The reported cold-open configuration, rather than the smaller 8x8 export
  // fixture which hid the synchronous seam-search stall.
  const config = PanelConfig(
    widthTriangles: 14,
    heightTriangles: 13,
    bedPreset: PrinterBedPreset.small180,
  );
  final project = KumikoProject(
    id: 'assembly-responsiveness',
    name: 'Assembly responsiveness',
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    config: config,
  );
  final grid = KumikoGrid.fromConfig(config);
  final calc = PanelCalculator.calculate(config, project.cells);
  late ThreeMfExportResult result;

  setUpAll(() async {
    result = await MakerWorldAutomator.compileAsync(
      project: project,
      frameTemplateBytes: File('assets/makerworld/180by180_v1.3mf')
          .readAsBytesSync(),
      insertsTemplateBytes: File('assets/makerworld/Inserts.3mf')
          .readAsBytesSync(),
      encodeZip: false,
    );
  });

  test('assembly search yields, cancels, preserves geometry, and reuses plans', () async {
    var cancelled = false;
    var checks = 0;
    Timer? cancellation;
    addTearDown(() => cancellation?.cancel());
    await expectLater(
      AssemblyBlowoutBuilder.buildAsync(
        project: project,
        grid: grid,
        calc: calc,
        exportResult: result,
        isCancelled: () {
          // Schedule cancellation after work has actually started, not during
          // the initial navigation yield.
          if (++checks == 10) {
            cancellation = Timer(Duration.zero, () => cancelled = true);
          }
          return cancelled;
        },
      ),
      throwsA(isA<PackCancelledException>()),
    );
    expect(checks, greaterThan(10));

    var heartbeats = 0;
    var maxGapMs = 0;
    var lastBeat = 0;
    final watch = Stopwatch()..start();
    final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
      heartbeats++;
      final now = watch.elapsedMilliseconds;
      if (now - lastBeat > maxGapMs) maxGapMs = now - lastBeat;
      lastBeat = now;
    });
    addTearDown(timer.cancel);
    final plan = await AssemblyBlowoutBuilder.buildAsync(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: result,
    );
    timer.cancel();
    expect(
      heartbeats,
      greaterThan(10),
      reason: 'UI events must run during search',
    );
    // Record timing without a machine-dependent CI threshold.
    // ignore: avoid_print
    print(
      '14x13 assembly: ${watch.elapsedMilliseconds} ms, '
      '$heartbeats UI heartbeats, longest gap $maxGapMs ms',
    );

    final synchronous = AssemblyBlowoutBuilder.build(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: result,
    );
    List<Object?> placements(AssemblyBlowoutPlan p) => [
      for (final piece in p.pieces)
        [
          piece.id,
          piece.plateId,
          piece.itemIndex,
          piece.componentIndex,
          piece.assembledBoundsMm,
          piece.displayRotDeg,
          piece.mirrorX,
          piece.assembledTriPtsMm,
        ],
    ];
    expect(placements(plan), placements(synchronous));
    expect(plan.pieces, hasLength(171));

    final reopened = await AssemblyBlowoutBuilder.buildAsync(
      project: project.copyWith(assemblyStepIndex: 3, completedPlates: {'P1'}),
      grid: grid,
      calc: calc,
      exportResult: result,
    );
    expect(reopened, same(plan));
    await expectLater(
      AssemblyBlowoutBuilder.buildAsync(
        project: project,
        grid: grid,
        calc: calc,
        exportResult: result,
        isCancelled: () => true,
      ),
      throwsA(isA<PackCancelledException>()),
    );

    // Even when given the same compiled meshes, changed design inputs must not
    // return the cached plan. Cancel at the first post-yield check to prove it.
    for (final changed in [
      project.copyWith(config: config.copyWith(pitchMm: 51)),
      project.copyWith(
        cells: Map<String, TriangleCellDesign>.from(project.cells),
      ),
    ]) {
      var polls = 0;
      await expectLater(
        AssemblyBlowoutBuilder.buildAsync(
          project: changed,
          grid: grid,
          calc: calc,
          exportResult: result,
          isCancelled: () => ++polls > 1,
        ),
        throwsA(isA<PackCancelledException>()),
      );
    }
  });
}
