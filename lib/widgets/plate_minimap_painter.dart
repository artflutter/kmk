import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../engine/mesh_builder.dart';
import '../engine/threemf_exporter.dart';

/// Top-down 2D build-plate preview painter shared between Step 3 (Export) and
/// Step 4 (Assembly Guide hover popovers & checklists).
///
/// Supports optional highlighting of a single packed item ([highlightItemIndex])
/// or even a single physical sub-component ([highlightComponentIndex]) inside a
/// multi-component assembly (such as Small Plate 11's 6-part bundle), dimming
/// all other parts on the plate and highlighting the target mesh directly.
class PlateMiniMapPainter extends CustomPainter {
  final BuildPlatePlan plate;
  final Map<String, Mesh3D> meshes;
  final double bedSizeMm;
  final double edgeMarginMm;
  final int? highlightItemIndex;
  final int? highlightComponentIndex;
  final Set<int>? highlightItemIndices;
  final double highlightIntensity;

  PlateMiniMapPainter({
    required this.plate,
    required this.meshes,
    required this.bedSizeMm,
    this.edgeMarginMm = 12.0,
    this.highlightItemIndex,
    this.highlightComponentIndex,
    this.highlightItemIndices,
    this.highlightIntensity = 1.0,
  });

  bool get _hasHighlight =>
      highlightItemIndex != null ||
      (highlightItemIndices != null && highlightItemIndices!.isNotEmpty);

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 4 || bedSizeMm <= 0) return;
    final ox = (size.width - side) * 0.5;
    final oy = (size.height - side) * 0.5;
    final scale = side / bedSizeMm;

    // PEI Build plate background
    final bedRect = Rect.fromLTWH(ox, oy, side, side);
    final bedRRect = RRect.fromRectAndRadius(bedRect, const Radius.circular(6));
    canvas.drawRRect(bedRRect, Paint()..color = const Color(0xFF171615));

    canvas.save();
    canvas.clipRRect(bedRRect);

    // 25mm grid lines
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 0.8;
    for (var mm = 25.0; mm < bedSizeMm; mm += 25.0) {
      final d = mm * scale;
      canvas.drawLine(Offset(ox + d, oy), Offset(ox + d, oy + side), gridPaint);
      canvas.drawLine(Offset(ox, oy + d), Offset(ox + side, oy + d), gridPaint);
    }

    // Safe edge keepout boundary (for insert plates)
    if (plate.category.contains('Insert')) {
      final marginPx = edgeMarginMm * scale;
      canvas.drawRect(
        Rect.fromLTWH(
          ox + marginPx,
          oy + marginPx,
          side - 2 * marginPx,
          side - 2 * marginPx,
        ),
        Paint()
          ..color = const Color(0xFFD99B5E).withValues(alpha: 0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    final baseCol = plate.filamentColor;
    final lum = baseCol.computeLuminance();
    final drawCol = lum < 0.04
        ? Color.lerp(baseCol, const Color(0xFF5A5A62), 0.55)!
        : baseCol;

    final hiAmt = _hasHighlight ? highlightIntensity.clamp(0.0, 1.0) : 0.0;
    final normalFillRatio = 0.92 + (0.28 - 0.92) * hiAmt;
    final baseNormalAlpha = lum < 0.08 ? 0.26 : 0.14;
    final normalEdgeAlpha = baseNormalAlpha + (0.12 - baseNormalAlpha) * hiAmt;

    final normalFill = Paint()
      ..color = Color.lerp(
        const Color(0xFF171615),
        drawCol,
        normalFillRatio,
      )!
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final normalOuterEdge = Paint()
      ..color = Colors.white.withValues(alpha: normalEdgeAlpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final unhighlightedTargetFill = Color.lerp(
      const Color(0xFF171615),
      drawCol,
      0.92,
    )!;
    final hiFill = Paint()
      ..color = Color.lerp(
        unhighlightedTargetFill,
        const Color(0xFFFFD166),
        hiAmt,
      )!
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final hiGlow = Paint()
      ..color = const Color(0xFFFFD166).withValues(alpha: 0.58 * hiAmt)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 + 2.5 * hiAmt
      ..strokeJoin = StrokeJoin.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4)
      ..isAntiAlias = true;
    final hiOuterEdge = Paint()
      ..color = Colors.white.withValues(alpha: 0.16 + 0.76 * hiAmt)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8 + 0.8 * hiAmt
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    Path buildRangePath(
      PlacedPlateItem item,
      Mesh3D mesh,
      int startTri,
      int endTri,
    ) {
      final rad = item.rotZDeg * math.pi / 180.0;
      final cosA = math.cos(rad);
      final sinA = math.sin(rad);
      final path = Path();
      final verts = mesh.vertices;

      for (var tIdx = startTri; tIdx < endTri; tIdx++) {
        final tri = mesh.triangles[tIdx];
        final a = verts[tri.v1];
        final b = verts[tri.v2];
        final c = verts[tri.v3];
        final ux = b.x - a.x;
        final uy = b.y - a.y;
        final uz = b.z - a.z;
        final vx = c.x - a.x;
        final vy = c.y - a.y;
        final vz = c.z - a.z;
        final nx = uy * vz - uz * vy;
        final ny = uz * vx - ux * vz;
        final nz = ux * vy - uy * vx;
        if (nz <= 1e-6) continue;
        final nLenSq = nx * nx + ny * ny + nz * nz;
        if (nz * nz < 0.15 * nLenSq) continue;

        final ax = ox + (item.xMm + a.x * cosA - a.y * sinA) * scale;
        final ay =
            oy + (bedSizeMm - (item.yMm + a.x * sinA + a.y * cosA)) * scale;
        final bx = ox + (item.xMm + b.x * cosA - b.y * sinA) * scale;
        final by =
            oy + (bedSizeMm - (item.yMm + b.x * sinA + b.y * cosA)) * scale;
        final cx = ox + (item.xMm + c.x * cosA - c.y * sinA) * scale;
        final cy =
            oy + (bedSizeMm - (item.yMm + c.x * sinA + c.y * cosA)) * scale;

        path
          ..moveTo(ax, ay)
          ..lineTo(bx, by)
          ..lineTo(cx, cy)
          ..close();
      }
      return path;
    }

    bool isItemHighlighted(int idx) {
      if (highlightItemIndex != null && idx == highlightItemIndex) return true;
      if (highlightItemIndices != null && highlightItemIndices!.contains(idx)) {
        return true;
      }
      return false;
    }

    // Pass 1: Draw all non-highlighted items (and non-highlighted sibling
    // components of a highlighted multi-component assembly).
    final highlightedPaths = <Path>[];
    for (var i = 0; i < plate.items.length; i++) {
      final item = plate.items[i];
      final mesh = meshes[item.meshKey];
      if (mesh == null || mesh.isEmpty) continue;

      final hi = isItemHighlighted(i);
      if (!hi) {
        final p = buildRangePath(item, mesh, 0, mesh.triangles.length);
        // Draw outer edge underneath opaque fill so internal mesh edges stay hidden
        canvas.drawPath(p, normalOuterEdge);
        canvas.drawPath(p, normalFill);
      } else if (highlightComponentIndex != null &&
          i == highlightItemIndex &&
          mesh.componentSlices.length > 1) {
        for (final slice in mesh.componentSlices) {
          final start = slice.triStart.clamp(0, mesh.triangles.length);
          final end =
              (slice.triStart + slice.triCount).clamp(start, mesh.triangles.length);
          if (slice.componentIndex == highlightComponentIndex) {
            highlightedPaths.add(buildRangePath(item, mesh, start, end));
          } else {
            final p = buildRangePath(item, mesh, start, end);
            canvas.drawPath(p, normalOuterEdge);
            canvas.drawPath(p, normalFill);
          }
        }
      } else {
        highlightedPaths
            .add(buildRangePath(item, mesh, 0, mesh.triangles.length));
      }
    }

    // Coloured fused backgrounds are part of their comb, with per-cell filament
    // colours. Draw their top surfaces over the frame-colour silhouette.
    for (var i = 0; i < plate.items.length; i++) {
      final item = plate.items[i];
      final mesh = meshes[item.meshKey];
      if (mesh == null) continue;
      final radians = item.rotZDeg * math.pi / 180;
      final c = math.cos(radians), s = math.sin(radians);
      for (final patch in mesh.colorPatches) {
        final path = Path();
        for (var j = 0; j < patch.polygon.length; j++) {
          final p = patch.polygon[j];
          final x = ox + (item.xMm + p.dx*c - p.dy*s) * scale;
          final y = oy + (bedSizeMm - item.yMm - p.dx*s - p.dy*c) * scale;
          if (j == 0) {
            path.moveTo(x, y);
          } else {
            path.lineTo(x, y);
          }
        }
        path.close();
        canvas.drawPath(path, Paint()..color = Color.lerp(
            const Color(0xFF171615), patch.color, normalFillRatio)!);
      }
    }

    // Pass 2: Highlight target piece(s) cleanly — glow & outer edge underneath,
    // opaque fill on top so ZERO internal triangle wireframe lines show!
    for (final path in highlightedPaths) {
      if (hiAmt > 0.02) {
        canvas.drawPath(path, hiGlow);
      }
      canvas.drawPath(path, hiOuterEdge);
      canvas.drawPath(path, hiFill);
    }

    canvas.restore();

    // Subtle outer plate border
    canvas.drawRRect(
      bedRRect,
      Paint()
        ..color = Colors.white24
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant PlateMiniMapPainter old) =>
      old.plate != plate ||
      old.meshes != meshes ||
      old.bedSizeMm != bedSizeMm ||
      old.edgeMarginMm != edgeMarginMm ||
      old.highlightItemIndex != highlightItemIndex ||
      old.highlightComponentIndex != highlightComponentIndex ||
      old.highlightItemIndices != highlightItemIndices ||
      old.highlightIntensity != highlightIntensity;
}
