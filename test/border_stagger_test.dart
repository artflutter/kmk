import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/assembly_blowout_builder.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/makerworld_automator.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/mesh_repair.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/staggered_borders.dart';
import 'package:kmk/engine/threemf_exporter.dart';
import 'package:kmk/models/kumiko_project.dart';

import 'mesh_repair_test.dart' show volume;
import 'makerworld_automator_test.dart' show verifyBambuStudio3mf;

import 'package:kmk/data/makerworld_templates.dart';

List<BlowoutPiece> edgePieces(
  AssemblyBlowoutPlan plan,
  BlowoutSide side,
  bool border,
) {
  final corners = switch (side) {
    BlowoutSide.top => {BlowoutSide.topLeft, BlowoutSide.topRight},
    BlowoutSide.bottom => {BlowoutSide.bottomLeft, BlowoutSide.bottomRight},
    BlowoutSide.left => {BlowoutSide.topLeft, BlowoutSide.bottomLeft},
    _ => {BlowoutSide.topRight, BlowoutSide.bottomRight},
  };
  final horizontal = side == BlowoutSide.top || side == BlowoutSide.bottom;
  return [
    for (final p in plan.pieces)
      if ((p.role ==
                  (border
                      ? BlowoutPartRole.cornerBorder
                      : BlowoutPartRole.cornerFrame) &&
              corners.contains(p.side)) ||
          (p.role ==
                  (horizontal
                      ? (border
                            ? BlowoutPartRole.horizBorder
                            : BlowoutPartRole.horizFrame)
                      : (border
                            ? BlowoutPartRole.vertBorder
                            : BlowoutPartRole.vertFrame)) &&
              p.side == side))
        p,
  ]..sort(
    (a, b) => (horizontal ? a.assembledBoundsMm.left : a.assembledBoundsMm.top)
        .compareTo(
          horizontal ? b.assembledBoundsMm.left : b.assembledBoundsMm.top,
        ),
  );
}

List<(double, double)> edgeIntervals(
  AssemblyBlowoutPlan plan,
  BlowoutSide side,
  bool border,
) => [
  for (final p in edgePieces(plan, side, border))
    if (side == BlowoutSide.top || side == BlowoutSide.bottom)
      (p.assembledBoundsMm.left, p.assembledBoundsMm.right)
    else
      (p.assembledBoundsMm.top, p.assembledBoundsMm.bottom),
];

// Independent CAD check: collect the outer flared-tip vertices and group their
// longitudinal coordinates. The production planner clips triangles at the root;
// this check instead measures the widest part of each fin directly.
List<(double, double)> finTips(
  AssemblyBlowoutPlan plan,
  BlowoutPiece p,
  BlowoutSide side,
) {
  final mesh = plan.meshes[p.meshKey]!;
  final used = {
    for (final t in partTriangles(mesh, p)) ...[t.v1, t.v2, t.v3],
  };
  final horizontal = side == BlowoutSide.top || side == BlowoutSide.bottom;
  final normal = <double>[];
  for (final i in used) {
    final q = AssemblyBlowoutBuilder.meshPointInPanel(
      mesh,
      p,
      mesh.vertices[i],
    );
    final outside = switch (side) {
      BlowoutSide.top => -q.dy - 3,
      BlowoutSide.bottom => q.dy - plan.panelHeightMm - 3,
      BlowoutSide.left => -q.dx - 1.5,
      _ => q.dx - plan.panelWidthMm - 1.5,
    };
    if (outside > 1) normal.add(horizontal ? q.dx : q.dy);
  }
  normal.sort();
  final fins = <(double, double)>[];
  for (final q in normal) {
    if (fins.isEmpty || q - fins.last.$2 > 6) {
      fins.add((q, q));
    } else {
      fins[fins.length - 1] = (fins.last.$1, q);
    }
  }
  expect(fins, isNotEmpty, reason: '${p.title} locking fins');
  for (final fin in fins) {
    expect(
      fin.$2 - fin.$1,
      closeTo(4.848, .02),
      reason: '${p.title} complete CAD fin tip',
    );
  }
  return fins;
}

List<double> joints(List<(double, double)> intervals) => [
  for (var i = 0; i + 1 < intervals.length; i++)
    (intervals[i].$2 + intervals[i + 1].$1) / 2,
];
Iterable<Tri3> partTriangles(Mesh3D mesh, BlowoutPiece piece) {
  final s = mesh.componentSlices
      .where((s) => s.componentIndex == piece.componentIndex)
      .firstOrNull;
  return s == null
      ? mesh.triangles
      : mesh.triangles.sublist(s.triStart, s.triStart + s.triCount);
}

double borderVolume(AssemblyBlowoutPlan plan) =>
    plan.pieces.where((p) => isOuterBorderRole(p.role)).fold(0, (sum, p) {
      final mesh = plan.meshes[p.meshKey]!;
      return sum + volume(mesh.vertices, partTriangles(mesh, p).toList());
    });
Path borderSection(AssemblyBlowoutPlan plan, double z) {
  final path = Path();
  for (final p in plan.pieces.where((p) => isOuterBorderRole(p.role))) {
    final mesh = plan.meshes[p.meshKey]!;
    final o = AssemblyBlowoutBuilder.meshPointInPanel(
      mesh,
      p,
      const Vec3(0, 0, 0),
    );
    final x =
        AssemblyBlowoutBuilder.meshPointInPanel(mesh, p, const Vec3(1, 0, 0)) -
        o;
    final y =
        AssemblyBlowoutBuilder.meshPointInPanel(mesh, p, const Vec3(0, 1, 0)) -
        o;
    Offset project(Vec3 p) => o + x * p.x + y * p.y;
    for (final t in partTriangles(mesh, p)) {
      final a = mesh.vertices[t.v1],
          b = mesh.vertices[t.v2],
          c = mesh.vertices[t.v3];
      if (a.z < z || b.z < z || c.z < z) continue;
      if ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) <= 1e-7) {
        continue;
      }
      final pa = project(a), pb = project(b), pc = project(c);
      path
        ..moveTo(pa.dx, pa.dy)
        ..lineTo(pb.dx, pb.dy)
        ..lineTo(pc.dx, pc.dy)
        ..close();
    }
  }
  return path;
}

void checkStagger(
  AssemblyBlowoutPlan plan,
  AssemblyBlowoutPlan stock,
  String label,
) {
  for (final side in [
    BlowoutSide.top,
    BlowoutSide.bottom,
    BlowoutSide.left,
    BlowoutSide.right,
  ]) {
    final f = edgeIntervals(plan, side, false),
        b = edgeIntervals(plan, side, true),
        old = edgeIntervals(stock, side, true);
    expect(
      b.first.$1,
      closeTo(old.first.$1, .01),
      reason: '$label ${side.name} start',
    );
    expect(
      b.last.$2,
      closeTo(old.last.$2, .01),
      reason: '$label ${side.name} end',
    );
    for (var i = 0; i + 1 < b.length; i++) {
      expect(
        b[i].$2,
        closeTo(b[i + 1].$1, .01),
        reason: '$label ${side.name} closure',
      );
    }
    final period = (side == BlowoutSide.top || side == BlowoutSide.bottom)
        ? plan.grid.colWidthMm / 2
        : plan.grid.config.pitchMm / 2;
    final framePieces = edgePieces(plan, side, false);
    for (var index = 0; index < framePieces.length; index++) {
      final fins = finTips(plan, framePieces[index], side);
      for (final fin in fins) {
        for (final cut in joints(b)) {
          expect(
            cut <= fin.$1 - 1.49 || cut >= fin.$2 + 1.49,
            isTrue,
            reason: '$label $side border cut $cut splits fin $fin',
          );
        }
      }
      for (final border in b) {
        if (math.min(border.$2, f[index].$2) -
                math.max(border.$1, f[index].$1) <=
            .01) {
          continue;
        }
        expect(
          fins.any(
            (fin) => fin.$1 >= border.$1 + 1.49 && fin.$2 <= border.$2 - 1.49,
          ),
          isTrue,
          reason:
              '$label $side border $border does not lock to ${framePieces[index].title}',
        );
      }
    }
    for (final joint in joints(f)) {
      final spanning = b.where((r) => r.$1 < joint && r.$2 > joint).toList();
      expect(
        spanning.length,
        1,
        reason: '$label ${side.name} unbridged frame joint $joint',
      );
      expect(
        joint - spanning.single.$1,
        greaterThanOrEqualTo(period * .9),
        reason: label,
      );
      expect(
        spanning.single.$2 - joint,
        greaterThanOrEqualTo(period * .9),
        reason: label,
      );
    }
  }
}

void main() {
  test('all perimeter variants span frame joins and retain the original socket profile', () async {
    final small = File('assets/makerworld/180by180_v1.3mf').readAsBytesSync();
    final medium = File('assets/makerworld/250by250_v1.3mf').readAsBytesSync();
    final inserts = File('assets/makerworld/Inserts.3mf').readAsBytesSync();
    final cases = [
      for (final w in [5, 6])
        for (final h in [4, 5, 6]) (PrinterBedPreset.small180, w, h),
      for (final w in [8, 9, 10, 11])
        for (final h in [5, 6, 7, 8]) (PrinterBedPreset.medium250, w, h),
      (PrinterBedPreset.small180, 7, 8),
      (PrinterBedPreset.small180, 8, 9),
      (PrinterBedPreset.medium250, 12, 14),
      (PrinterBedPreset.medium250, 16, 14),
      (PrinterBedPreset.small180, 14, 13),
      (PrinterBedPreset.medium250, 14, 13),
    ];
    for (final (bed, w, h) in cases) {
      final cfg = PanelConfig(
        widthTriangles: w,
        heightTriangles: h,
        bedPreset: bed,
      );
      final project = KumikoProject(
        id: 'stagger',
        name: 'Staggered borders',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        config: cfg,
      );
      final frames = bed == PrinterBedPreset.small180 ? small : medium;
      final stockResult = MakerWorldAutomator.compile(
        project: project,
        frameTemplateBytes: frames,
        insertsTemplateBytes: inserts,
        options: const ThreeMfExportOptions(
          includeBackgroundTriangles: false,
          includePatternInserts: false,
          staggerBorderJoints: false,
        ),
        encodeZip: false,
      );
      final sample = (w == 6 && h == 6) || (w == 8 && h == 8);
      final result = await MakerWorldAutomator.compileAsync(
        project: project,
        frameTemplateBytes: frames,
        insertsTemplateBytes: inserts,
        options: const ThreeMfExportOptions(
          includeBackgroundTriangles: false,
          includePatternInserts: false,
        ),
        encodeZip: sample,
      );
      AssemblyBlowoutPlan plan(ThreeMfExportResult r) =>
          AssemblyBlowoutBuilder.build(
            project: project,
            grid: KumikoGrid.fromConfig(cfg),
            calc: PanelCalculator.calculate(cfg, {}),
            exportResult: r,
          );
      final stock = plan(stockResult),
          updated = plan(result),
          label = '${bed.name} ${w}x$h';
      checkStagger(updated, stock, label);
      final parts = updated.pieces
          .where((p) => isOuterBorderRole(p.role))
          .toList();
      final stockCount = stock.pieces
          .where((p) => isOuterBorderRole(p.role))
          .length;
      expect(parts.length, lessThanOrEqualTo(stockCount), reason: label);
      for (final side in [
        BlowoutSide.top,
        BlowoutSide.bottom,
        BlowoutSide.left,
        BlowoutSide.right,
      ]) {
        final intervals = edgeIntervals(updated, side, true);
        final minimum = math.max(
          2,
          ((intervals.last.$2 - intervals.first.$1) / (result.bedSizeMm - 4))
              .ceil(),
        );
        expect(
          intervals.length,
          minimum,
          reason: '$label ${side.name} minimal pieces',
        );
      }
      expect(
        borderVolume(updated),
        // CAD seam-coordinate rounding is proportional to the source inventory,
        // which is unchanged even when several sources become one output piece.
        closeTo(borderVolume(stock), stockCount * .02),
        reason: '$label material conservation',
      );
      for (final piece in parts) {
        final mesh = updated.meshes[piece.meshKey]!;
        expect(
          meshEdgeDiagnostics(mesh.triangles).isClosedAndOriented,
          isTrue,
          reason: label,
        );
        expect(
          mesh.widthMm,
          lessThanOrEqualTo(result.bedSizeMm),
          reason: label,
        );
        expect(
          mesh.depthMm,
          lessThanOrEqualTo(result.bedSizeMm),
          reason: label,
        );
      }
      for (final z in [.5, 6.0]) {
        final before = borderSection(stock, z),
            after = borderSection(updated, z);
        final pw = updated.panelWidthMm, ph = updated.panelHeightMm;
        final left = -(cfg.effectiveBorderWidthMm + cfg.gridThicknessMm / 2),
            top = -(cfg.effectiveBorderHeightMm + cfg.gridThicknessMm);
        if (z == .5) {
          for (final side in [
            BlowoutSide.top,
            BlowoutSide.bottom,
            BlowoutSide.left,
            BlowoutSide.right,
          ]) {
            for (final joint in joints(edgeIntervals(updated, side, false))) {
              final point = switch (side) {
                BlowoutSide.top => Offset(joint, top + 3),
                BlowoutSide.bottom => Offset(joint, ph - top - 3),
                BlowoutSide.left => Offset(left + 3, joint),
                _ => Offset(pw - left - 3, joint),
              };
              expect(
                after.contains(point),
                isTrue,
                reason: '$label no solid border over $side joint $joint',
              );
            }
          }
        }
        for (final inset in [1.23, 3.23, 5.23]) {
          for (var x = left + .37; x < pw - left; x += 2.71) {
            for (final y in [top + inset, ph - top - inset]) {
              final p = Offset(x, y);
              expect(
                after.contains(p),
                before.contains(p),
                reason: '$label socket at $p z=$z',
              );
            }
          }
          for (var y = top + .37; y < ph - top; y += 3.17) {
            for (final x in [left + inset, pw - left - inset]) {
              final p = Offset(x, y);
              expect(
                after.contains(p),
                before.contains(p),
                reason: '$label socket at $p z=$z',
              );
            }
          }
        }
      }
      if (sample) {
        verifyBambuStudio3mf(
          bytes: result.bytes,
          expectedBedMm: result.bedSizeMm,
          expectedMinPlates: 1,
          forbiddenDiscIds: MakerWorldProfileSpec.forConfig(cfg)
              .discPlaceholderIds,
          caseName: label,
        );
        File('/tmp/kmk_staggered_${w}x$h.3mf').writeAsBytesSync(result.bytes);
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
