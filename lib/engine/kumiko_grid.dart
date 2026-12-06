import 'dart:math' as math;
import 'dart:ui';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';

/// How a cell relates to a full equilateral triangle:
/// - [full]: complete equilateral triangle
/// - [leftHalf]: canonical u <= 125 half (30-60-90 right triangle)
/// - [rightHalf]: canonical u >= 125 half (30-60-90 right triangle)
enum CellHalfKind { full, leftHalf, rightHalf }

/// A single triangle (full or half) cell inside the rectangular Kumiko grid.
/// Coordinates are in millimeters inside the inner grid rectangle:
///   x in [0, W * pitch * sqrt(3)/2]
///   y in [0, H * pitch]
class KumikoGridCell {
  final String key;
  final int col; // 0 .. W-1
  final int rowIndex; // 0 .. 2*H (including top half=0, bottom half=2*H)
  final bool pointsRight; // true: vertical base on left (col*dx), apex on right
  final CellHalfKind halfKind;

  /// Virtual full equilateral triangle vertices in inner-grid mm:
  /// v0 = canonical (0,0), v1 = canonical (250,0), v2 = canonical (125,216.506)
  final Offset fullV0;
  final Offset fullV1;
  final Offset fullV2;

  /// Actual visible triangle vertices in inner-grid mm (3 points for both full & half!)
  final List<Offset> outlineVertices;

  /// Centroid of the visible triangle in inner-grid mm
  final Offset centroid;

  /// Axis-aligned bounding box in inner-grid mm
  final Rect bounds;

  const KumikoGridCell({
    required this.key,
    required this.col,
    required this.rowIndex,
    required this.pointsRight,
    required this.halfKind,
    required this.fullV0,
    required this.fullV1,
    required this.fullV2,
    required this.outlineVertices,
    required this.centroid,
    required this.bounds,
  });

  bool get isHalf => halfKind != CellHalfKind.full;

  /// Maps canonical pattern coordinates (u in [0,250], v in [0,216.506])
  /// into inner-grid millimeter coordinates.
  Offset canonicalToGrid(double u, double v) {
    final s = u / kCanonicalPitch;
    final t = v / kCanonicalHeight;
    // Barycentric-style linear map:
    // (0,0) -> fullV0, (250,0) -> fullV1, (125, H) -> fullV2
    final basePt = Offset(
      fullV0.dx + (fullV1.dx - fullV0.dx) * s,
      fullV0.dy + (fullV1.dy - fullV0.dy) * s,
    );
    final midBase = Offset(
      (fullV0.dx + fullV1.dx) * 0.5,
      (fullV0.dy + fullV1.dy) * 0.5,
    );
    return Offset(
      basePt.dx + (fullV2.dx - midBase.dx) * t,
      basePt.dy + (fullV2.dy - midBase.dy) * t,
    );
  }

  bool containsPoint(Offset p) {
    if (!bounds.contains(p)) return false;
    return _pointInTriangle(
      p,
      outlineVertices[0],
      outlineVertices[1],
      outlineVertices[2],
    );
  }

  /// Returns the rotation step (0, 1, or 2) that points the canonical pattern
  /// apex `(125, 216.51)` toward the triangle corner closest to [innerGridMm]:
  /// - `0` -> points toward [fullV2]
  /// - `1` -> points toward [fullV0] (+120°)
  /// - `2` -> points toward [fullV1] (+240°)
  int rotationForPoint(Offset innerGridMm) {
    final d2 = (innerGridMm - fullV2).distanceSquared;
    final d0 = (innerGridMm - fullV0).distanceSquared;
    final d1 = (innerGridMm - fullV1).distanceSquared;
    if (d2 <= d0 && d2 <= d1) return 0;
    if (d0 <= d1) return 1;
    return 2;
  }

  /// Returns the triangle corner vertex that the pattern apex points toward
  /// for the given [rotationSteps] (0, 1, or 2).
  Offset cornerForRotation(int rotationSteps) {
    return switch (((rotationSteps % 3) + 3) % 3) {
      0 => fullV2,
      1 => fullV0,
      _ => fullV1,
    };
  }

  static bool _pointInTriangle(Offset p, Offset a, Offset b, Offset c) {
    final d1 = _sign(p, a, b);
    final d2 = _sign(p, b, c);
    final d3 = _sign(p, c, a);
    final hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0);
    final hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0);
    return !(hasNeg && hasPos);
  }

  static double _sign(Offset p1, Offset p2, Offset p3) {
    return (p1.dx - p3.dx) * (p2.dy - p3.dy) -
        (p2.dx - p3.dx) * (p1.dy - p3.dy);
  }
}

/// Complete rectangular Kumiko triangular grid with exact coordinates matching
/// both kumikodesigner.com and Paper View's Frame Reference Generator.
class KumikoGrid {
  final PanelConfig config;
  final double colWidthMm; // pitch * sqrt(3) / 2
  final double innerWidthMm; // W * colWidthMm
  final double innerHeightMm; // H * pitch
  final List<KumikoGridCell> cells;
  final Map<String, KumikoGridCell> cellByKey;

  KumikoGrid._({
    required this.config,
    required this.colWidthMm,
    required this.innerWidthMm,
    required this.innerHeightMm,
    required this.cells,
    required this.cellByKey,
  });

  factory KumikoGrid.fromConfig(PanelConfig config) {
    final w = config.widthTriangles;
    final h = config.heightTriangles;
    final p = config.pitchMm;
    final dx = p * math.sqrt(3) / 2.0;
    final cells = <KumikoGridCell>[];

    for (var c = 0; c < w; c++) {
      final x0 = c * dx;
      final x1 = (c + 1) * dx;
      final evenCol = c % 2 == 0;
      var rowIdx = 0;

      if (evenCol) {
        // 1) Top half-triangle: virtual right-pointing triangle centered at y=0
        //    base on x0 from y=-p/2 to y=+p/2, apex at (x1, 0)
        //    canonical (0,0)=(x0, +p/2), (250,0)=(x0, -p/2), (125,H)=(x1, 0)
        //    Visible y>=0 corresponds to u in [0, 125] => CellHalfKind.leftHalf
        cells.add(_makeCell(
          key: 'c${c}_top',
          col: c,
          rowIndex: rowIdx++,
          pointsRight: true,
          halfKind: CellHalfKind.leftHalf,
          fullV0: Offset(x0, p * 0.5),
          fullV1: Offset(x0, -p * 0.5),
          fullV2: Offset(x1, 0.0),
          outline: [Offset(x0, 0.0), Offset(x1, 0.0), Offset(x0, p * 0.5)],
        ));

        // 2) Full triangles alternating LEFT-pointing and RIGHT-pointing:
        //    Left-pointing at y in [r*p, (r+1)*p] (r = 0..h-1)
        //    Right-pointing at y in [(r+0.5)*p, (r+1.5)*p] (r = 0..h-2)
        for (var r = 0; r < h; r++) {
          // Left-pointing full triangle
          final yTop = r * p;
          final yBot = (r + 1) * p;
          final yMid = yTop + p * 0.5;
          cells.add(_makeCell(
            key: 'c${c}_L$r',
            col: c,
            rowIndex: rowIdx++,
            pointsRight: false,
            halfKind: CellHalfKind.full,
            fullV0: Offset(x1, yTop),
            fullV1: Offset(x1, yBot),
            fullV2: Offset(x0, yMid),
            outline: [Offset(x1, yTop), Offset(x1, yBot), Offset(x0, yMid)],
          ));

          if (r < h - 1) {
            // Right-pointing full triangle
            final ryTop = (r + 0.5) * p;
            final ryBot = (r + 1.5) * p;
            final ryMid = (r + 1) * p;
            cells.add(_makeCell(
              key: 'c${c}_R$r',
              col: c,
              rowIndex: rowIdx++,
              pointsRight: true,
              halfKind: CellHalfKind.full,
              fullV0: Offset(x0, ryBot),
              fullV1: Offset(x0, ryTop),
              fullV2: Offset(x1, ryMid),
              outline: [
                Offset(x0, ryBot),
                Offset(x0, ryTop),
                Offset(x1, ryMid),
              ],
            ));
          }
        }

        // 3) Bottom half-triangle: virtual right-pointing centered at y = h*p
        //    canonical (0,0)=(x0, hp+p/2), (250,0)=(x0, hp-p/2), (125,H)=(x1, hp)
        //    Visible y<=hp corresponds to u in [125, 250] => CellHalfKind.rightHalf
        final yEnd = h * p;
        cells.add(_makeCell(
          key: 'c${c}_bot',
          col: c,
          rowIndex: rowIdx++,
          pointsRight: true,
          halfKind: CellHalfKind.rightHalf,
          fullV0: Offset(x0, yEnd + p * 0.5),
          fullV1: Offset(x0, yEnd - p * 0.5),
          fullV2: Offset(x1, yEnd),
          outline: [
            Offset(x0, yEnd - p * 0.5),
            Offset(x0, yEnd),
            Offset(x1, yEnd),
          ],
        ));
      } else {
        // Odd column: mirrored horizontally relative to even column!
        // 1) Top half-triangle: virtual LEFT-pointing centered at y=0
        //    canonical (0,0)=(x1, -p/2), (250,0)=(x1, +p/2), (125,H)=(x0, 0)
        //    Visible y>=0 corresponds to u in [125, 250] => CellHalfKind.rightHalf
        cells.add(_makeCell(
          key: 'c${c}_top',
          col: c,
          rowIndex: rowIdx++,
          pointsRight: false,
          halfKind: CellHalfKind.rightHalf,
          fullV0: Offset(x1, -p * 0.5),
          fullV1: Offset(x1, p * 0.5),
          fullV2: Offset(x0, 0.0),
          outline: [Offset(x0, 0.0), Offset(x1, 0.0), Offset(x1, p * 0.5)],
        ));

        // 2) Full triangles alternating RIGHT-pointing and LEFT-pointing:
        for (var r = 0; r < h; r++) {
          final yTop = r * p;
          final yBot = (r + 1) * p;
          final yMid = yTop + p * 0.5;
          cells.add(_makeCell(
            key: 'c${c}_R$r',
            col: c,
            rowIndex: rowIdx++,
            pointsRight: true,
            halfKind: CellHalfKind.full,
            fullV0: Offset(x0, yBot),
            fullV1: Offset(x0, yTop),
            fullV2: Offset(x1, yMid),
            outline: [Offset(x0, yBot), Offset(x0, yTop), Offset(x1, yMid)],
          ));

          if (r < h - 1) {
            final lyTop = (r + 0.5) * p;
            final lyBot = (r + 1.5) * p;
            final lyMid = (r + 1) * p;
            cells.add(_makeCell(
              key: 'c${c}_L$r',
              col: c,
              rowIndex: rowIdx++,
              pointsRight: false,
              halfKind: CellHalfKind.full,
              fullV0: Offset(x1, lyTop),
              fullV1: Offset(x1, lyBot),
              fullV2: Offset(x0, lyMid),
              outline: [
                Offset(x1, lyTop),
                Offset(x1, lyBot),
                Offset(x0, lyMid),
              ],
            ));
          }
        }

        // 3) Bottom half-triangle: virtual LEFT-pointing centered at y = h*p
        //    canonical (0,0)=(x1, hp-p/2), (250,0)=(x1, hp+p/2), (125,H)=(x0, hp)
        //    Visible y<=hp corresponds to u in [0, 125] => CellHalfKind.leftHalf
        final yEnd = h * p;
        cells.add(_makeCell(
          key: 'c${c}_bot',
          col: c,
          rowIndex: rowIdx++,
          pointsRight: false,
          halfKind: CellHalfKind.leftHalf,
          fullV0: Offset(x1, yEnd - p * 0.5),
          fullV1: Offset(x1, yEnd + p * 0.5),
          fullV2: Offset(x0, yEnd),
          outline: [
            Offset(x0, yEnd),
            Offset(x1, yEnd),
            Offset(x1, yEnd - p * 0.5),
          ],
        ));
      }
    }

    return KumikoGrid._(
      config: config,
      colWidthMm: dx,
      innerWidthMm: w * dx,
      innerHeightMm: h * p,
      cells: cells,
      cellByKey: {for (final c in cells) c.key: c},
    );
  }

  static KumikoGridCell _makeCell({
    required String key,
    required int col,
    required int rowIndex,
    required bool pointsRight,
    required CellHalfKind halfKind,
    required Offset fullV0,
    required Offset fullV1,
    required Offset fullV2,
    required List<Offset> outline,
  }) {
    final cx = (outline[0].dx + outline[1].dx + outline[2].dx) / 3.0;
    final cy = (outline[0].dy + outline[1].dy + outline[2].dy) / 3.0;
    final minX = math.min(outline[0].dx, math.min(outline[1].dx, outline[2].dx));
    final maxX = math.max(outline[0].dx, math.max(outline[1].dx, outline[2].dx));
    final minY = math.min(outline[0].dy, math.min(outline[1].dy, outline[2].dy));
    final maxY = math.max(outline[0].dy, math.max(outline[1].dy, outline[2].dy));
    return KumikoGridCell(
      key: key,
      col: col,
      rowIndex: rowIndex,
      pointsRight: pointsRight,
      halfKind: halfKind,
      fullV0: fullV0,
      fullV1: fullV1,
      fullV2: fullV2,
      outlineVertices: outline,
      centroid: Offset(cx, cy),
      bounds: Rect.fromLTRB(minX, minY, maxX, maxY),
    );
  }

  KumikoGridCell? hitTest(Offset innerGridMm) {
    if (innerGridMm.dx < 0 ||
        innerGridMm.dx > innerWidthMm ||
        innerGridMm.dy < 0 ||
        innerGridMm.dy > innerHeightMm) {
      return null;
    }
    final approxCol = (innerGridMm.dx / colWidthMm).floor().clamp(
      0,
      config.widthTriangles - 1,
    );
    // Check approxCol and adjacent columns in case of floating-point edge
    for (final c in [approxCol, approxCol - 1, approxCol + 1]) {
      if (c < 0 || c >= config.widthTriangles) continue;
      final start = c * (2 * config.heightTriangles + 1);
      final end = math.min(cells.length, start + 2 * config.heightTriangles + 1);
      for (var i = start; i < end; i++) {
        if (cells[i].containsPoint(innerGridMm)) {
          return cells[i];
        }
      }
    }
    return null;
  }

  /// Finds cells symmetric to [source] under horizontal, vertical, or 4-way mirror,
  /// along with the correspondingly mirrored click point so corner-based
  /// orientations stay perfectly symmetric!
  List<({KumikoGridCell cell, Offset mirroredPoint})> symmetricTargets(
    KumikoGridCell source,
    Offset clickMm, {
    bool mirrorHorizontal = false,
    bool mirrorVertical = false,
  }) {
    final results = <String, ({KumikoGridCell cell, Offset mirroredPoint})>{
      source.key: (cell: source, mirroredPoint: clickMm),
    };
    final candidates = <({Offset probe, Offset mirroredClick})>[];
    if (mirrorHorizontal) {
      candidates.add((
        probe: Offset(innerWidthMm - source.centroid.dx, source.centroid.dy),
        mirroredClick: Offset(innerWidthMm - clickMm.dx, clickMm.dy),
      ));
    }
    if (mirrorVertical) {
      candidates.add((
        probe: Offset(source.centroid.dx, innerHeightMm - source.centroid.dy),
        mirroredClick: Offset(clickMm.dx, innerHeightMm - clickMm.dy),
      ));
    }
    if (mirrorHorizontal && mirrorVertical) {
      candidates.add((
        probe: Offset(
          innerWidthMm - source.centroid.dx,
          innerHeightMm - source.centroid.dy,
        ),
        mirroredClick: Offset(
          innerWidthMm - clickMm.dx,
          innerHeightMm - clickMm.dy,
        ),
      ));
    }
    for (final c in candidates) {
      final hit = hitTest(c.probe);
      if (hit != null && !results.containsKey(hit.key)) {
        results[hit.key] = (cell: hit, mirroredPoint: c.mirroredClick);
      }
    }
    return results.values.toList();
  }

  /// Finds cells symmetric to [source] under horizontal, vertical, or 4-way mirror.
  List<KumikoGridCell> symmetricCells(
    KumikoGridCell source, {
    bool mirrorHorizontal = false,
    bool mirrorVertical = false,
  }) {
    return symmetricTargets(
      source,
      source.centroid,
      mirrorHorizontal: mirrorHorizontal,
      mirrorVertical: mirrorVertical,
    ).map((e) => e.cell).toList();
  }

  /// Transforms a canonical pattern's piece polygons by [rotationSteps] (0/1/2 * 120°)
  /// and [mirrored], and if [halfKind] != full, clips cleanly against the half-plane
  /// u <= 125 (leftHalf) or u >= 125 (rightHalf) in canonical space!
  static List<({String pieceId, List<Offset> points})> transformedCanonicalPieces(
    KumikoPatternDef pattern, {
    required int rotationSteps,
    required bool mirrored,
    required CellHalfKind halfKind,
    double? clipInsetCanonical,
  }) {
    const cx = kCanonicalPitch * 0.5; // 125.0
    const cy = kCanonicalHeight / 3.0; // 72.1687836...
    final rad = (rotationSteps % 3) * (2.0 * math.pi / 3.0);
    final cosA = math.cos(rad);
    final sinA = math.sin(rad);

    final out = <({String pieceId, List<Offset> points})>[];

    for (final piece in pattern.pieces) {
      var pts = <Offset>[];
      for (final p in piece.points) {
        var x = p.x;
        var y = p.y;
        if (mirrored) {
          x = kCanonicalPitch - x;
        }
        if (rotationSteps % 3 != 0) {
          final dx = x - cx;
          final dy = y - cy;
          x = cx + dx * cosA - dy * sinA;
          y = cy + dx * sinA + dy * cosA;
        }
        pts.add(Offset(x, y));
      }

      if (halfKind == CellHalfKind.leftHalf) {
        final cutX = cx - (clipInsetCanonical ?? 0.0);
        pts = clipPolygonHalfPlane(pts, (pt) => pt.dx <= cutX, (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        });
      } else if (halfKind == CellHalfKind.rightHalf) {
        final cutX = cx + (clipInsetCanonical ?? 0.0);
        pts = clipPolygonHalfPlane(pts, (pt) => pt.dx >= cutX, (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        });
      }

      if (pts.length >= 3 && polygonSignedArea(pts).abs() > 0.5) {
        // Normalize winding to CCW (positive signed area in standard math coords)
        if (polygonSignedArea(pts) < 0) {
          pts = pts.reversed.toList();
        }
        out.add((pieceId: piece.pieceId, points: pts));
      }
    }
    return out;
  }

  /// Sutherland-Hodgman single half-plane polygon clipper.
  static List<Offset> clipPolygonHalfPlane(
    List<Offset> poly,
    bool Function(Offset) inside,
    Offset Function(Offset, Offset) intersect,
  ) {
    if (poly.isEmpty) return const [];
    final out = <Offset>[];
    var prev = poly.last;
    var prevInside = inside(prev);
    for (final curr in poly) {
      final currInside = inside(curr);
      if (currInside) {
        if (!prevInside) {
          out.add(intersect(prev, curr));
        }
        out.add(curr);
      } else if (prevInside) {
        out.add(intersect(prev, curr));
      }
      prev = curr;
      prevInside = currInside;
    }
    return out;
  }

  static double polygonSignedArea(List<Offset> pts) {
    var area = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      area += (a.dx * b.dy - b.dx * a.dy);
    }
    return area * 0.5;
  }
}
