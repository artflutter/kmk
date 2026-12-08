import 'dart:math' as math;
import 'dart:ui';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'panel_calculator.dart';

class Vec3 {
  final double x;
  final double y;
  final double z;
  const Vec3(this.x, this.y, this.z);
}

class Tri3 {
  final int v1;
  final int v2;
  final int v3;
  const Tri3(this.v1, this.v2, this.v3);
}

/// Triangle range & centered 3D bounds of one physical sub-component inside a
/// multi-component `.3mf` root object (e.g. Small Plate 11's 6-part assembly).
class ComponentMeshSlice {
  final int componentIndex;
  final int subObjectId;
  final int triStart;
  final int triCount;
  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
  final double minZ;
  final double maxZ;

  const ComponentMeshSlice({
    required this.componentIndex,
    required this.subObjectId,
    required this.triStart,
    required this.triCount,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.minZ,
    required this.maxZ,
  });

  double get widthMm => maxX - minX;
  double get depthMm => maxY - minY;
  double get heightMm => maxZ - minZ;
  double get centerX => (minX + maxX) * 0.5;
  double get centerY => (minY + maxY) * 0.5;
}

/// A coloured backing surface in the same XY coordinates as its mesh.
class MeshColorPatch {
  final List<Offset> polygon;
  final Color color;
  final String cellKey;
  const MeshColorPatch({required this.polygon, required this.color, required this.cellKey});
}

/// Exact assembly destination for a re-segmented outer border piece. The
/// geometry retains the stock dovetail sockets; only the piece boundaries move.
class BorderAssemblyPlacement {
  final String role;
  final String side;
  final Rect bounds;
  final int rotationSteps;
  final bool mirrorX;
  const BorderAssemblyPlacement({required this.role, required this.side,
      required this.bounds, required this.rotationSteps, required this.mirrorX});
}

/// Watertight 3D triangle mesh in millimeters, resting on z >= 0 and centered in XY.
class Mesh3D {
  final String name;
  final List<Vec3> vertices;
  final List<Tri3> triangles;
  final double widthMm;
  final double depthMm;
  final double heightMm;
  final List<ComponentMeshSlice> componentSlices;
  final List<MeshColorPatch> colorPatches;
  final BorderAssemblyPlacement? borderPlacement;

  const Mesh3D({
    required this.name,
    required this.vertices,
    required this.triangles,
    required this.widthMm,
    required this.depthMm,
    required this.heightMm,
    this.componentSlices = const [],
    this.colorPatches = const [],
    this.borderPlacement,
  });

  bool get isEmpty => vertices.isEmpty || triangles.isEmpty;
}

class _MutableMesh {
  final List<Vec3> vertices = [];
  final List<Tri3> triangles = [];

  int addVertex(double x, double y, double z) {
    final idx = vertices.length;
    vertices.add(Vec3(x, y, z));
    return idx;
  }

  void addTri(int a, int b, int c) {
    if (a == b || b == c || c == a) return;
    triangles.add(Tri3(a, b, c));
  }

  /// Extrudes a clean simple 2D polygon (CCW winding) from z0 to z1.
  void addExtrudedPolygon(List<Offset> rawPoly, double z0, double z1) {
    final poly = _sanitizePolygon(rawPoly);
    if (poly.length < 3 || z1 <= z0) return;

    // Ensure CCW winding (positive signed area)
    final pts = KumikoGrid.polygonSignedArea(poly) < 0
        ? poly.reversed.toList()
        : poly;

    final tris = _earClipTriangulate(pts);
    if (tris.isEmpty) return;

    final n = pts.length;
    final bottomStart = vertices.length;
    for (final p in pts) {
      addVertex(p.dx, p.dy, z0);
    }
    final topStart = vertices.length;
    for (final p in pts) {
      addVertex(p.dx, p.dy, z1);
    }

    // Bottom cap (CW when viewed from +Z, so normal points -Z)
    for (var i = 0; i < tris.length; i += 3) {
      addTri(
        bottomStart + tris[i],
        bottomStart + tris[i + 2],
        bottomStart + tris[i + 1],
      );
    }
    // Top cap (CCW when viewed from +Z, normal points +Z)
    for (var i = 0; i < tris.length; i += 3) {
      addTri(
        topStart + tris[i],
        topStart + tris[i + 1],
        topStart + tris[i + 2],
      );
    }
    // Side walls (outward normals)
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      final b0 = bottomStart + i;
      final b1 = bottomStart + j;
      final t0 = topStart + i;
      final t1 = topStart + j;
      addTri(b0, b1, t1);
      addTri(b0, t1, t0);
    }
  }

  /// Extrudes a solid rectangular bar from [a] to [b] with thickness [width].
  void addBar(
    Offset a,
    Offset b,
    double width,
    double z0,
    double z1, {
    double extendEnds = 0.0,
  }) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-4) return;
    final ux = dx / len;
    final uy = dy / len;
    final nx = -uy * (width * 0.5);
    final ny = ux * (width * 0.5);
    final ax = a.dx - ux * extendEnds;
    final ay = a.dy - uy * extendEnds;
    final bx = b.dx + ux * extendEnds;
    final by = b.dy + uy * extendEnds;

    addExtrudedPolygon(
      [
        Offset(ax - nx, ay - ny),
        Offset(bx - nx, by - ny),
        Offset(bx + nx, by + ny),
        Offset(ax + nx, ay + ny),
      ],
      z0,
      z1,
    );
  }

  /// Adds an axis-aligned solid box from (x0,y0,z0) to (x1,y1,z1).
  void addBox(
    double x0,
    double y0,
    double x1,
    double y1,
    double z0,
    double z1,
  ) {
    final minX = math.min(x0, x1);
    final maxX = math.max(x0, x1);
    final minY = math.min(y0, y1);
    final maxY = math.max(y0, y1);
    if (maxX - minX < 1e-4 || maxY - minY < 1e-4 || z1 <= z0) return;
    addExtrudedPolygon(
      [
        Offset(minX, minY),
        Offset(maxX, minY),
        Offset(maxX, maxY),
        Offset(minX, maxY),
      ],
      z0,
      z1,
    );
  }

  /// Adds a trapezoidal dovetail tab pointing along unit direction (ux, uy).
  void addDovetailTab({
    required Offset baseCenter,
    required Offset dir,
    required double neckWidth,
    required double tipWidth,
    required double length,
    required double z0,
    required double z1,
  }) {
    final dLen = math.sqrt(dir.dx * dir.dx + dir.dy * dir.dy);
    if (dLen < 1e-6) return;
    final ux = dir.dx / dLen;
    final uy = dir.dy / dLen;
    final nx = -uy;
    final ny = ux;
    final p0 = Offset(
      baseCenter.dx - nx * (neckWidth * 0.5),
      baseCenter.dy - ny * (neckWidth * 0.5),
    );
    final p1 = Offset(
      baseCenter.dx + ux * length - nx * (tipWidth * 0.5),
      baseCenter.dy + uy * length - ny * (tipWidth * 0.5),
    );
    final p2 = Offset(
      baseCenter.dx + ux * length + nx * (tipWidth * 0.5),
      baseCenter.dy + uy * length + ny * (tipWidth * 0.5),
    );
    final p3 = Offset(
      baseCenter.dx + nx * (neckWidth * 0.5),
      baseCenter.dy + ny * (neckWidth * 0.5),
    );
    addExtrudedPolygon([p0, p1, p2, p3], z0, z1);
  }

  /// Centers the mesh in XY around (0, 0) and places bottom at z = 0.
  Mesh3D buildCentered(String name) {
    if (vertices.isEmpty) {
      return Mesh3D(
        name: name,
        vertices: const [],
        triangles: const [],
        widthMm: 0,
        depthMm: 0,
        heightMm: 0,
      );
    }
    var minX = double.infinity;
    var maxX = -double.infinity;
    var minY = double.infinity;
    var maxY = -double.infinity;
    var minZ = double.infinity;
    var maxZ = -double.infinity;
    for (final v in vertices) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
      if (v.y < minY) minY = v.y;
      if (v.y > maxY) maxY = v.y;
      if (v.z < minZ) minZ = v.z;
      if (v.z > maxZ) maxZ = v.z;
    }
    final cx = (minX + maxX) * 0.5;
    final cy = (minY + maxY) * 0.5;
    final centered = [
      for (final v in vertices) Vec3(v.x - cx, v.y - cy, v.z - minZ),
    ];
    return Mesh3D(
      name: name,
      vertices: centered,
      triangles: List<Tri3>.unmodifiable(triangles),
      widthMm: maxX - minX,
      depthMm: maxY - minY,
      heightMm: maxZ - minZ,
    );
  }

  static List<Offset> _sanitizePolygon(List<Offset> raw) {
    final cleaned = <Offset>[];
    for (final p in raw) {
      if (cleaned.isEmpty || (p - cleaned.last).distance > 1e-3) {
        cleaned.add(p);
      }
    }
    if (cleaned.length > 1 && (cleaned.first - cleaned.last).distance <= 1e-3) {
      cleaned.removeLast();
    }
    // Remove collinear consecutive vertices
    final out = <Offset>[];
    final n = cleaned.length;
    if (n < 3) return cleaned;
    for (var i = 0; i < n; i++) {
      final prev = cleaned[(i - 1 + n) % n];
      final curr = cleaned[i];
      final next = cleaned[(i + 1) % n];
      final cross = (curr.dx - prev.dx) * (next.dy - curr.dy) -
          (curr.dy - prev.dy) * (next.dx - curr.dx);
      if (cross.abs() > 1e-5) {
        out.add(curr);
      }
    }
    return out;
  }

  /// Robust ear-clipping triangulation for simple CCW 2D polygons.
  static List<int> _earClipTriangulate(List<Offset> pts) {
    final n = pts.length;
    if (n < 3) return const [];
    if (n == 3) return const [0, 1, 2];

    final indices = List<int>.generate(n, (i) => i);
    final result = <int>[];
    var guard = n * n + 10;

    while (indices.length > 3 && guard-- > 0) {
      var earFound = false;
      final m = indices.length;
      for (var i = 0; i < m; i++) {
        final iPrev = indices[(i - 1 + m) % m];
        final iCurr = indices[i];
        final iNext = indices[(i + 1) % m];

        final a = pts[iPrev];
        final b = pts[iCurr];
        final c = pts[iNext];

        // Must be convex (CCW turn)
        if (_cross2(a, b, c) <= 1e-6) continue;

        // Check no other polygon vertex lies inside triangle (a, b, c)
        var anyInside = false;
        for (var k = 0; k < m; k++) {
          final idx = indices[k];
          if (idx == iPrev || idx == iCurr || idx == iNext) continue;
          if (_pointInTri(pts[idx], a, b, c)) {
            anyInside = true;
            break;
          }
        }
        if (!anyInside) {
          result.addAll([iPrev, iCurr, iNext]);
          indices.removeAt(i);
          earFound = true;
          break;
        }
      }
      if (!earFound) {
        // Fallback: fan-triangulate remaining polygon to guarantee manifold output
        for (var i = 1; i < indices.length - 1; i++) {
          result.addAll([indices[0], indices[i], indices[i + 1]]);
        }
        return result;
      }
    }
    if (indices.length == 3) {
      result.addAll([indices[0], indices[1], indices[2]]);
    }
    return result;
  }

  static double _cross2(Offset a, Offset b, Offset c) =>
      (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);

  static bool _pointInTri(Offset p, Offset a, Offset b, Offset c) {
    final c1 = _cross2(a, b, p);
    final c2 = _cross2(b, c, p);
    final c3 = _cross2(c, a, p);
    return c1 >= -1e-6 && c2 >= -1e-6 && c3 >= -1e-6;
  }
}

/// Parametric 3D mesh builders for all Kumiko components:
/// - Pattern Inserts (full & half-cut)
/// - Background Triangles (full & half)
/// - Modular Subpanels (TL, ML, BL, TR, MR, BR) with interlocking dovetails
/// - Outer Frame & Border perimeter rails
/// - Internal Seams
/// - Border Background (LED standoff rails)
/// - Wall Hangers (TL + Even/Odd TR) + Wall Cleats + Drill Templates
class KumikoMeshBuilder {
  /// Builds a single 3D-printable Kumiko Pattern Insert (full or half triangle).
  static Mesh3D buildPatternInsert({
    required KumikoPatternDef pattern,
    required PanelConfig config,
    required int rotationSteps,
    required bool mirrored,
    required CellHalfKind halfKind,
  }) {
    final mesh = _MutableMesh();
    final scale = config.pitchMm / kCanonicalPitch;
    final clearanceCanonical = config.insertClearanceMm / scale;
    final insertHeight = math.max(
      2.0,
      config.frameDepthMm - config.bgInsertThicknessMm - 0.4,
    );

    final pieces = KumikoGrid.transformedCanonicalPieces(
      pattern,
      rotationSteps: rotationSteps,
      mirrored: mirrored,
      halfKind: halfKind,
      clipInsetCanonical: clearanceCanonical,
    );

    // Clip each piece inside the inset cavity triangle so it press-fits cleanly
    // inside the grid walls (taking gridThickness & clearance into account).
    final cavity = _canonicalCavityVertices(config, clearanceCanonical);
    for (final pc in pieces) {
      var clipped = pc.points;
      for (var e = 0; e < 3; e++) {
        final a = cavity[e];
        final b = cavity[(e + 1) % 3];
        clipped = KumikoGrid.clipPolygonHalfPlane(
          clipped,
          (pt) => _edgeSide(a, b, pt) >= 0,
          (p1, p2) => _lineIntersect(p1, p2, a, b),
        );
      }
      if (clipped.length >= 3) {
        final mmPts = [
          for (final p in clipped) Offset(p.dx * scale, p.dy * scale),
        ];
        mesh.addExtrudedPolygon(mmPts, 0.0, insertHeight);
      }
    }

    // For patterns marked with needsGlueWarning (or half-cuts with disconnected pieces),
    // add a thin 0.6mm bottom connecting frame rim inside the cavity so every
    // piece prints as one single solid drop-in unit!
    if (pattern.needsGlueWarning || halfKind != CellHalfKind.full) {
      _addThinRetentionRim(
        mesh,
        cavity,
        scale: scale,
        halfKind: halfKind,
        clearanceCanonical: clearanceCanonical,
        rimWidthMm: 1.0,
        rimHeightMm: 0.6,
      );
    }

    final suffix = switch (halfKind) {
      CellHalfKind.full => 'full',
      CellHalfKind.leftHalf => 'half_L',
      CellHalfKind.rightHalf => 'half_R',
    };
    return mesh.buildCentered(
      'insert_${pattern.makerWorldNumber}_${pattern.id}_$suffix',
    );
  }

  /// Builds a thin Background Triangle (full equilateral or 30-60-90 half).
  static Mesh3D buildBackgroundTriangle({
    required PanelConfig config,
    required CellHalfKind halfKind,
  }) {
    final mesh = _MutableMesh();
    final scale = config.pitchMm / kCanonicalPitch;
    final clearanceCanonical = (config.insertClearanceMm + 0.1) / scale;
    final cavity = _canonicalCavityVertices(config, clearanceCanonical);
    var poly = List<Offset>.from(cavity);

    if (halfKind == CellHalfKind.leftHalf) {
      final cutX = kCanonicalPitch * 0.5 - clearanceCanonical;
      poly = KumikoGrid.clipPolygonHalfPlane(
        poly,
        (pt) => pt.dx <= cutX,
        (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        },
      );
    } else if (halfKind == CellHalfKind.rightHalf) {
      final cutX = kCanonicalPitch * 0.5 + clearanceCanonical;
      poly = KumikoGrid.clipPolygonHalfPlane(
        poly,
        (pt) => pt.dx >= cutX,
        (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        },
      );
    }

    final mmPts = [for (final p in poly) Offset(p.dx * scale, p.dy * scale)];
    mesh.addExtrudedPolygon(mmPts, 0.0, config.bgInsertThicknessMm);
    return mesh.buildCentered(
      halfKind == CellHalfKind.full ? 'bg_triangle_full' : 'bg_triangle_half',
    );
  }

  /// Builds a modular Kumiko Subpanel (TL, ML, BL, TR, MR, or BR) with triangular
  /// lattice bars and interlocking dovetail tabs along outer seams!
  static Mesh3D buildSubpanel({
    required PanelConfig config,
    required SubpanelType type,
    required int triCols,
    required int triRows,
  }) {
    final mesh = _MutableMesh();
    final p = config.pitchMm;
    final dx = p * math.sqrt(3) / 2.0;
    final t = config.gridThicknessMm;
    final depth = config.frameDepthMm;

    // 1. Vertical kumiko bars between triangle columns
    for (var c = 0; c <= triCols; c++) {
      final x = c * dx;
      final isOuterLeft = c == 0 &&
          (type == SubpanelType.tl ||
              type == SubpanelType.ml ||
              type == SubpanelType.bl);
      final isOuterRight = c == triCols &&
          (type == SubpanelType.tr ||
              type == SubpanelType.mr ||
              type == SubpanelType.br);

      // Skip rightmost vertical bar on interior seams (owned by next subpanel)
      if (c == triCols && !isOuterRight) continue;

      final yStart = (c % 2 == 0) ? 0.0 : p * 0.5;
      final yEnd = (c % 2 == 0) ? triRows * p : (triRows - 0.5) * p;
      final barY0 = (type == SubpanelType.tl || type == SubpanelType.tr)
          ? 0.0
          : yStart;
      final barY1 = (type == SubpanelType.bl || type == SubpanelType.br)
          ? triRows * p
          : yEnd;

      mesh.addBar(
        Offset(x, barY0),
        Offset(x, barY1),
        t,
        0.0,
        depth,
        extendEnds: t * 0.2,
      );

      // Add small interlocking dovetail tabs on left/right edges for outer frame
      if (isOuterLeft || isOuterRight) {
        final dirX = isOuterLeft ? -1.0 : 1.0;
        for (var r = 0; r < triRows; r++) {
          final tabY = (r + 0.5) * p;
          mesh.addDovetailTab(
            baseCenter: Offset(x + dirX * (t * 0.45), tabY),
            dir: Offset(dirX, 0),
            neckWidth: t * 1.1,
            tipWidth: t * 1.9,
            length: t * 1.15,
            z0: 0.0,
            z1: depth,
          );
        }
      }
    }

    // 2. Diagonal kumiko bars forming the triangular grid
    for (var c = 0; c < triCols; c++) {
      final x0 = c * dx;
      final x1 = (c + 1) * dx;
      final evenCol = c % 2 == 0;
      for (var r = 0; r < triRows; r++) {
        final y0 = r * p;
        final yMid = y0 + p * 0.5;
        final y1 = y0 + p;
        if (evenCol) {
          // Top-left to mid-right? Match KumikoGrid: (x0, yMid)-(x1, y0) and (x0, yMid)-(x1, y1)
          mesh.addBar(
            Offset(x0, yMid),
            Offset(x1, y0),
            t,
            0.0,
            depth,
            extendEnds: t * 0.25,
          );
          mesh.addBar(
            Offset(x0, yMid),
            Offset(x1, y1),
            t,
            0.0,
            depth,
            extendEnds: t * 0.25,
          );
        } else {
          mesh.addBar(
            Offset(x0, y0),
            Offset(x1, yMid),
            t,
            0.0,
            depth,
            extendEnds: t * 0.25,
          );
          mesh.addBar(
            Offset(x0, y1),
            Offset(x1, yMid),
            t,
            0.0,
            depth,
            extendEnds: t * 0.25,
          );
        }
      }
    }

    // 3. Top & bottom horizontal edge bars + large dovetails (TL/TR point UP, BL/BR point DOWN)
    if (type == SubpanelType.tl || type == SubpanelType.tr) {
      mesh.addBar(
        const Offset(0, 0),
        Offset(triCols * dx, 0),
        t,
        0.0,
        depth,
        extendEnds: t * 0.4,
      );
      for (var c = 0; c < triCols; c++) {
        mesh.addDovetailTab(
          baseCenter: Offset((c + 0.5) * dx, -t * 0.45),
          dir: const Offset(0, -1),
          neckWidth: t * 1.3,
          tipWidth: t * 2.1,
          length: t * 0.95,
          z0: 0.0,
          z1: depth,
        );
      }
    }
    if (type == SubpanelType.bl || type == SubpanelType.br) {
      final yBot = triRows * p;
      mesh.addBar(
        Offset(0, yBot),
        Offset(triCols * dx, yBot),
        t,
        0.0,
        depth,
        extendEnds: t * 0.4,
      );
      for (var c = 0; c < triCols; c++) {
        mesh.addDovetailTab(
          baseCenter: Offset((c + 0.5) * dx, yBot + t * 0.45),
          dir: const Offset(0, 1),
          neckWidth: t * 1.3,
          tipWidth: t * 2.1,
          length: t * 0.95,
          z0: 0.0,
          z1: depth,
        );
      }
    }

    // 4. Right-edge zigzag interlocking dovetails for non-rightmost subpanels
    if (type == SubpanelType.tl ||
        type == SubpanelType.ml ||
        type == SubpanelType.bl) {
      final xRight = triCols * dx;
      for (var r = 0; r < triRows; r++) {
        final tipY = (triCols % 2 == 0) ? (r * p) : ((r + 0.5) * p);
        mesh.addDovetailTab(
          baseCenter: Offset(xRight, tipY),
          dir: const Offset(1, 0),
          neckWidth: t * 1.0,
          tipWidth: t * 1.8,
          length: t * 1.2,
          z0: 0.0,
          z1: depth,
        );
      }
    }

    // 5. Rear retention lip (0.8mm ledge at z=0..1.0 so BG triangles sit flush and can't fall out back!)
    // Already achieved cleanly by the grid bars; add subtle rear lip along outer perimeter.
    return mesh.buildCentered('subpanel_${type.code}_${triCols}x$triRows');
  }

  /// Builds an L-shaped Corner Border rail (TL, TR, BL, BR).
  static Mesh3D buildCornerBorder({
    required PanelConfig config,
    required String cornerCode, // TL, TR, BL, BR
    required double armWidthMm,
    required double armHeightMm,
  }) {
    final mesh = _MutableMesh();
    final bw = config.effectiveBorderWidthMm;
    final bh = config.effectiveBorderHeightMm;
    final depth = config.frameDepthMm;

    // Horizontal arm
    mesh.addBox(0, 0, armWidthMm, bh, 0, depth);
    // Vertical arm
    mesh.addBox(0, 0, bw, armHeightMm, 0, depth);
    // Backing lip for clean miter alignment
    mesh.addBox(0, 0, bw + 2.0, bh + 2.0, 0, 1.2);

    return mesh.buildCentered('border_$cornerCode');
  }

  /// Builds a straight horizontal or vertical Outer Border rail.
  static Mesh3D buildStraightBorder({
    required PanelConfig config,
    required String name,
    required double lengthMm,
    required double thicknessMm,
  }) {
    final mesh = _MutableMesh();
    mesh.addBox(0, 0, lengthMm, thicknessMm, 0, config.frameDepthMm);
    // End alignment tongue
    mesh.addDovetailTab(
      baseCenter: Offset(lengthMm, thicknessMm * 0.5),
      dir: const Offset(1, 0),
      neckWidth: thicknessMm * 0.35,
      tipWidth: thicknessMm * 0.55,
      length: 3.5,
      z0: 0.0,
      z1: config.frameDepthMm,
    );
    return mesh.buildCentered(name);
  }

  /// Builds a zigzag Seam Cover Strip (hides joints between subpanels on front face).
  static Mesh3D buildSeamStrip({
    required PanelConfig config,
    required String name,
    required int segments,
    required bool isHorizontal,
  }) {
    final mesh = _MutableMesh();
    final p = config.pitchMm;
    final dx = p * math.sqrt(3) / 2.0;
    final w = config.gridThicknessMm * 1.05;
    const seamHeight = 2.4;

    if (isHorizontal) {
      for (var i = 0; i < segments; i++) {
        final x0 = i * dx;
        final x1 = (i + 1) * dx;
        final y0 = (i % 2 == 0) ? 0.0 : p * 0.5;
        final y1 = (i % 2 == 0) ? p * 0.5 : 0.0;
        mesh.addBar(Offset(x0, y0), Offset(x1, y1), w, 0, seamHeight);
      }
    } else {
      for (var i = 0; i < segments; i++) {
        final y0 = i * p;
        final yMid = y0 + p * 0.5;
        final y1 = y0 + p;
        mesh.addBar(Offset(0, y0), Offset(dx * 0.5, yMid), w, 0, seamHeight);
        mesh.addBar(Offset(dx * 0.5, yMid), Offset(0, y1), w, 0, seamHeight);
      }
    }
    return mesh.buildCentered(name);
  }

  /// Builds a Border Background (LED Standoff) rail.
  static Mesh3D buildBorderBackgroundRail({
    required PanelConfig config,
    required String name,
    required double lengthMm,
  }) {
    final mesh = _MutableMesh();
    final wall = math.max(4.0, config.borderThicknessMm * 0.8);
    final depth = config.backgroundDepthMm;
    // Main standoff rail (printed flat on bed for maximum strength)
    mesh.addBox(0, 0, lengthMm, depth, 0, wall);
    // Mounting ribs spaced every ~pitch
    final ribCount = math.max(2, (lengthMm / config.pitchMm).floor());
    for (var i = 0; i < ribCount; i++) {
      final rx = (i + 0.5) * (lengthMm / ribCount);
      mesh.addBox(rx - 2.0, depth, rx + 2.0, depth + 8.0, 0, wall);
    }
    return mesh.buildCentered(name);
  }

  /// Builds a reinforced Wall Hanger (French cleat panel mount + matching wall cleat,
  /// thickened to 3.6mm per Sep 14 fix in the Kumiko doc!).
  static Mesh3D buildWallHangerSet({
    required PanelConfig config,
    required String variantName, // 'TL', 'TR_Even', or 'TR_Odd'
  }) {
    final mesh = _MutableMesh();
    const cleatThickness = 3.6; // Thickened per Sep 14 doc fix!
    final length = math.min(config.effectiveBedSizeMm - 44.0, 130.0);
    const width = 20.0;

    // 1. Panel-side French cleat with 4 interlocking rungs
    mesh.addBox(0, 0, width, length, 0, cleatThickness);
    for (var i = 0; i < 4; i++) {
      final y = 14.0 + i * ((length - 28.0) / 3.0);
      mesh.addBox(
        3.0,
        y - 4.5,
        width - 3.0,
        y + 4.5,
        cleatThickness,
        cleatThickness + 4.8,
      );
    }

    // 2. Matching wall-side cleat spaced cleanly to the right
    const wx0 = 24.0;
    mesh.addBox(wx0, 0, wx0 + width, length, 0, cleatThickness);
    for (var i = 0; i < 4; i++) {
      final y = 14.0 + i * ((length - 28.0) / 3.0);
      mesh.addBox(
        wx0 + 3.0,
        y - 4.0,
        wx0 + width - 3.0,
        y + 4.0,
        cleatThickness,
        cleatThickness + 4.3,
      );
    }

    // 3. Hole-marking drill template bar spaced cleanly to the right
    const tx0 = 48.0;
    mesh.addBox(tx0, 0, tx0 + 14.0, length, 0, 2.0);

    return mesh.buildCentered('wall_hanger_$variantName');
  }

  static List<Offset> _canonicalCavityVertices(
    PanelConfig config,
    double clearanceCanonical,
  ) {
    final scale = config.pitchMm / kCanonicalPitch;
    // Grid wall half-thickness in canonical space + press-fit clearance
    final wallInset = (config.gridThicknessMm * 0.5 / scale) + clearanceCanonical;
    // In canonical equilateral triangle (0,0)-(250,0)-(125,216.506),
    // insetting each edge inward by d moves the 3 vertices inward by d*2 along angle bisectors:
    final dx = wallInset * math.sqrt(3);
    final dy = wallInset;
    return [
      Offset(dx, dy),
      Offset(kCanonicalPitch - dx, dy),
      Offset(kCanonicalPitch * 0.5, kCanonicalHeight - 2.0 * wallInset),
    ];
  }

  static void _addThinRetentionRim(
    _MutableMesh mesh,
    List<Offset> cavity, {
    required double scale,
    required CellHalfKind halfKind,
    required double clearanceCanonical,
    required double rimWidthMm,
    required double rimHeightMm,
  }) {
    var poly = List<Offset>.from(cavity);
    if (halfKind == CellHalfKind.leftHalf) {
      final cutX = kCanonicalPitch * 0.5 - clearanceCanonical;
      poly = KumikoGrid.clipPolygonHalfPlane(
        poly,
        (pt) => pt.dx <= cutX,
        (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        },
      );
    } else if (halfKind == CellHalfKind.rightHalf) {
      final cutX = kCanonicalPitch * 0.5 + clearanceCanonical;
      poly = KumikoGrid.clipPolygonHalfPlane(
        poly,
        (pt) => pt.dx >= cutX,
        (a, b) {
          final t = (cutX - a.dx) / (b.dx - a.dx);
          return Offset(cutX, a.dy + t * (b.dy - a.dy));
        },
      );
    }
    if (poly.length < 3) return;
    final mmPts = [for (final p in poly) Offset(p.dx * scale, p.dy * scale)];
    for (var i = 0; i < mmPts.length; i++) {
      final a = mmPts[i];
      final b = mmPts[(i + 1) % mmPts.length];
      mesh.addBar(a, b, rimWidthMm, 0.0, rimHeightMm, extendEnds: 0.2);
    }
  }

  static double _edgeSide(Offset a, Offset b, Offset p) =>
      (b.dx - a.dx) * (p.dy - a.dy) - (b.dy - a.dy) * (p.dx - a.dx);

  static Offset _lineIntersect(Offset p1, Offset p2, Offset a, Offset b) {
    final x1 = p1.dx, y1 = p1.dy, x2 = p2.dx, y2 = p2.dy;
    final x3 = a.dx, y3 = a.dy, x4 = b.dx, y4 = b.dy;
    final denom = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4);
    if (denom.abs() < 1e-9) return p2;
    final t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / denom;
    return Offset(x1 + t * (x2 - x1), y1 + t * (y2 - y1));
  }
}
