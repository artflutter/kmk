import 'package:flutter/material.dart';
import '../data/kumiko_patterns.dart';
import '../engine/kumiko_grid.dart';

class KumikoPatternThumbnail extends StatelessWidget {
  final KumikoPatternDef pattern;
  final Color insertColor;
  final Color frameColor;
  final Color bgColor;
  final double size;
  final int rotationSteps;
  final bool mirrored;

  const KumikoPatternThumbnail({
    super.key,
    required this.pattern,
    this.insertColor = const Color(0xFFD3B7A7),
    this.frameColor = const Color(0xFF7B6554),
    this.bgColor = const Color(0xFF1E1C1B),
    this.size = 64,
    this.rotationSteps = 0,
    this.mirrored = false,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size * (kCanonicalHeight / kCanonicalPitch)),
      painter: _PatternThumbPainter(
        pattern: pattern,
        insertColor: insertColor,
        frameColor: frameColor,
        bgColor: bgColor,
        rotationSteps: rotationSteps,
        mirrored: mirrored,
      ),
    );
  }
}

class _PatternThumbPainter extends CustomPainter {
  final KumikoPatternDef pattern;
  final Color insertColor;
  final Color frameColor;
  final Color bgColor;
  final int rotationSteps;
  final bool mirrored;

  _PatternThumbPainter({
    required this.pattern,
    required this.insertColor,
    required this.frameColor,
    required this.bgColor,
    required this.rotationSteps,
    required this.mirrored,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / kCanonicalPitch;
    final sy = size.height / kCanonicalHeight;
    final scale = sx < sy ? sx : sy;
    final dx = (size.width - kCanonicalPitch * scale) * 0.5;
    final dy = (size.height - kCanonicalHeight * scale) * 0.5;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    // Outer frame triangle
    final outer = Path()
      ..moveTo(0, 0)
      ..lineTo(kCanonicalPitch, 0)
      ..lineTo(kCanonicalPitch * 0.5, kCanonicalHeight)
      ..close();
    canvas.drawPath(outer, Paint()..color = frameColor);

    // Inner cavity background
    final inner = Path()
      ..moveTo(25.98, 15.0)
      ..lineTo(224.02, 15.0)
      ..lineTo(125.0, 186.51)
      ..close();
    canvas.drawPath(inner, Paint()..color = bgColor);

    if (!pattern.isEmpty) {
      canvas.save();
      canvas.clipPath(inner);
      final pieces = KumikoGrid.transformedCanonicalPieces(
        pattern,
        rotationSteps: rotationSteps,
        mirrored: mirrored,
        halfKind: CellHalfKind.full,
      );
      final paint = Paint()
        ..color = insertColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      for (final pc in pieces) {
        if (pc.points.length < 3) continue;
        final path = Path()..moveTo(pc.points.first.dx, pc.points.first.dy);
        for (var i = 1; i < pc.points.length; i++) {
          path.lineTo(pc.points[i].dx, pc.points[i].dy);
        }
        path.close();
        canvas.drawPath(path, paint);
      }
      canvas.restore();
    } else {
      // Subtle diagonal slash for Empty
      final emptyPaint = Paint()
        ..color = Colors.white24
        ..strokeWidth = 6
        ..style = PaintingStyle.stroke;
      canvas.drawLine(const Offset(80, 45), const Offset(170, 115), emptyPaint);
      canvas.drawLine(const Offset(170, 45), const Offset(80, 115), emptyPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PatternThumbPainter old) =>
      old.pattern.id != pattern.id ||
      old.insertColor != insertColor ||
      old.frameColor != frameColor ||
      old.bgColor != bgColor ||
      old.rotationSteps != rotationSteps ||
      old.mirrored != mirrored;
}
