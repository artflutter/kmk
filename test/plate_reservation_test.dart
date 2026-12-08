import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/plate_packer.dart';

void main() {
  test(
    'fixed tower space survives sparse-bed centering, repetition and repair',
    () async {
      const reserved = Rect.fromLTWH(130, 80, 48, 98);
      final prototype = PackPrototype(
        key: 'reservation-rectangle',
        label: 'Rectangle',
        categoryTag: 'test',
        centeredVerts: const [
          Vec3(-50, -20, 0),
          Vec3(50, -20, 0),
          Vec3(50, 20, 0),
          Vec3(-50, 20, 0),
        ],
        triangles: const [Tri3(0, 1, 2), Tri3(0, 2, 3)],
        widthMm: 100,
        depthMm: 40,
        allowExtendedAngles: false,
      );
      for (final quantity in [1, 8]) {
        final demands = [
          PackDemand(prototype: prototype, payload: 'part', quantity: quantity),
        ];
        for (final beds in [
          HighDensityPlatePacker.packAll(
            demands: demands,
            bedSizeMm: 180,
            reservedRegions: const [reserved],
          ),
          await HighDensityPlatePacker.packAllAsync(
            demands: demands,
            bedSizeMm: 180,
            reservedRegions: const [reserved],
          ),
        ]) {
          final parts = beds.expand((b) => b.placements).toList();
          expect(parts.length, quantity);
          for (final p in parts) {
            final rad = p.rotZDeg * math.pi / 180;
            final bounds = Rect.fromCenter(
              center: Offset(p.centerXMm, p.centerYMm),
              width: 100 * math.cos(rad).abs() + 40 * math.sin(rad).abs(),
              height: 100 * math.sin(rad).abs() + 40 * math.cos(rad).abs(),
            );
            expect(
              bounds.overlaps(reserved),
              isFalse,
              reason: '$bounds entered $reserved',
            );
          }
        }
      }
    },
  );
}
