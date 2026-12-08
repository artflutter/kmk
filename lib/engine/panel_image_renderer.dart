import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';

/// Renders a high-DPI PNG image of a Kumiko panel design offscreen so users
/// can upload & archive rendered panels in their Supabase Storage bucket!
class KumikoPanelImageRenderer {
  static Future<Uint8List> renderPng({
    required KumikoGrid grid,
    required Map<String, TriangleCellDesign> cells,
    bool backlightPreview = false,
    int maxDimensionPx = 1400,
  }) async {
    final cfg = grid.config;
    final totalW = math.max(1.0, cfg.totalWidthMm);
    final totalH = math.max(1.0, cfg.totalHeightMm);
    const padPx = 44.0;

    final maxSide = math.max(totalW, totalH);
    final scale = (maxDimensionPx - padPx * 2) / maxSide;
    final imgW = (totalW * scale + padPx * 2).round().clamp(240, maxDimensionPx);
    final imgH = (totalH * scale + padPx * 2).round().clamp(240, maxDimensionPx);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
    );

    // Rich dark gallery backdrop
    canvas.drawRect(
      Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      Paint()..color = const Color(0xFF161413),
    );

    final ox = (imgW - totalW * scale) * 0.5;
    final oy = (imgH - totalH * scale) * 0.5;

    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale, scale);

    final outerRect = Rect.fromLTWH(0, 0, totalW, totalH);
    if (backlightPreview) {
      canvas.drawRect(
        outerRect.inflate(6),
        Paint()
          ..color = const Color(0xFFFFD89B).withValues(alpha: 0.45)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      );
    } else {
      canvas.drawRect(
        outerRect.shift(const Offset(3, 5)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.5)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
      );
    }

    // 1. Outer Border
    canvas.drawRect(outerRect, Paint()..color = cfg.borderColor);

    // 2. Inner Grid Frame Base
    final innerOffsetX = cfg.effectiveBorderWidthMm + cfg.gridThicknessMm * 0.5;
    final innerOffsetY = cfg.effectiveBorderHeightMm + cfg.gridThicknessMm;
    final frameRect = Rect.fromLTWH(
      cfg.effectiveBorderWidthMm,
      cfg.effectiveBorderHeightMm,
      totalW - 2 * cfg.effectiveBorderWidthMm,
      totalH - 2 * cfg.effectiveBorderHeightMm,
    );
    canvas.drawRect(frameRect, Paint()..color = cfg.frameColor);

    canvas.save();
    canvas.translate(innerOffsetX, innerOffsetY);
    canvas.clipRect(Rect.fromLTWH(0, 0, grid.innerWidthMm, grid.innerHeightMm));

    for (final cell in grid.cells) {
      final design = cells[cell.key];
      final backgroundColor = cfg.integrateBackgroundTriangles
          ? cfg.frameColor
          : (design?.bgColor ?? cfg.defaultBgColor);
      final bgCol = backlightPreview
          ? Color.lerp(backgroundColor, const Color(0xFFFFF1D0), 0.72)!
          : backgroundColor;

      final triPath = Path()
        ..moveTo(cell.outlineVertices[0].dx, cell.outlineVertices[0].dy)
        ..lineTo(cell.outlineVertices[1].dx, cell.outlineVertices[1].dy)
        ..lineTo(cell.outlineVertices[2].dx, cell.outlineVertices[2].dy)
        ..close();

      canvas.drawPath(triPath, Paint()..color = bgCol);

      if (design != null && !design.isEmpty) {
        final pat = kKumikoPatternById[design.patternId];
        if (pat != null && !pat.isEmpty) {
          canvas.save();
          canvas.clipPath(triPath);
          final pieces = KumikoGrid.transformedCanonicalPieces(
            pat,
            rotationSteps: design.rotationSteps,
            mirrored: design.mirrored,
            halfKind: cell.halfKind,
          );
          final piecePaint = Paint()
            ..color = design.color
            ..style = PaintingStyle.fill
            ..isAntiAlias = true;
          for (final pc in pieces) {
            if (pc.points.length < 3) continue;
            final pPath = Path();
            final p0 = cell.canonicalToGrid(pc.points[0].dx, pc.points[0].dy);
            pPath.moveTo(p0.dx, p0.dy);
            for (var i = 1; i < pc.points.length; i++) {
              final pt = cell.canonicalToGrid(pc.points[i].dx, pc.points[i].dy);
              pPath.lineTo(pt.dx, pt.dy);
            }
            pPath.close();
            canvas.drawPath(pPath, piecePaint);
          }
          canvas.restore();
        }
      }
    }

    // Crisp lattice bars on top
    final gridPaint = Paint()
      ..color = cfg.frameColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = cfg.gridThicknessMm
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final cell in grid.cells) {
      final path = Path()
        ..moveTo(cell.outlineVertices[0].dx, cell.outlineVertices[0].dy)
        ..lineTo(cell.outlineVertices[1].dx, cell.outlineVertices[1].dy)
        ..lineTo(cell.outlineVertices[2].dx, cell.outlineVertices[2].dy)
        ..close();
      canvas.drawPath(path, gridPaint);
    }

    canvas.restore();
    canvas.restore();

    final picture = recorder.endRecording();
    final image = await picture.toImage(imgW, imgH);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();

    if (byteData == null) {
      throw StateError('Failed to encode rendered Kumiko panel PNG.');
    }
    return byteData.buffer.asUint8List();
  }
}
