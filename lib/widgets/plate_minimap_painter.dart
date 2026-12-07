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
/// all other parts on the plate and drawing a target glow + callout box.
class PlateMiniMapPainter extends CustomPainter {
  final BuildPlatePlan plate;
  final Map<String, Mesh3D> meshes;
  final double bedSizeMm;
  final double edgeMarginMm;
  final int? highlightItemIndex;
  final int? highlightComponentIndex;
  final Set<int>? highlightItemIndices;

  PlateMiniMapPainter({
    required this.plate,
    required this.meshes,
    required this.bedSizeMm,
    this.edgeMarginMm = 12.0,
    this.highlightItemIndex,
    this.highlightComponentIndex,
    this.highlightItemIndices,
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

    final normalFill = Paint()
      ..color = drawCol.withValues(alpha: _hasHighlight ? 0.24 : 0.92)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final normalEdge = Paint()
      ..color = Colors.white
          .withValues(alpha: _hasHighlight ? 0.07 : (lum < 0.08 ? 0.22 : 0.10))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.4
      ..isAntiAlias = true;

    final hiFill = Paint()
      ..color = const Color(0xFFFFD166)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final hiGlow = Paint()
      ..color = const Color(0xFFFFD166).withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4)
      ..isAntiAlias = true;
    final hiEdge = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..isAntiAlias = true;

    Path buildRangePath(
      PlacedPlateItem item,
      Mesh3D mesh,
      int startTri,
      int endTri,
      Rect? Function(Rect?)? trackBounds,
    ) {
      final rad = item.rotZDeg * math.pi / 180.0;
      final cosA = math.cos(rad);
      final sinA = math.sin(rad);
      final path = Path();
      final verts = mesh.vertices;
      var minPx = double.infinity;
      var maxPx = double.negativeInfinity;
      var minPy = double.infinity;
      var maxPy = double.negativeInfinity;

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

        if (trackBounds != null) {
          if (ax < minPx) minPx = ax;
          if (ax > maxPx) maxPx = ax;
          if (bx < minPx) minPx = bx;
          if (bx > maxPx) maxPx = bx;
          if (cx < minPx) minPx = cx;
          if (cx > maxPx) maxPx = cx;
          if (ay < minPy) minPy = ay;
          if (ay > maxPy) maxPy = ay;
          if (by < minPy) minPy = by;
          if (by > maxPy) maxPy = by;
          if (cy < minPy) minPy = cy;
          if (cy > maxPy) maxPy = cy;
        }

        path
          ..moveTo(ax, ay)
          ..lineTo(bx, by)
          ..lineTo(cx, cy)
          ..close();
      }
      if (trackBounds != null && minPx.isFinite) {
        trackBounds(Rect.fromLTRB(minPx, minPy, maxPx, maxPy));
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
    final highlightedDraws = <({Path path, Rect? bounds})>[];
    for (var i = 0; i < plate.items.length; i++) {
      final item = plate.items[i];
      final mesh = meshes[item.meshKey];
      if (mesh == null || mesh.isEmpty) continue;

      final hi = isItemHighlighted(i);
      if (!hi) {
        final p = buildRangePath(item, mesh, 0, mesh.triangles.length, null);
        canvas.drawPath(p, normalFill);
        canvas.drawPath(p, normalEdge);
      } else if (highlightComponentIndex != null &&
          i == highlightItemIndex &&
          mesh.componentSlices.length > 1) {
        for (final slice in mesh.componentSlices) {
          final start = slice.triStart.clamp(0, mesh.triangles.length);
          final end =
              (slice.triStart + slice.triCount).clamp(start, mesh.triangles.length);
          if (slice.componentIndex == highlightComponentIndex) {
            Rect? b;
            final p = buildRangePath(item, mesh, start, end, (r) => b = r);
            highlightedDraws.add((path: p, bounds: b));
          } else {
            final p = buildRangePath(item, mesh, start, end, null);
            canvas.drawPath(p, normalFill);
            canvas.drawPath(p, normalEdge);
          }
        }
      } else {
        Rect? b;
        final p =
            buildRangePath(item, mesh, 0, mesh.triangles.length, (r) => b = r);
        highlightedDraws.add((path: p, bounds: b));
      }
    }

    // Pass 2: Draw highlighted target piece(s) on top with glow + target frame.
    for (final hd in highlightedDraws) {
      canvas.drawPath(hd.path, hiGlow);
      canvas.drawPath(hd.path, hiFill);
      canvas.drawPath(hd.path, hiEdge);
      if (hd.bounds != null) {
        final inflated = hd.bounds!.inflate(5.0);
        final clamped = Rect.fromLTRB(
          inflated.left.clamp(ox + 2, ox + side - 2),
          inflated.top.clamp(oy + 2, oy + side - 2),
          inflated.right.clamp(ox + 2, ox + side - 2),
          inflated.bottom.clamp(oy + 2, oy + side - 2),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(clamped, const Radius.circular(4)),
          Paint()
            ..color = const Color(0xFFFFD166).withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    }

    canvas.restore();

    // Outer plate border
    canvas.drawRRect(
      bedRRect,
      Paint()
        ..color = _hasHighlight
            ? const Color(0xFFD99B5E).withValues(alpha: 0.65)
            : Colors.white24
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
      old.highlightItemIndices != highlightItemIndices;
}
