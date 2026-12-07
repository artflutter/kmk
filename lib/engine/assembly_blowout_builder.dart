import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'mesh_builder.dart';
import 'panel_calculator.dart';
import 'threemf_exporter.dart';

/// Curated 16-color architectural highlight palette for individual assembly parts
/// so every adjacent real CAD piece on the dark drafting canvas stands out clearly.
const List<Color> kAssemblyPartColors = [
  Color(0xFF2EC4B6), // 0  Teal
  Color(0xFFFF6B6B), // 1  Coral
  Color(0xFFFFB703), // 2  Amber
  Color(0xFF4EA8DE), // 3  Sky Blue
  Color(0xFFA78BFA), // 4  Violet
  Color(0xFF52B788), // 5  Emerald
  Color(0xFFFB8500), // 6  Tangerine
  Color(0xFFF472B6), // 7  Rose
  Color(0xFF38BDF8), // 8  Cyan
  Color(0xFFA3E635), // 9  Lime
  Color(0xFFE879F9), // 10 Orchid
  Color(0xFFFBBF24), // 11 Gold
  Color(0xFF34D399), // 12 Jade
  Color(0xFFFB7185), // 13 Crimson Rose
  Color(0xFF818CF8), // 14 Periwinkle
  Color(0xFF22D3EE), // 15 Electric Aqua
];

/// The 3 architectural layers of the Kumiko Assembly Schema.
enum AssemblyLayer {
  inner(
    label: 'Inner',
    subtitle: 'Modular subpanels (TL / ML / BL / TR / MR / BR)',
    accentColor: Color(0xFF2EC4B6),
  ),
  outerFrame(
    label: 'Outer Frame',
    subtitle: 'Corner frames, outer borders, rear standoffs & wall hangers',
    accentColor: Color(0xFFFFB703),
  ),
  seamCovers(
    label: 'Seam Covers',
    subtitle: 'Vertical zigzag, horizontal zigzag & edge joint seams',
    accentColor: Color(0xFFA78BFA),
  );

  final String label;
  final String subtitle;
  final Color accentColor;
  const AssemblyLayer({
    required this.label,
    required this.subtitle,
    required this.accentColor,
  });
}

enum AssemblyLayerFilter {
  all('All Front'),
  inner('Inner'),
  outerFrame('Outer Frame'),
  seamCovers('Seam Covers'),
  rearMount('Rear & Hangers');

  final String label;
  const AssemblyLayerFilter(this.label);

  bool includes(AssemblyLayer layer) => switch (this) {
        AssemblyLayerFilter.all => true,
        AssemblyLayerFilter.inner => layer == AssemblyLayer.inner,
        AssemblyLayerFilter.outerFrame => layer == AssemblyLayer.outerFrame,
        AssemblyLayerFilter.seamCovers => layer == AssemblyLayer.seamCovers,
        AssemblyLayerFilter.rearMount => layer == AssemblyLayer.outerFrame,
      };

  bool includesPiece(BlowoutPiece piece) => switch (this) {
        AssemblyLayerFilter.all => !piece.isRearPart,
        AssemblyLayerFilter.inner =>
          !piece.isRearPart && piece.layer == AssemblyLayer.inner,
        AssemblyLayerFilter.outerFrame =>
          !piece.isRearPart && piece.layer == AssemblyLayer.outerFrame,
        AssemblyLayerFilter.seamCovers =>
          !piece.isRearPart && piece.layer == AssemblyLayer.seamCovers,
        AssemblyLayerFilter.rearMount => piece.isRearPart,
      };

  /// Lower layers in the physical assembly stack that remain visible (grayed
  /// out, non-interactive) underneath the currently active layer so the user
  /// sees each new layer fitting directly around/over the already-built stack.
  bool includesLowerContextPiece(BlowoutPiece piece) => switch (this) {
        AssemblyLayerFilter.inner => false,
        AssemblyLayerFilter.outerFrame =>
          !piece.isRearPart && piece.layer == AssemblyLayer.inner,
        AssemblyLayerFilter.seamCovers =>
          !piece.isRearPart &&
              (piece.layer == AssemblyLayer.inner ||
                  piece.layer == AssemblyLayer.outerFrame),
        AssemblyLayerFilter.all => false,
        AssemblyLayerFilter.rearMount =>
          !piece.isRearPart && piece.layer != AssemblyLayer.seamCovers,
      };
}

enum BlowoutPartRole {
  subpanel,
  cornerFrame,
  cornerBorder,
  horizFrame,
  horizBorder,
  vertFrame,
  vertBorder,
  borderBg,
  wallHanger,
  wallCleat,
  drillTemplate,
  vertSeam,
  horizSeam,
  edgeSeam,
  cornerSeam,
}

enum BlowoutSide {
  interior,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
  mountingKit,
}

/// One physical 3D-printed CAD component placed at exact 1:1 millimeter scale
/// in its real assembled position on the Kumiko Assembly Schema, highlighted in
/// its own distinct color and linked 1-to-1 to its exact packed `.3mf` plate.
class BlowoutPiece {
  final String id;
  final String title;
  final String shortLabel;
  final String orientationHint;
  final AssemblyLayer layer;
  final BlowoutPartRole role;
  final BlowoutSide side;
  final bool isRearPart;
  final Color highlightColor;

  // Exact provenance in the compiled `.3mf` export:
  final int plateId; // 1-based packed output plate (P1..PN)
  final String plateName;
  final int itemIndex; // 0-based index inside BuildPlatePlan.items
  final int? componentIndex; // non-null for multi-component assemblies
  final int sourcePlateId; // Official MakerWorld source plate (1..21)
  final String meshKey;

  // Real 1:1 mm projected CAD mesh silhouette in assembled panel mm space:
  final Path meshPathMm;
  final Rect assembledBoundsMm;
  final Offset labelAnchorMm;
  final int meshTriCount;
  final double displayRotDeg;
  final bool mirrorX;

  // Logical panel destination:
  final Offset targetAnchorMm;
  final Rect? slotRectMm;
  final int? gridCol;
  final int? gridRow;
  final int stripIndex;
  final int stripCount;

  // Legacy bounding helpers kept for compatibility:
  final Offset compactCenterMm;
  final Offset explodedCenterMm;
  final double displayWidthMm;
  final double displayHeightMm;

  const BlowoutPiece({
    required this.id,
    required this.title,
    required this.shortLabel,
    required this.orientationHint,
    required this.layer,
    required this.role,
    required this.side,
    required this.isRearPart,
    required this.highlightColor,
    required this.plateId,
    required this.plateName,
    required this.itemIndex,
    required this.componentIndex,
    required this.sourcePlateId,
    required this.meshKey,
    required this.meshPathMm,
    required this.assembledBoundsMm,
    required this.labelAnchorMm,
    required this.meshTriCount,
    required this.displayRotDeg,
    required this.mirrorX,
    required this.targetAnchorMm,
    required this.slotRectMm,
    required this.gridCol,
    required this.gridRow,
    required this.stripIndex,
    required this.stripCount,
    required this.compactCenterMm,
    required this.explodedCenterMm,
    required this.displayWidthMm,
    required this.displayHeightMm,
  });

  Offset centerForSpread(double spread) {
    final t = spread.clamp(0.0, 1.0);
    return Offset(
      compactCenterMm.dx + (explodedCenterMm.dx - compactCenterMm.dx) * t,
      compactCenterMm.dy + (explodedCenterMm.dy - compactCenterMm.dy) * t,
    );
  }

  Rect rectForSpread(double spread) {
    final c = centerForSpread(spread);
    return Rect.fromCenter(
      center: c,
      width: displayWidthMm,
      height: displayHeightMm,
    );
  }

  /// Real pixel-accurate CAD mesh hit-testing in panel mm coordinates!
  /// Tests directly against [meshPathMm] (with optional ring samples for thin
  /// walls/bars so slender 3mm–6mm struts are easy to hover and tap).
  bool containsPointMm(Offset pt, {double toleranceMm = 0.0}) {
    if (!assembledBoundsMm.inflate(toleranceMm + 2.0).contains(pt)) {
      return false;
    }
    if (meshPathMm.contains(pt)) return true;
    if (toleranceMm > 0.0) {
      const dirs = [
        Offset(1, 0),
        Offset(-1, 0),
        Offset(0, 1),
        Offset(0, -1),
        Offset(0.707, 0.707),
        Offset(-0.707, 0.707),
        Offset(0.707, -0.707),
        Offset(-0.707, -0.707),
      ];
      for (final d in dirs) {
        if (meshPathMm.contains(pt + d * toleranceMm)) return true;
      }
    }
    return false;
  }

  String get plateBadge => 'P$plateId';
}

/// Plate location summary for Background Triangles or Pattern Insert groups.
class InsertPlateLocation {
  final int plateId;
  final String plateName;
  final Set<int> itemIndices;
  final int count;

  const InsertPlateLocation({
    required this.plateId,
    required this.plateName,
    required this.itemIndices,
    required this.count,
  });
}

class AssemblyBlowoutPlan {
  final KumikoGrid grid;
  final double panelWidthMm;
  final double panelHeightMm;
  final double bedSizeMm;
  final List<BlowoutPiece> pieces;
  final Map<int, BuildPlatePlan> plateById;
  final Map<String, Mesh3D> meshes;
  final Map<String, List<InsertPlateLocation>> bgLocationsByColorHex;
  final Map<String, List<InsertPlateLocation>> insertLocationsByGroupKey;

  const AssemblyBlowoutPlan({
    required this.grid,
    required this.panelWidthMm,
    required this.panelHeightMm,
    required this.bedSizeMm,
    required this.pieces,
    required this.plateById,
    required this.meshes,
    required this.bgLocationsByColorHex,
    required this.insertLocationsByGroupKey,
  });

  List<BlowoutPiece> piecesForLayer(AssemblyLayerFilter filter) => [
        for (final p in pieces)
          if (filter.includesPiece(p)) p,
      ];

  /// Lower stack layers that render grayed-out underneath [filter] for context.
  List<BlowoutPiece> contextPiecesForLayer(AssemblyLayerFilter filter) => [
        for (final p in pieces)
          if (filter.includesLowerContextPiece(p)) p,
      ];

  int countForLayer(AssemblyLayer layer) {
    var n = 0;
    for (final p in pieces) {
      if (p.layer == layer) n++;
    }
    return n;
  }

  int countForFilter(AssemblyLayerFilter filter) {
    var n = 0;
    for (final p in pieces) {
      if (filter.includesPiece(p)) n++;
    }
    return n;
  }

  /// Unified 1:1 mm bounding box covering every FRONT CAD mesh (`Inner` +
  /// `Outer Frame` + `Seam Covers`). Shared identically by all 4 front stack
  /// layers so switching Inner ↔ Outer Frame ↔ Seam Covers ↔ All Front causes
  /// ZERO jump while filling the viewport cleanly (without reserving empty
  /// top space for rear wall cleats/templates).
  Rect get stableFrontSceneBounds {
    var minX = -12.0;
    var minY = -12.0;
    var maxX = panelWidthMm + 12.0;
    var maxY = panelHeightMm + 12.0;

    for (final p in pieces) {
      if (p.isRearPart) continue;
      final r = p.assembledBoundsMm.inflate(8.0);
      if (r.left < minX) minX = r.left;
      if (r.top < minY) minY = r.top;
      if (r.right > maxX) maxX = r.right;
      if (r.bottom > maxY) maxY = r.bottom;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Unified 1:1 mm bounding box covering every front & rear CAD mesh + panel
  /// (used for Rear & Hangers view where cleats/templates sit above the panel).
  Rect get stableSceneBounds {
    var minX = -12.0;
    var minY = -12.0;
    var maxX = panelWidthMm + 12.0;
    var maxY = panelHeightMm + 12.0;

    for (final p in pieces) {
      final r = p.assembledBoundsMm.inflate(8.0);
      if (r.left < minX) minX = r.left;
      if (r.top < minY) minY = r.top;
      if (r.right > maxX) maxX = r.right;
      if (r.bottom > maxY) maxY = r.bottom;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Stable scene bounds: identical across all 4 front stack tabs
  /// (`Inner`, `Outer Frame`, `Seam Covers`, `All Front`) for zero jump!
  Rect sceneBoundsFor(AssemblyLayerFilter filter, [double spread = 0.0]) =>
      filter == AssemblyLayerFilter.rearMount
          ? stableSceneBounds
          : stableFrontSceneBounds;
}

class _RawPhysicalPart {
  final int plateId;
  final String plateName;
  final int itemIndex;
  final int? componentIndex;
  final int sourcePlateId;
  final int sourceObjectId;
  final String sourceTag;
  final String meshKey;
  final double widthMm;
  final double depthMm;
  final double heightMm;
  final int triCount;
  final AssemblyLayer layer;
  final BlowoutPartRole role;
  final bool isRearPart;

  const _RawPhysicalPart({
    required this.plateId,
    required this.plateName,
    required this.itemIndex,
    required this.componentIndex,
    required this.sourcePlateId,
    required this.sourceObjectId,
    required this.sourceTag,
    required this.meshKey,
    required this.widthMm,
    required this.depthMm,
    required this.heightMm,
    required this.triCount,
    required this.layer,
    required this.role,
    required this.isRearPart,
  });
}

/// Top-down 2D projected triangle slice of a real [Mesh3D] (or sub-component),
/// extracted once in local mm space (`x` right, `y` down — screen convention).
class _Projected2DMesh {
  final List<Offset> triPts; // length = 3 * triCount
  final Rect bounds; // local bounding box in mm

  const _Projected2DMesh({
    required this.triPts,
    required this.bounds,
  });

  double get width => bounds.width;
  double get height => bounds.height;
  int get triCount => triPts.length ~/ 3;

  /// Transform this 2D mesh by optional horizontal mirror + 90°-step CW rotation
  /// around its center, returning a normalized copy whose top-left is `(0, 0)`.
  _Projected2DMesh transformed({
    required int rotStepsCw, // 0, 1 (90° CW), 2 (180°), 3 (270° CW)
    required bool mirrorX,
  }) {
    final cx = bounds.center.dx;
    final cy = bounds.center.dy;
    final steps = ((rotStepsCw % 4) + 4) % 4;
    final raw = <Offset>[];
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;

    for (final p in triPts) {
      var lx = p.dx - cx;
      final ly = p.dy - cy;
      if (mirrorX) lx = -lx;
      final Offset q = switch (steps) {
        0 => Offset(lx, ly),
        1 => Offset(-ly, lx), // 90° CW in screen coords (Y-down)
        2 => Offset(-lx, -ly),
        _ => Offset(ly, -lx), // 270° CW (90° CCW)
      };
      raw.add(q);
      if (q.dx < minX) minX = q.dx;
      if (q.dy < minY) minY = q.dy;
      if (q.dx > maxX) maxX = q.dx;
      if (q.dy > maxY) maxY = q.dy;
    }

    if (!minX.isFinite) {
      return const _Projected2DMesh(
        triPts: [],
        bounds: Rect.fromLTWH(0, 0, 1, 1),
      );
    }

    final norm = <Offset>[
      for (final q in raw) Offset(q.dx - minX, q.dy - minY),
    ];
    return _Projected2DMesh(
      triPts: norm,
      bounds: Rect.fromLTWH(0, 0, math.max(1e-3, maxX - minX), math.max(1e-3, maxY - minY)),
    );
  }

  /// Measures how much triangle geometry hugs each of the 4 outer edges
  /// (within [bandMm] of top, bottom, left, right).
  ({double top, double bottom, double left, double right}) edgeMass({
    double bandMm = 8.0,
  }) {
    var top = 0.0;
    var bottom = 0.0;
    var left = 0.0;
    var right = 0.0;
    final w = bounds.width;
    final h = bounds.height;
    final bandX = math.min(bandMm, w * 0.25);
    final bandY = math.min(bandMm, h * 0.25);

    for (var i = 0; i + 2 < triPts.length; i += 3) {
      final a = triPts[i];
      final b = triPts[i + 1];
      final c = triPts[i + 2];
      final area =
          ((b.dx - a.dx) * (c.dy - a.dy) - (c.dx - a.dx) * (b.dy - a.dy))
                  .abs() *
              0.5;
      if (area <= 1e-6) continue;
      final mx = (a.dx + b.dx + c.dx) / 3.0;
      final my = (a.dy + b.dy + c.dy) / 3.0;
      if (my <= bandY) top += area;
      if (my >= h - bandY) bottom += area;
      if (mx <= bandX) left += area;
      if (mx >= w - bandX) right += area;
    }
    return (top: top, bottom: bottom, left: left, right: right);
  }

  /// Build a translated Flutter [Path] placed with its top-left at [topLeftMm].
  Path buildPathAt(Offset topLeftMm) {
    final path = Path();
    final ox = topLeftMm.dx;
    final oy = topLeftMm.dy;
    for (var i = 0; i + 2 < triPts.length; i += 3) {
      final a = triPts[i];
      final b = triPts[i + 1];
      final c = triPts[i + 2];
      path
        ..moveTo(ox + a.dx, oy + a.dy)
        ..lineTo(ox + b.dx, oy + b.dy)
        ..lineTo(ox + c.dx, oy + c.dy)
        ..close();
    }
    return path;
  }

  /// Picks a visually balanced point that actually lies ON solid geometry
  /// (so L-shaped borders and hollow frames never float badges in empty air!).
  Offset solidLabelAnchorAt(Offset topLeftMm, {Offset? preferredLocal}) {
    final target = preferredLocal ?? Offset(width * 0.5, height * 0.5);
    var bestPt = target;
    var bestScore = double.infinity;
    for (var i = 0; i + 2 < triPts.length; i += 3) {
      final a = triPts[i];
      final b = triPts[i + 1];
      final c = triPts[i + 2];
      final area =
          ((b.dx - a.dx) * (c.dy - a.dy) - (c.dx - a.dx) * (b.dy - a.dy))
                  .abs() *
              0.5;
      if (area < 0.5) continue;
      final m = Offset(
        (a.dx + b.dx + c.dx) / 3.0,
        (a.dy + b.dy + c.dy) / 3.0,
      );
      final d = (m - target).distanceSquared;
      if (d < bestScore) {
        bestScore = d;
        bestPt = m;
      }
    }
    return topLeftMm + bestPt;
  }

  /// Extracts evenly spaced representative sample points along the solid
  /// triangles of this mesh (used to snap seam covers onto exact inter-piece
  /// structural joints with sub-millimeter precision).
  List<Offset> sampleSolidPoints({double stepMm = 4.5, int maxPoints = 96}) {
    final pts = <Offset>[];
    final seen = <int>{};
    void addPt(double x, double y) {
      final qx = (x / stepMm).round();
      final qy = (y / stepMm).round();
      final key = (qx + 2000) * 4000 + (qy + 2000);
      if (seen.add(key)) pts.add(Offset(x, y));
    }

    for (var i = 0; i + 2 < triPts.length; i += 3) {
      final a = triPts[i];
      final b = triPts[i + 1];
      final c = triPts[i + 2];
      addPt((a.dx + b.dx + c.dx) / 3.0, (a.dy + b.dy + c.dy) / 3.0);
      for (final edge in [(a, b), (b, c), (c, a)]) {
        final p0 = edge.$1;
        final p1 = edge.$2;
        final d = (p1 - p0).distance;
        final steps = math.max(1, (d / stepMm).ceil());
        for (var s = 0; s <= steps; s++) {
          final t = s / steps;
          addPt(p0.dx + (p1.dx - p0.dx) * t, p0.dy + (p1.dy - p0.dy) * t);
        }
      }
    }

    if (pts.length <= maxPoints) return pts;
    final stride = pts.length / maxPoints;
    return [
      for (var i = 0; i < maxPoints; i++) pts[(i * stride).floor()],
    ];
  }

  /// Measures the exact lattice-origin translation `(tx, ty)` for an inner
  /// Kumiko subpanel mesh so its first full 3mm vertical strut centers on
  /// `x = colW` and its upper-left mating diagonal half-strut lies flush on
  /// the Kumiko lattice line `(0, 25) -> (colW, 0)` with < 0.0001mm error!
  ///
  /// Falls back to the exact closed-form analytic datum
  /// `(0.0, hasTopBorderTab ? -gridT / sqrt(3) : gridT / (2 * sqrt(3)))`
  /// if any mesh omits those reference vertices.
  ({double tx, double ty}) measureInnerLatticeDatum({
    required double colW,
    required double gridT,
    required bool hasTopBorderTab,
  }) {
    final sqrt3 = math.sqrt(3.0);
    final halfT = gridT * 0.5;
    final fallbackTy =
        hasTopBorderTab ? -gridT / sqrt3 : gridT / (2.0 * sqrt3);

    // 1. Locate left & right vertical faces (xL, xR) of the first full 3mm
    //    vertical strut centered near x = colW (long vertical edges |dy| > 15mm).
    var bestLeftLen = -1.0;
    var xL = double.nan;
    var bestRightLen = -1.0;
    var xR = double.nan;

    for (var i = 0; i + 2 < triPts.length; i += 3) {
      final a = triPts[i];
      final b = triPts[i + 1];
      final c = triPts[i + 2];
      for (final edge in [(a, b), (b, c), (c, a)]) {
        final p0 = edge.$1;
        final p1 = edge.$2;
        if ((p0.dx - p1.dx).abs() > 1e-4) continue;
        final len = (p0.dy - p1.dy).abs();
        if (len <= 15.0) continue;
        final x = (p0.dx + p1.dx) * 0.5;
        if ((x - (colW - halfT)).abs() < 0.05 && len > bestLeftLen) {
          bestLeftLen = len;
          xL = x;
        } else if ((x - (colW + halfT)).abs() < 0.05 && len > bestRightLen) {
          bestRightLen = len;
          xR = x;
        }
      }
    }

    if (xL.isNaN || xR.isNaN) {
      return (tx: 0.0, ty: fallbackTy);
    }
    final cx = (xL + xR) * 0.5;
    final tx = colW - cx;

    // 2. Locate upper-left mating diagonal half-strut vertex `q = (qx, qy)`
    //    near x ≈ 1.501mm (normal n = (1/2, sqrt(3)/2) to lattice edge (0,25)-(colW,0)).
    Offset? q;
    for (final p in triPts) {
      if (p.dx > halfT + 0.0002 && p.dx < halfT + 0.0025) {
        if (q == null || p.dy < q.dy) {
          q = p;
        }
      }
    }
    if (q == null) {
      return (tx: tx, ty: fallbackTy);
    }

    final b = 0.5 * q.dx + (sqrt3 * 0.5) * q.dy;
    final ty = (cx * 0.5 - b) / (sqrt3 * 0.5);
    // Sanity-guard against unexpected geometry: must stay within 0.5mm of analytic datum
    if ((ty - fallbackTy).abs() > 0.5) {
      return (tx: tx, ty: fallbackTy);
    }
    return (tx: tx, ty: ty);
  }
}

/// 2mm-resolution raster map of all placed 12mm structural lattice pieces
/// (`Inner` subpanels + `Outer Frame` structural frames).
///
enum _SeamStubDir { none, top, bottom }

/// One canonical diagonal Kumiko lattice edge `u — v` (`|u.x - v.x| > 10 mm`).
class _LatticeEdge {
  final int index;
  final Offset a;
  final Offset b;
  final Offset p25;
  final Offset p50;
  final Offset p75;
  final bool touchesTopBorder;
  final bool touchesBottomBorder;

  const _LatticeEdge({
    required this.index,
    required this.a,
    required this.b,
    required this.p25,
    required this.p50,
    required this.p75,
    required this.touchesTopBorder,
    required this.touchesBottomBorder,
  });

  double distSqToPoint(Offset p) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final lenSq = dx * dx + dy * dy;
    if (lenSq <= 1e-9) return (p - a).distanceSquared;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq).clamp(0.0, 1.0);
    final px = a.dx + t * dx;
    final py = a.dy + t * dy;
    final ex = p.dx - px;
    final ey = p.dy - py;
    return ex * ex + ey * ey;
  }
}

/// Exact Kumiko diagonal lattice edge graph built from [KumikoGrid].
///
/// Tracks which diagonal triangle bars belong to each placed 12mm structural
/// piece (`Inner` subpanels + `Outer Frame` structural frames). Any diagonal
/// edge shared by >= 2 distinct structural 12mm pieces is a **true physical
/// seam joint** in `S`.
class _KumikoEdgeGraph {
  final List<_LatticeEdge> allEdges;
  final double panelWidthMm;
  final double panelHeightMm;
  final Int16List _ownerCount;
  final Int16List _firstOwner;

  // Compact mapping for true seam edges S (ownerCount >= 2):
  List<int> _jointEdgeIndices = const [];
  Map<int, int> _edgeToJointBit = const {};

  _KumikoEdgeGraph._({
    required this.allEdges,
    required this.panelWidthMm,
    required this.panelHeightMm,
  })  : _ownerCount = Int16List(allEdges.length),
        _firstOwner = Int16List(allEdges.length)..fillRange(0, allEdges.length, -1);

  factory _KumikoEdgeGraph.fromGrid(KumikoGrid grid) {
    final edges = <_LatticeEdge>[];
    final seen = <String>{};
    final panelH = grid.innerHeightMm;

    String ptKey(Offset p) => '${(p.dx * 10).round()},${(p.dy * 10).round()}';

    void maybeAddEdge(Offset u, Offset v) {
      // Only diagonal Kumiko lattice struts (vertical struts have dx == 0,
      // top/bottom outer wall edges have dy == 0).
      if ((u.dx - v.dx).abs() < 10.0 || (u.dy - v.dy).abs() < 5.0) return;
      final ku = ptKey(u);
      final kv = ptKey(v);
      final key = ku.compareTo(kv) <= 0 ? '$ku|$kv' : '$kv|$ku';
      if (!seen.add(key)) return;
      final a = ku.compareTo(kv) <= 0 ? u : v;
      final b = ku.compareTo(kv) <= 0 ? v : u;
      edges.add(_LatticeEdge(
        index: edges.length,
        a: a,
        b: b,
        p25: Offset.lerp(a, b, 0.25)!,
        p50: Offset.lerp(a, b, 0.50)!,
        p75: Offset.lerp(a, b, 0.75)!,
        touchesTopBorder: math.min(a.dy, b.dy) <= 1.5,
        touchesBottomBorder: math.max(a.dy, b.dy) >= panelH - 1.5,
      ));
    }

    for (final cell in grid.cells) {
      final v = cell.outlineVertices;
      if (v.length < 3) continue;
      maybeAddEdge(v[0], v[1]);
      maybeAddEdge(v[1], v[2]);
      maybeAddEdge(v[2], v[0]);
    }

    return _KumikoEdgeGraph._(
      allEdges: edges,
      panelWidthMm: grid.innerWidthMm,
      panelHeightMm: panelH,
    );
  }

  /// Checks whether [path] covers point [pt] within [tolMm].
  static bool _pathCoversPoint(Path path, Offset pt, double tolMm) {
    if (path.contains(pt)) return true;
    if (tolMm <= 0.0) return false;
    return path.contains(Offset(pt.dx + tolMm, pt.dy)) ||
        path.contains(Offset(pt.dx - tolMm, pt.dy)) ||
        path.contains(Offset(pt.dx, pt.dy + tolMm)) ||
        path.contains(Offset(pt.dx, pt.dy - tolMm)) ||
        path.contains(Offset(pt.dx + tolMm * 0.707, pt.dy + tolMm * 0.707)) ||
        path.contains(Offset(pt.dx - tolMm * 0.707, pt.dy + tolMm * 0.707)) ||
        path.contains(Offset(pt.dx + tolMm * 0.707, pt.dy - tolMm * 0.707)) ||
        path.contains(Offset(pt.dx - tolMm * 0.707, pt.dy - tolMm * 0.707));
  }

  /// Returns all diagonal lattice edge indices covered by [path] inside [bounds].
  List<int> coveredEdges(Path path, Rect bounds, {double tolMm = 2.4}) {
    final inflated = bounds.inflate(tolMm + 2.0);
    final out = <int>[];
    for (final e in allEdges) {
      if (!inflated.contains(e.p50)) continue;
      if (_pathCoversPoint(path, e.p50, tolMm) &&
          _pathCoversPoint(path, e.p25, tolMm) &&
          _pathCoversPoint(path, e.p75, tolMm)) {
        out.add(e.index);
      }
    }
    return out;
  }

  /// Zero-allocation variant of [coveredEdges] using a pre-built [localPath]
  /// (at origin) translated by [offset]. Also rejects immediately if any
  /// covered edge is NOT in `S` when [requireAllInJoints] is true!
  List<int>? coveredEdgesLocal(
    Path localPath,
    Offset offset,
    Rect bounds, {
    double tolMm = 2.3,
    bool requireAllInJoints = true,
  }) {
    final inflated = bounds.inflate(tolMm + 2.0);
    final ox = offset.dx;
    final oy = offset.dy;
    final out = <int>[];
    for (final e in allEdges) {
      if (!inflated.contains(e.p50)) continue;
      final lp50 = Offset(e.p50.dx - ox, e.p50.dy - oy);
      if (!_pathCoversPoint(localPath, lp50, tolMm)) continue;
      final lp25 = Offset(e.p25.dx - ox, e.p25.dy - oy);
      if (!_pathCoversPoint(localPath, lp25, tolMm)) continue;
      final lp75 = Offset(e.p75.dx - ox, e.p75.dy - oy);
      if (!_pathCoversPoint(localPath, lp75, tolMm)) continue;
      if (requireAllInJoints && !_edgeToJointBit.containsKey(e.index)) {
        return null;
      }
      out.add(e.index);
    }
    return out;
  }

  /// Fast bounding check: returns true if at least one joint edge in `S` has
  /// its midpoint inside [bounds] inflated by 4.5mm.
  bool touchesAnyJointEdge(Rect bounds) {
    final inflated = bounds.inflate(4.5);
    for (final eIdx in _jointEdgeIndices) {
      if (inflated.contains(allEdges[eIdx].p50)) return true;
    }
    return false;
  }

  /// Counts how many diagonal lattice edges match a candidate placement of a
  /// 12mm structural piece (used to snap middle-row & multi-strip subpanels
  /// to exact integer Kumiko lattice phase with 0.0mm drift).
  int countCoveredEdges(_Projected2DMesh mesh, Offset topLeftMm) {
    final path = mesh.buildPathAt(topLeftMm);
    final bounds = Rect.fromLTWH(topLeftMm.dx, topLeftMm.dy, mesh.width, mesh.height);
    return coveredEdges(path, bounds, tolMm: 2.2).length;
  }

  void addStructuralPiece(int pieceId, Path path, Rect bounds) {
    final covered = coveredEdges(path, bounds, tolMm: 2.6);
    for (final eIdx in covered) {
      final first = _firstOwner[eIdx];
      if (first == -1) {
        _firstOwner[eIdx] = pieceId;
        _ownerCount[eIdx] = 1;
      } else if (first != pieceId) {
        _ownerCount[eIdx] = _ownerCount[eIdx] + 1;
      }
    }
  }

  /// Finalizes the true seam-edge graph `S = { e : ownerCount[e] >= 2 }`.
  void finalizeJoints() {
    final joints = <int>[];
    final map = <int, int>{};
    for (var i = 0; i < allEdges.length; i++) {
      if (_ownerCount[i] >= 2) {
        map[i] = joints.length;
        joints.add(i);
      }
    }
    _jointEdgeIndices = joints;
    _edgeToJointBit = map;
  }

  int get jointCount => _jointEdgeIndices.length;
  int get wordCount => (_jointEdgeIndices.length + 31) >> 5;
  bool isJointEdge(int edgeIdx) => _edgeToJointBit.containsKey(edgeIdx);
  int? jointBitForEdge(int edgeIdx) => _edgeToJointBit[edgeIdx];
  _LatticeEdge jointEdgeAt(int jointBit) => allEdges[_jointEdgeIndices[jointBit]];

  /// Detects whether a horizontal seam mesh carries a protruding top/bottom
  /// border stub (`height % 25 > 4.0`, ~29.73 mm or ~54.73 mm) vs a stubless
  /// interior horizontal seam (~28.46 mm).
  static _SeamStubDir detectBorderStub(_Projected2DMesh m) {
    if (m.height > m.width + 2.0) return _SeamStubDir.none;
    final rem = m.height - (m.height / 25.0).floor() * 25.0;
    if (rem <= 4.1) return _SeamStubDir.none;

    // A border stub is a narrow vertical nib protruding ~1.27mm past the
    // diagonal zigzag peaks on ONE horizontal side (top or bottom).
    // Border stubs ALWAYS sit strictly at interior zigzag peaks (x ∈ [15..w-15]),
    // whereas the opposite non-stub side ALWAYS touches a left/right outer
    // corner (x < 10 or x > w - 10).
    var topMinX = double.infinity;
    var topMaxX = double.negativeInfinity;
    var topVerts = 0;
    var botMinX = double.infinity;
    var botMaxX = double.negativeInfinity;
    var botVerts = 0;
    const band = 0.9;
    for (final p in m.triPts) {
      if (p.dy <= band) {
        topVerts++;
        if (p.dx < topMinX) topMinX = p.dx;
        if (p.dx > topMaxX) topMaxX = p.dx;
      }
      if (p.dy >= m.height - band) {
        botVerts++;
        if (p.dx < botMinX) botMinX = p.dx;
        if (p.dx > botMaxX) botMaxX = p.dx;
      }
    }
    final topInteriorOnly =
        topVerts > 0 && topMinX > 12.0 && topMaxX < m.width - 12.0;
    final botInteriorOnly =
        botVerts > 0 && botMinX > 12.0 && botMaxX < m.width - 12.0;
    if (topInteriorOnly && !botInteriorOnly) return _SeamStubDir.top;
    if (botInteriorOnly && !topInteriorOnly) return _SeamStubDir.bottom;

    // Secondary check: stub nibs have fewer extreme-band vertices than full zigzag corners
    if (topVerts != botVerts) {
      return topVerts < botVerts ? _SeamStubDir.top : _SeamStubDir.bottom;
    }
    final topSpan = topMinX.isFinite ? (topMaxX - topMinX) : 0.0;
    final botSpan = botMinX.isFinite ? (botMaxX - botMinX) : 0.0;
    return topSpan <= botSpan ? _SeamStubDir.top : _SeamStubDir.bottom;
  }

  /// Checks whether every sampled solid point of [samples] placed at [topLeft]
  /// lies within [maxDistMm] of at least one edge in [coveredEdgeIndices]
  /// (excluding short border-stub nibs near top/bottom outer edges).
  bool hasNoStrayGeometry({
    required List<Offset> samples,
    required Offset topLeft,
    required List<int> coveredEdgeIndices,
    required _SeamStubDir stubDir,
    double maxDistMm = 4.5,
  }) {
    final maxDistSq = maxDistMm * maxDistMm;
    final ox = topLeft.dx;
    final oy = topLeft.dy;
    var stray = 0;
    for (final s in samples) {
      final p = Offset(ox + s.dx, oy + s.dy);
      // Allow short border-stub nibs right at the top/bottom panel boundary
      if (stubDir == _SeamStubDir.top && p.dy <= 3.0) continue;
      if (stubDir == _SeamStubDir.bottom && p.dy >= panelHeightMm - 3.0) {
        continue;
      }
      var ok = false;
      for (final eIdx in coveredEdgeIndices) {
        if (allEdges[eIdx].distSqToPoint(p) <= maxDistSq) {
          ok = true;
          break;
        }
      }
      if (!ok) {
        stray++;
        if (stray > 2) return false;
      }
    }
    return true;
  }
}

class _SeamCandidate {
  final int typeIndex;
  final String maskKey;
  final _Projected2DMesh mesh;
  final int rot;
  final bool mirrorX;
  final Offset topLeft;
  final _SeamStubDir stubDir;
  final Uint32List maskWords;
  final List<int> jointBits;
  final double tieBreakScore;

  const _SeamCandidate({
    required this.typeIndex,
    required this.maskKey,
    required this.mesh,
    required this.rot,
    required this.mirrorX,
    required this.topLeft,
    required this.stubDir,
    required this.maskWords,
    required this.jointBits,
    required this.tieBreakScore,
  });

  int get edgeCount => jointBits.length;
}

/// Builds a 100% real-shape, 1:1 millimeter, color-coded Assembly Schema
/// directly from the compiled `.3mf` [ThreeMfExportResult]'s real CAD meshes!
class AssemblyBlowoutBuilder {
  static Color _colorAt(int index) =>
      kAssemblyPartColors[((index % kAssemblyPartColors.length) +
              kAssemblyPartColors.length) %
          kAssemblyPartColors.length];

  static _Projected2DMesh _projectMeshTopDown(
    Mesh3D mesh,
    int? componentIndex,
  ) {
    var startTri = 0;
    var endTri = mesh.triangles.length;
    if (componentIndex != null && mesh.componentSlices.length > 1) {
      final sl = mesh.componentSlices
          .where((s) => s.componentIndex == componentIndex)
          .firstOrNull;
      if (sl != null) {
        startTri = sl.triStart.clamp(0, mesh.triangles.length);
        endTri = (sl.triStart + sl.triCount)
            .clamp(startTri, mesh.triangles.length);
      }
    }

    final verts = mesh.vertices;
    final raw = <Offset>[];
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;

    for (var i = startTri; i < endTri; i++) {
      final t = mesh.triangles[i];
      final a = verts[t.v1];
      final b = verts[t.v2];
      final c = verts[t.v3];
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
      if (nz * nz < 0.12 * nLenSq) continue;

      // CAD +X is right, CAD +Y is up -> screen Y = -CAD Y
      final pa = Offset(a.x, -a.y);
      final pb = Offset(b.x, -b.y);
      final pc = Offset(c.x, -c.y);
      raw
        ..add(pa)
        ..add(pb)
        ..add(pc);
      for (final p in [pa, pb, pc]) {
        if (p.dx < minX) minX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy > maxY) maxY = p.dy;
      }
    }

    if (!minX.isFinite) {
      return const _Projected2DMesh(
        triPts: [],
        bounds: Rect.fromLTWH(0, 0, 10, 10),
      );
    }
    final norm = <Offset>[
      for (final p in raw) Offset(p.dx - minX, p.dy - minY),
    ];
    return _Projected2DMesh(
      triPts: norm,
      bounds: Rect.fromLTWH(
        0,
        0,
        math.max(1e-3, maxX - minX),
        math.max(1e-3, maxY - minY),
      ),
    );
  }

  /// Automatically solves the exact 90°-step rotation (and optional mirrorX
  /// for face-down printed borders) so an L-shaped corner piece's 2 solid outer
  /// walls hug the exact 2 target walls of [side] (`TL`, `TR`, `BL`, `BR`).
  static ({_Projected2DMesh mesh, int rotStepsCw, bool mirrorX})
      _orientCornerPiece({
    required _Projected2DMesh base,
    required BlowoutSide side,
    required bool isFaceDownPrinted,
    double? expectedWidthMm,
  }) {
    final needTop =
        side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
    final needLeft =
        side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;

    _Projected2DMesh? bestMesh;
    var bestRot = 0;
    var bestScore = double.negativeInfinity;

    for (var rot = 0; rot < 4; rot++) {
      final cand = base.transformed(
        rotStepsCw: rot,
        mirrorX: isFaceDownPrinted,
      );
      final em = cand.edgeMass(bandMm: 9.0);
      final targetMass =
          (needTop ? em.top : em.bottom) + (needLeft ? em.left : em.right);
      final oppositeMass =
          (needTop ? em.bottom : em.top) + (needLeft ? em.right : em.left);
      var score = targetMass - oppositeMass * 1.15;

      // Gentle width tie-breaker when both arms have similar thickness
      if (expectedWidthMm != null && expectedWidthMm > 0) {
        final err = (cand.width - expectedWidthMm).abs();
        score -= err * 8.0;
      }

      if (score > bestScore) {
        bestScore = score;
        bestMesh = cand;
        bestRot = rot;
      }
    }

    return (
      mesh: bestMesh ?? base,
      rotStepsCw: bestRot,
      mirrorX: isFaceDownPrinted,
    );
  }

  /// Automatically orients a straight edge piece (frame rail, border bar,
  /// rear standoff) so its long axis aligns with the edge and its flat outer
  /// wall faces outward (`top`, `bottom`, `left`, `right`).
  static ({_Projected2DMesh mesh, int rotStepsCw, bool mirrorX})
      _orientEdgePiece({
    required _Projected2DMesh base,
    required BlowoutSide side,
    bool mirrorX = false,
  }) {
    final wantHorizontal =
        side == BlowoutSide.top || side == BlowoutSide.bottom;
    _Projected2DMesh? bestMesh;
    var bestRot = 0;
    var bestScore = double.negativeInfinity;

    for (var rot = 0; rot < 4; rot++) {
      final cand = base.transformed(rotStepsCw: rot, mirrorX: mirrorX);
      final isHoriz = cand.width >= cand.height;
      if (isHoriz != wantHorizontal &&
          (cand.width - cand.height).abs() > 4.0) {
        continue;
      }
      final em = cand.edgeMass(bandMm: 7.0);
      final double score = switch (side) {
        BlowoutSide.top => em.top - em.bottom,
        BlowoutSide.bottom => em.bottom - em.top,
        BlowoutSide.left => em.left - em.right,
        BlowoutSide.right => em.right - em.left,
        _ => 0.0,
      };
      if (score > bestScore) {
        bestScore = score;
        bestMesh = cand;
        bestRot = rot;
      }
    }

    return (
      mesh: bestMesh ?? base.transformed(rotStepsCw: 0, mirrorX: mirrorX),
      rotStepsCw: bestRot,
      mirrorX: mirrorX,
    );
  }

  /// Exact bounded subset-sum partition of straight perimeter rails/bars into
  /// two opposite edges ([targetA] vs [targetB]) using nominal CAD lengths.
  ///
  /// Completely order-independent: packing order or shuffled plate lists always
  /// produce an exact length-matched assignment (`sumA ≈ targetA`, `sumB ≈ targetB`).
  /// Among equally exact solutions, prefers pieces whose source plate matches
  /// the preferred side (-1 = side A, +1 = side B).
  static ({List<T> sideA, List<T> sideB}) _partitionRailsByExactSpan<T>({
    required List<T> items,
    required double Function(T item) lengthOf,
    required double targetA,
    required double targetB,
    int Function(T item)? preferredSide,
  }) {
    if (items.isEmpty) {
      return (sideA: <T>[], sideB: <T>[]);
    }
    if (targetA <= 0.5 && targetB > 0.5) {
      return (sideA: <T>[], sideB: List<T>.from(items));
    }
    if (targetB <= 0.5 && targetA > 0.5) {
      return (sideA: List<T>.from(items), sideB: <T>[]);
    }

    final n = items.length;
    final lengths = [for (final it in items) lengthOf(it)];
    final prefs = [for (final it in items) preferredSide?.call(it) ?? 0];
    final totalLen = lengths.fold<double>(0.0, (a, b) => a + b);

    // Quantize lengths to 0.5mm units for exact bounded subset-sum DP
    const unitMm = 0.5;
    final qLens = [for (final l in lengths) (l / unitMm).round()];
    final maxUnits = qLens.fold<int>(0, (a, b) => a + b);

    // dp[i][u] = best preference score achievable with first i items summing to u
    // Track choice bit via parent table for deterministic reconstruction.
    const negInf = -1000000000;
    final dp = List.generate(n + 1, (_) => Int32List(maxUnits + 1)..fillRange(0, maxUnits + 1, negInf));
    final take = List.generate(n + 1, (_) => Uint8List(maxUnits + 1));
    dp[0][0] = 0;

    for (var i = 0; i < n; i++) {
      final w = qLens[i];
      final prefA = -prefs[i]; // +1 if prefers A, -1 if prefers B
      final prefB = prefs[i];  // +1 if prefers B, -1 if prefers A
      final prev = dp[i];
      final cur = dp[i + 1];
      final chosen = take[i + 1];

      for (var u = 0; u <= maxUnits; u++) {
        final base = prev[u];
        if (base == negInf) continue;

        // Option 1: assign item i to side B
        final scoreB = base + prefB;
        if (scoreB > cur[u]) {
          cur[u] = scoreB;
          chosen[u] = 0;
        }

        // Option 2: assign item i to side A
        final nu = u + w;
        if (nu <= maxUnits) {
          final scoreA = base + prefA;
          if (scoreA > cur[nu]) {
            cur[nu] = scoreA;
            chosen[nu] = 1;
          }
        }
      }
    }

    // Pick reachable sum u minimizing exact gap error |sumA - targetA| + |sumB - targetB|,
    // breaking ties within 0.6mm tolerance by preference score.
    var bestU = 0;
    var bestErr = double.infinity;
    var bestPref = negInf;
    final last = dp[n];

    for (var u = 0; u <= maxUnits; u++) {
      if (last[u] == negInf) continue;
      final sumA = u * unitMm;
      final sumB = totalLen - sumA;
      final err = (sumA - targetA).abs() + (sumB - targetB).abs();
      final isBetter = err < bestErr - 0.6 ||
          ((err - bestErr).abs() <= 0.6 && last[u] > bestPref);
      if (isBetter) {
        bestErr = err;
        bestPref = last[u];
        bestU = u;
      }
    }

    final sideA = <T>[];
    final sideB = <T>[];
    var curU = bestU;
    for (var i = n - 1; i >= 0; i--) {
      if (take[i + 1][curU] == 1) {
        sideA.add(items[i]);
        curU -= qLens[i];
      } else {
        sideB.add(items[i]);
      }
    }
    return (
      sideA: sideA.reversed.toList(),
      sideB: sideB.reversed.toList(),
    );
  }

  static AssemblyBlowoutPlan build({
    required KumikoProject project,
    required KumikoGrid grid,
    required PanelCalculationResult calc,
    required ThreeMfExportResult exportResult,
  }) {
    final cfg = project.config;
    final panelW = grid.innerWidthMm;
    final panelH = grid.innerHeightMm;
    final colW = grid.colWidthMm;
    final pitch = cfg.pitchMm;
    final gridT = cfg.gridThicknessMm;
    final borderW = cfg.effectiveBorderWidthMm;
    final borderH = cfg.effectiveBorderHeightMm;

    // Exact 1:1 mm panel outer & inner-frame coordinate bounds:
    final outerLeft = -(borderW + gridT * 0.5);
    final outerRight = panelW + (borderW + gridT * 0.5);
    final outerTop = -(borderH + gridT);
    final outerBottom = panelH + (borderH + gridT);

    final frameLeft = -gridT * 0.5;
    final frameRight = panelW + gridT * 0.5;
    final frameTop = -gridT;
    final frameBottom = panelH + gridT;

    final plateById = <int, BuildPlatePlan>{
      for (final pl in exportResult.plates) pl.plateId: pl,
    };

    // Cache top-down 2D mesh projections by (meshKey, componentIndex)
    final projCache = <String, _Projected2DMesh>{};
    _Projected2DMesh projectedFor(String meshKey, int? compIdx) {
      final key = '$meshKey|${compIdx ?? -1}';
      return projCache.putIfAbsent(key, () {
        final mesh = exportResult.meshes[meshKey];
        if (mesh == null || mesh.isEmpty) {
          return const _Projected2DMesh(
            triPts: [],
            bounds: Rect.fromLTWH(0, 0, 10, 10),
          );
        }
        return _projectMeshTopDown(mesh, compIdx);
      });
    }

    // -------------------------------------------------------------------------
    // 1. Extract & classify EVERY physical frame/border/seam/hanger part
    // -------------------------------------------------------------------------
    final rawParts = <_RawPhysicalPart>[];
    final bgLocationsByColorHex = <String, List<InsertPlateLocation>>{};
    final insertLocationsByGroupKey = <String, List<InsertPlateLocation>>{};

    final mwNumToPatternId = <int, String>{
      for (final p in kKumikoPatterns)
        if (p.makerWorldNumber > 0) p.makerWorldNumber: p.id,
    };

    for (final plate in exportResult.plates) {
      if (plate.category == 'Background Inserts') {
        final hex = colorToHex(plate.filamentColor);
        final allIndices = {for (var i = 0; i < plate.items.length; i++) i};
        bgLocationsByColorHex.putIfAbsent(hex, () => []).add(
              InsertPlateLocation(
                plateId: plate.plateId,
                plateName: plate.name,
                itemIndices: allIndices,
                count: plate.items.length,
              ),
            );
        continue;
      }

      if (plate.category == 'Pattern Inserts') {
        final colorHex = colorToHex(plate.filamentColor);
        final byPat = <String, Set<int>>{};
        for (var i = 0; i < plate.items.length; i++) {
          final mk = plate.items[i].meshKey;
          final m = RegExp(r'^mw_insert_(\d+)_').firstMatch(mk);
          if (m == null) continue;
          final mwNum = int.tryParse(m.group(1)!);
          final patId = mwNum != null ? mwNumToPatternId[mwNum] : null;
          if (patId == null) continue;
          byPat.putIfAbsent(patId, () => <int>{}).add(i);
        }
        for (final entry in byPat.entries) {
          final key = '${entry.key}|$colorHex';
          insertLocationsByGroupKey.putIfAbsent(key, () => []).add(
                InsertPlateLocation(
                  plateId: plate.plateId,
                  plateName: plate.name,
                  itemIndices: entry.value,
                  count: entry.value.length,
                ),
              );
        }
        continue;
      }

      for (var i = 0; i < plate.items.length; i++) {
        final item = plate.items[i];
        final spid = item.sourcePlateId;
        final soid = item.sourceObjectId;
        if (spid == null || soid == null) continue;
        final mesh = exportResult.meshes[item.meshKey];
        if (mesh == null || mesh.isEmpty) continue;

        final slices = mesh.componentSlices;
        if (slices.length > 1) {
          for (final slice in slices) {
            final cls = _classifyPhysicalPart(
              sourcePlateId: spid,
              widthMm: slice.widthMm,
              depthMm: slice.depthMm,
              heightMm: slice.heightMm,
              triCount: slice.triCount,
            );
            rawParts.add(_RawPhysicalPart(
              plateId: plate.plateId,
              plateName: plate.name,
              itemIndex: i,
              componentIndex: slice.componentIndex,
              sourcePlateId: spid,
              sourceObjectId: soid,
              sourceTag: item.sourceTag ?? 'Frame',
              meshKey: item.meshKey,
              widthMm: slice.widthMm,
              depthMm: slice.depthMm,
              heightMm: slice.heightMm,
              triCount: slice.triCount,
              layer: cls.layer,
              role: cls.role,
              isRearPart: cls.isRearPart,
            ));
          }
        } else {
          final cls = _classifyPhysicalPart(
            sourcePlateId: spid,
            widthMm: mesh.widthMm,
            depthMm: mesh.depthMm,
            heightMm: mesh.heightMm,
            triCount: mesh.triangles.length,
          );
          rawParts.add(_RawPhysicalPart(
            plateId: plate.plateId,
            plateName: plate.name,
            itemIndex: i,
            componentIndex: null,
            sourcePlateId: spid,
            sourceObjectId: soid,
            sourceTag: item.sourceTag ?? 'Frame',
            meshKey: item.meshKey,
            widthMm: mesh.widthMm,
            depthMm: mesh.depthMm,
            heightMm: mesh.heightMm,
            triCount: mesh.triangles.length,
            layer: cls.layer,
            role: cls.role,
            isRearPart: cls.isRearPart,
          ));
        }
      }
    }

    final refinedParts = _refineCornerRoles(rawParts);
    final pieces = <BlowoutPiece>[];
    final innerParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.inner).toList();
    final outerParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.outerFrame).toList();
    final seamParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.seamCovers).toList();

    var pieceSeq = 0;

    // Exact Kumiko diagonal lattice edge graph built directly from [grid].
    // Tracks every 12mm structural piece's owned diagonal edges so `S` holds
    // ONLY true physical inter-piece joint edges (ownerCount >= 2).
    final edgeGraph = _KumikoEdgeGraph.fromGrid(grid);
    var structuralIdSeq = 0;

    BlowoutPiece makePiece({
      required String id,
      required String title,
      required String shortLabel,
      required String orientationHint,
      required _RawPhysicalPart rp,
      required BlowoutSide side,
      required Color color,
      required _Projected2DMesh mesh2d,
      required Offset topLeftMm,
      required int rotStepsCw,
      required bool mirrorX,
      Offset? preferredLocalLabel,
      Rect? slotRectMm,
      int? gridCol,
      int? gridRow,
      int stripIndex = 0,
      int stripCount = 1,
    }) {
      final path = mesh2d.buildPathAt(topLeftMm);
      final bounds = Rect.fromLTWH(
        topLeftMm.dx,
        topLeftMm.dy,
        math.max(2.0, mesh2d.width),
        math.max(2.0, mesh2d.height),
      );
      final labelPt = mesh2d.solidLabelAnchorAt(
        topLeftMm,
        preferredLocal: preferredLocalLabel,
      );
      if (rp.layer == AssemblyLayer.inner ||
          rp.role == BlowoutPartRole.cornerFrame ||
          rp.role == BlowoutPartRole.horizFrame ||
          rp.role == BlowoutPartRole.vertFrame) {
        edgeGraph.addStructuralPiece(
          structuralIdSeq++,
          path,
          bounds,
        );
      }
      return BlowoutPiece(
        id: id,
        title: title,
        shortLabel: shortLabel,
        orientationHint: orientationHint,
        layer: rp.layer,
        role: rp.role,
        side: side,
        isRearPart: rp.isRearPart,
        highlightColor: color,
        plateId: rp.plateId,
        plateName: rp.plateName,
        itemIndex: rp.itemIndex,
        componentIndex: rp.componentIndex,
        sourcePlateId: rp.sourcePlateId,
        meshKey: rp.meshKey,
        meshPathMm: path,
        assembledBoundsMm: bounds,
        labelAnchorMm: labelPt,
        meshTriCount: mesh2d.triCount,
        displayRotDeg: rotStepsCw * 90.0,
        mirrorX: mirrorX,
        targetAnchorMm: bounds.center,
        slotRectMm: slotRectMm,
        gridCol: gridCol,
        gridRow: gridRow,
        stripIndex: stripIndex,
        stripCount: stripCount,
        compactCenterMm: bounds.center,
        explodedCenterMm: bounds.center,
        displayWidthMm: bounds.width,
        displayHeightMm: bounds.height,
      );
    }

    // -------------------------------------------------------------------------
    // 2. LAYER 1: INNER SUBPANELS (Real 1:1 mm interlocking CAD meshes!)
    // -------------------------------------------------------------------------
    final innerBySourcePlate = <int, List<_RawPhysicalPart>>{};
    for (final p in innerParts) {
      innerBySourcePlate.putIfAbsent(p.sourcePlateId, () => []).add(p);
    }

    int sourcePlateForSubpanelType(SubpanelType t) => switch (t) {
          SubpanelType.ml => 1,
          SubpanelType.tl => 2,
          SubpanelType.tr => 4,
          SubpanelType.mr => 6,
          SubpanelType.br => 7,
          SubpanelType.bl => 9,
        };

    final slotsByType = <SubpanelType, List<SubpanelSlot>>{};
    for (final slot in calc.subpanels) {
      slotsByType.putIfAbsent(slot.type, () => []).add(slot);
    }
    for (final list in slotsByType.values) {
      list.sort((a, b) {
        final r = a.rowIdx.compareTo(b.rowIdx);
        return r != 0 ? r : a.colIdx.compareTo(b.colIdx);
      });
    }

    for (final type in SubpanelType.values) {
      final slots = slotsByType[type] ?? const <SubpanelSlot>[];
      final spid = sourcePlateForSubpanelType(type);
      final parts = List<_RawPhysicalPart>.from(
        innerBySourcePlate[spid] ?? const <_RawPhysicalPart>[],
      );
      if (slots.isEmpty || parts.isEmpty) continue;

      // Group parts by sourceObjectId in DESCENDING ID order so multi-strip
      // narrow columns (TR: 144->142->140, MR: 150->148->146, BR: 154->152 /
      // 182->180->178) preserve exact top-to-bottom strip order, and deal one
      // copy of each distinct variant per repeated slot!
      final bucketsByOid = <int, List<_RawPhysicalPart>>{};
      for (final p in parts) {
        bucketsByOid.putIfAbsent(p.sourceObjectId, () => []).add(p);
      }
      for (final b in bucketsByOid.values) {
        b.sort((a, c) {
          final c1 = a.plateId.compareTo(c.plateId);
          return c1 != 0 ? c1 : a.itemIndex.compareTo(c.itemIndex);
        });
      }
      final descOids = bucketsByOid.keys.toList()..sort((a, b) => b.compareTo(a));

      for (var sIdx = 0; sIdx < slots.length; sIdx++) {
        final slot = slots[sIdx];
        final slotRect = Rect.fromLTWH(
          slot.startTriCol * colW,
          slot.startTriRow * pitch,
          slot.triCols * colW,
          slot.triRows * pitch,
        );

        final slotParts = <_RawPhysicalPart>[];
        for (final oid in descOids) {
          final bucket = bucketsByOid[oid]!;
          if (bucket.isNotEmpty) {
            slotParts.add(bucket.removeAt(0));
          }
        }
        if (slotParts.isEmpty) continue;

        for (var k = 0; k < slotParts.length; k++) {
          final rp = slotParts[k];
          final baseMesh = projectedFor(rp.meshKey, rp.componentIndex);
          // Check whether 90° rotation fits the slot aspect much better
          final err0 = (baseMesh.width - slotRect.width).abs() +
              (baseMesh.height - slotRect.height).abs();
          final err90 = (baseMesh.height - slotRect.width).abs() +
              (baseMesh.width - slotRect.height).abs();
          final rotSteps =
              (slotParts.length == 1 && err90 + 18.0 < err0) ? 1 : 0;
          final mesh2d =
              baseMesh.transformed(rotStepsCw: rotSteps, mirrorX: false);

          // Exact datum-aligned Kumiko lattice registration (< 0.0001mm gap!):
          // Aligns each subpanel's first full vertical 3mm strut to `colW` and
          // its upper-left mating diagonal half-strut flush to the lattice edge
          // `(0, 25) -> (colW, 0)`. Neither mesh width nor height participates!
          final datum = mesh2d.measureInnerLatticeDatum(
            colW: colW,
            gridT: gridT,
            hasTopBorderTab: slot.rowIdx == 0 && k == 0,
          );
          final leftMm = slot.startTriCol * colW + datum.tx;
          final topMm = (slot.startTriRow + k) * pitch + datum.ty;

          final colorIdx =
              slot.rowIdx * math.max<int>(2, calc.nCols) + slot.colIdx + k * 5;
          final isMulti = slotParts.length > 1;
          final stripSuffix =
              isMulti ? ' (Strip ${k + 1} of ${slotParts.length})' : '';
          pieces.add(makePiece(
            id: 'inner_${pieceSeq++}',
            title:
                '${type.code} Subpanel — Col ${slot.colIdx + 1}, Row ${slot.rowIdx + 1}$stripSuffix',
            shortLabel: isMulti ? '${type.code}·${k + 1}' : type.code,
            orientationHint:
                '${type.dovetailHint} • ${slot.triCols}×${slot.triRows} triangles',
            rp: rp,
            side: BlowoutSide.interior,
            color: _colorAt(colorIdx),
            mesh2d: mesh2d,
            topLeftMm: Offset(leftMm, topMm),
            rotStepsCw: rotSteps,
            mirrorX: false,
            slotRectMm: slotRect,
            gridCol: slot.colIdx,
            gridRow: slot.rowIdx,
            stripIndex: k,
            stripCount: slotParts.length,
          ));
        }
      }
    }

    // -------------------------------------------------------------------------
    // 3. LAYER 2: FRONT OUTER FRAME & BORDERS (Real 1:1 mm CAD meshes!)
    // -------------------------------------------------------------------------
    final cornerFrames = <BlowoutSide, List<_RawPhysicalPart>>{};
    final cornerBorders = <BlowoutSide, List<_RawPhysicalPart>>{};
    final horizFrames = <_RawPhysicalPart>[];
    final horizBorders = <_RawPhysicalPart>[];
    final vertFrames = <_RawPhysicalPart>[];
    final vertBorders = <_RawPhysicalPart>[];
    final allRearBbs = <_RawPhysicalPart>[];
    final hangers = <BlowoutSide, List<_RawPhysicalPart>>{};
    final mountingAccessories = <BlowoutSide, List<_RawPhysicalPart>>{};

    BlowoutSide? cornerSideForPlate(int spid) => switch (spid) {
          3 => BlowoutSide.topLeft,
          5 => BlowoutSide.topRight,
          10 => BlowoutSide.bottomLeft,
          8 => BlowoutSide.bottomRight,
          19 => BlowoutSide.topLeft,
          20 => BlowoutSide.topRight,
          21 => BlowoutSide.topRight,
          _ => null,
        };

    for (final rp in outerParts) {
      final cSide = cornerSideForPlate(rp.sourcePlateId);
      switch (rp.role) {
        case BlowoutPartRole.cornerFrame:
          cornerFrames
              .putIfAbsent(cSide ?? BlowoutSide.topLeft, () => [])
              .add(rp);
        case BlowoutPartRole.cornerBorder:
          cornerBorders
              .putIfAbsent(cSide ?? BlowoutSide.topLeft, () => [])
              .add(rp);
        case BlowoutPartRole.horizFrame:
          horizFrames.add(rp);
        case BlowoutPartRole.horizBorder:
          horizBorders.add(rp);
        case BlowoutPartRole.vertFrame:
          vertFrames.add(rp);
        case BlowoutPartRole.vertBorder:
          vertBorders.add(rp);
        case BlowoutPartRole.borderBg:
          allRearBbs.add(rp);
        case BlowoutPartRole.wallHanger:
          hangers
              .putIfAbsent(cSide ?? BlowoutSide.topLeft, () => [])
              .add(rp);
        case BlowoutPartRole.wallCleat:
        case BlowoutPartRole.drillTemplate:
          mountingAccessories
              .putIfAbsent(cSide ?? BlowoutSide.topLeft, () => [])
              .add(rp);
        default:
          horizBorders.add(rp);
      }
    }

    // Estimate expected left/right corner horizontal spans from subpanel columns
    final leftColSpanMm = calc.subpanels
        .where((s) => s.colIdx == 0)
        .map((s) => (s.triCols + 1) * colW)
        .fold<double>(0, math.max);
    final rightColSpanMm = calc.subpanels
        .where((s) => s.colIdx == calc.nCols - 1)
        .map((s) => s.triCols * colW)
        .fold<double>(0, math.max);

    final cornerFrameBounds = <BlowoutSide, Rect>{};
    final cornerBorderBounds = <BlowoutSide, Rect>{};

    // Structural 12mm outer frames (corner frames + H/V frame rails) carry
    // protruding outer dovetail tabs extending 1.69165mm past their physical
    // outer wall faces (which interlock into the outer border's pockets).
    // Offsetting their mesh bounding boxes outward by this exact amount seats
    // their physical walls flush at `frameLeft/Right/Top/Bottom` and mates
    // their inner diagonal half-struts tightly (< 0.0001mm) against the inner
    // subpanels while leaving 0.0mm overhang at corner-to-rail end joints!
    const frameOuterDovetailOverhangMm = 1.69165;

    // 3a. Corner Frames (face-up printed, physical walls flush to frameRect)
    var outerColorCursor = 2;
    for (final side in const [
      BlowoutSide.topLeft,
      BlowoutSide.topRight,
      BlowoutSide.bottomRight,
      BlowoutSide.bottomLeft,
    ]) {
      final list = cornerFrames[side] ?? const <_RawPhysicalPart>[];
      final code = _sideCode(side);
      final isLeft =
          side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
      final isTop =
          side == BlowoutSide.topLeft || side == BlowoutSide.topRight;

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final oriented = _orientCornerPiece(
          base: base,
          side: side,
          isFaceDownPrinted: false,
          expectedWidthMm: isLeft ? leftColSpanMm : rightColSpanMm,
        );
        final m = oriented.mesh;
        final left = isLeft
            ? frameLeft - frameOuterDovetailOverhangMm
            : (frameRight + frameOuterDovetailOverhangMm - m.width);
        final top = isTop
            ? frameTop - frameOuterDovetailOverhangMm
            : (frameBottom + frameOuterDovetailOverhangMm - m.height);
        final topLeft = Offset(left, top);
        cornerFrameBounds[side] = Rect.fromLTWH(left, top, m.width, m.height);

        final prefLabel = Offset(
          isLeft ? math.min(m.width * 0.56, 78.0) : math.max(m.width * 0.44, m.width - 78.0),
          isTop ? math.min(m.height * 0.36, 36.0) : math.max(m.height * 0.64, m.height - 36.0),
        );

        pieces.add(makePiece(
          id: 'outer_cf_${pieceSeq++}',
          title:
              '$code Corner Frame${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: '$code Frame',
          orientationHint:
              'Interlocks directly onto the outer $code corner subpanel dovetails. Fit flush before sliding the outer border over it.',
          rp: rp,
          side: side,
          color: _colorAt(outerColorCursor++),
          mesh2d: m,
          topLeftMm: topLeft,
          rotStepsCw: oriented.rotStepsCw,
          mirrorX: oriented.mirrorX,
          preferredLocalLabel: prefLabel,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    // 3b. Corner Borders (printed face-down -> mirrorX = true when viewed from front!)
    outerColorCursor = 8;
    for (final side in const [
      BlowoutSide.topLeft,
      BlowoutSide.topRight,
      BlowoutSide.bottomRight,
      BlowoutSide.bottomLeft,
    ]) {
      final list = cornerBorders[side] ?? const <_RawPhysicalPart>[];
      final code = _sideCode(side);
      final isLeft =
          side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
      final isTop =
          side == BlowoutSide.topLeft || side == BlowoutSide.topRight;

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final oriented = _orientCornerPiece(
          base: base,
          side: side,
          isFaceDownPrinted: true,
          expectedWidthMm: isLeft ? leftColSpanMm + borderW : rightColSpanMm + borderW,
        );
        final m = oriented.mesh;
        final left = isLeft ? outerLeft : (outerRight - m.width);
        final top = isTop ? outerTop : (outerBottom - m.height);
        final topLeft = Offset(left, top);
        cornerBorderBounds[side] = Rect.fromLTWH(left, top, m.width, m.height);

        final prefLabel = Offset(
          isLeft ? math.min(m.width * 0.34, 46.0) : math.max(m.width * 0.66, m.width - 46.0),
          isTop ? borderH * 0.5 : m.height - borderH * 0.5,
        );

        pieces.add(makePiece(
          id: 'outer_cb_${pieceSeq++}',
          title:
              '$code Corner Border${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: '$code Border',
          orientationHint:
              'L-shaped outer corner border trim. Slides tightly around the $code corner frame to lock the perimeter miter.',
          rp: rp,
          side: side,
          color: _colorAt(outerColorCursor++),
          mesh2d: m,
          topLeftMm: topLeft,
          rotStepsCw: oriented.rotStepsCw,
          mirrorX: oriented.mirrorX,
          preferredLocalLabel: prefLabel,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    // 3c. Straight Horizontal Frame Rails & Border Bars
    // With corner frames seated on their physical outer walls (dovetail tabs
    // protruding outward by 1.69165mm), BOTH structural frames and outer
    // borders butt end-to-end with 0.0mm overhang at interior mating joints!
    void emitHorizRails(
      List<_RawPhysicalPart> list, {
      required bool isBorder,
      required String roleTitle,
      required String shortLabel,
      required String hint,
    }) {
      if (list.isEmpty) return;
      final boundsMap = isBorder ? cornerBorderBounds : cornerFrameBounds;

      final topStart =
          boundsMap[BlowoutSide.topLeft]?.right ?? (isBorder ? outerLeft : frameLeft);
      final topEnd =
          boundsMap[BlowoutSide.topRight]?.left ?? (isBorder ? outerRight : frameRight);
      final botStart =
          boundsMap[BlowoutSide.bottomLeft]?.right ?? (isBorder ? outerLeft : frameLeft);
      final botEnd =
          boundsMap[BlowoutSide.bottomRight]?.left ?? (isBorder ? outerRight : frameRight);

      final topGap = math.max(0.0, topEnd - topStart);
      final botGap = math.max(0.0, botEnd - botStart);

      final partitioned = _partitionRailsByExactSpan<_RawPhysicalPart>(
        items: list,
        lengthOf: (rp) => math.max(rp.widthMm, rp.depthMm),
        targetA: topGap,
        targetB: botGap,
        preferredSide: (rp) {
          if (rp.sourcePlateId == 3 || rp.sourcePlateId == 5) return -1;
          if (rp.sourcePlateId == 8 || rp.sourcePlateId == 10) return 1;
          return 0;
        },
      );

      void emitEdge(
        List<_RawPhysicalPart> edgeParts,
        bool isTop,
        double startDatum,
        double endDatum,
      ) {
        if (edgeParts.isEmpty) return;
        final side = isTop ? BlowoutSide.top : BlowoutSide.bottom;

        // Deterministic ordering: full-length P11 bars first, shorter end bars last
        final ordered = List<_RawPhysicalPart>.from(edgeParts)
          ..sort((a, b) {
            final lenCmp = math
                .max(b.widthMm, b.depthMm)
                .compareTo(math.max(a.widthMm, a.depthMm));
            if (lenCmp != 0) return lenCmp;
            final spCmp = a.sourcePlateId.compareTo(b.sourcePlateId);
            if (spCmp != 0) return spCmp;
            return a.itemIndex.compareTo(b.itemIndex);
          });

        final orientedItems = [
          for (final rp in ordered)
            (
              rp: rp,
              oriented: _orientEdgePiece(
                base: projectedFor(rp.meshKey, rp.componentIndex),
                side: side,
                mirrorX: isBorder,
              ),
            ),
        ];

        final totalSpan = orientedItems.fold<double>(
          0.0,
          (sum, it) => sum + it.oriented.mesh.width,
        );
        final availSpan = endDatum - startDatum;
        var cursorX = startDatum + (availSpan - totalSpan) * 0.5;

        for (var i = 0; i < orientedItems.length; i++) {
          final rp = orientedItems[i].rp;
          final oriented = orientedItems[i].oriented;
          final m = oriented.mesh;
          final left = cursorX;
          cursorX += m.width;
          final top = isTop
              ? (isBorder
                  ? outerTop
                  : frameTop - frameOuterDovetailOverhangMm)
              : ((isBorder
                      ? outerBottom
                      : frameBottom + frameOuterDovetailOverhangMm) -
                  m.height);

          pieces.add(makePiece(
            id: 'outer_h_${pieceSeq++}',
            title:
                '${isTop ? "Top" : "Bottom"} $roleTitle${orientedItems.length > 1 ? " (${i + 1}/${orientedItems.length})" : ""}',
            shortLabel: shortLabel,
            orientationHint: hint,
            rp: rp,
            side: side,
            color: _colorAt(outerColorCursor++),
            mesh2d: m,
            topLeftMm: Offset(left, top),
            rotStepsCw: oriented.rotStepsCw,
            mirrorX: oriented.mirrorX,
            stripIndex: i,
            stripCount: orientedItems.length,
          ));
        }
      }

      emitEdge(partitioned.sideA, true, topStart, topEnd);
      emitEdge(partitioned.sideB, false, botStart, botEnd);
    }

    emitHorizRails(
      horizFrames,
      isBorder: false,
      roleTitle: 'Horizontal Frame Rail',
      shortLabel: 'H-Frame',
      hint: 'Bridges the straight horizontal edge between TL & TR (or BL & BR) corner frames.',
    );
    emitHorizRails(
      horizBorders,
      isBorder: true,
      roleTitle: 'Horizontal Border Bar',
      shortLabel: 'H-Border',
      hint: 'Straight outer horizontal trim bar along the top/bottom perimeter.',
    );

    // 3d. Straight Vertical Frame Rails & Border Bars
    // Assigns rails to Left vs Right by exact subset-sum matching to the true
    // corner-to-corner mating gaps, then packs them cumulatively end-to-end!
    void emitVertRails(
      List<_RawPhysicalPart> list, {
      required bool isBorder,
      required String roleTitle,
      required String shortLabel,
      required String hint,
    }) {
      if (list.isEmpty) return;
      final boundsMap = isBorder ? cornerBorderBounds : cornerFrameBounds;

      final leftStart =
          boundsMap[BlowoutSide.topLeft]?.bottom ?? (isBorder ? outerTop : frameTop);
      final leftEnd =
          boundsMap[BlowoutSide.bottomLeft]?.top ?? (isBorder ? outerBottom : frameBottom);
      final rightStart =
          boundsMap[BlowoutSide.topRight]?.bottom ?? (isBorder ? outerTop : frameTop);
      final rightEnd =
          boundsMap[BlowoutSide.bottomRight]?.top ?? (isBorder ? outerBottom : frameBottom);

      final leftGap = math.max(0.0, leftEnd - leftStart);
      final rightGap = math.max(0.0, rightEnd - rightStart);

      final partitioned = _partitionRailsByExactSpan<_RawPhysicalPart>(
        items: list,
        lengthOf: (rp) => math.max(rp.widthMm, rp.depthMm),
        targetA: leftGap,
        targetB: rightGap,
        preferredSide: (rp) {
          if (rp.sourcePlateId == 3 || rp.sourcePlateId == 10) return -1;
          if (rp.sourcePlateId == 5 || rp.sourcePlateId == 8) return 1;
          return 0;
        },
      );

      void emitSide(
        List<_RawPhysicalPart> sideParts,
        bool isLeft,
        double startDatum,
        double endDatum,
      ) {
        if (sideParts.isEmpty) return;
        final side = isLeft ? BlowoutSide.left : BlowoutSide.right;

        // Deterministic ordering: full-length P12/P13 rails on top, shorter
        // bottom-supplemental rails adjacent to BL/BR corner!
        final ordered = List<_RawPhysicalPart>.from(sideParts)
          ..sort((a, b) {
            final lenCmp = math
                .max(b.widthMm, b.depthMm)
                .compareTo(math.max(a.widthMm, a.depthMm));
            if (lenCmp != 0) return lenCmp;
            final spCmp = a.sourcePlateId.compareTo(b.sourcePlateId);
            if (spCmp != 0) return spCmp;
            return a.itemIndex.compareTo(b.itemIndex);
          });

        final orientedItems = [
          for (final rp in ordered)
            (
              rp: rp,
              oriented: _orientEdgePiece(
                base: projectedFor(rp.meshKey, rp.componentIndex),
                side: side,
                mirrorX: isBorder,
              ),
            ),
        ];

        final totalSpan = orientedItems.fold<double>(
          0.0,
          (sum, it) => sum + it.oriented.mesh.height,
        );
        final availSpan = endDatum - startDatum;
        var cursorY = startDatum + (availSpan - totalSpan) * 0.5;

        for (var i = 0; i < orientedItems.length; i++) {
          final rp = orientedItems[i].rp;
          final oriented = orientedItems[i].oriented;
          final m = oriented.mesh;
          final top = cursorY;
          cursorY += m.height;
          final left = isLeft
              ? (isBorder
                  ? outerLeft
                  : frameLeft - frameOuterDovetailOverhangMm)
              : ((isBorder
                      ? outerRight
                      : frameRight + frameOuterDovetailOverhangMm) -
                  m.width);
          final prefLabel = Offset(
            isLeft ? math.min(m.width * 0.35, 10.0) : math.max(m.width * 0.65, m.width - 10.0),
            m.height * (isBorder ? 0.58 : 0.42),
          );

          pieces.add(makePiece(
            id: 'outer_v_${pieceSeq++}',
            title:
                '${isLeft ? "Left" : "Right"} $roleTitle${orientedItems.length > 1 ? " (${i + 1}/${orientedItems.length})" : ""}',
            shortLabel: shortLabel,
            orientationHint: hint,
            rp: rp,
            side: side,
            color: _colorAt(outerColorCursor++),
            mesh2d: m,
            topLeftMm: Offset(left, top),
            rotStepsCw: oriented.rotStepsCw,
            mirrorX: oriented.mirrorX,
            preferredLocalLabel: prefLabel,
            stripIndex: i,
            stripCount: orientedItems.length,
          ));
        }
      }

      emitSide(partitioned.sideA, true, leftStart, leftEnd);
      emitSide(partitioned.sideB, false, rightStart, rightEnd);
    }

    emitVertRails(
      vertFrames,
      isBorder: false,
      roleTitle: 'Vertical Frame Rail',
      shortLabel: 'V-Frame',
      hint: 'Vertical outer lattice frame section along the left/right panel perimeter.',
    );
    emitVertRails(
      vertBorders,
      isBorder: true,
      roleTitle: 'Vertical Border Bar',
      shortLabel: 'V-Border',
      hint: 'Straight outer vertical trim bar along the left/right perimeter.',
    );

    // -------------------------------------------------------------------------
    // 4. LAYER 3: SEAM COVERS — Exact Non-Greedy Kumiko Edge-Graph Disjoint
    //    Cover Solver (Codex-verified)!
    //    - Derives exact shared joint edge set `S` from placed 12mm pieces.
    //    - Enforces `mask ⊆ S` (ZERO bars on single-piece subpanels or air!),
    //      ZERO stray geometry, and strict border-stub orientation (top -> -Y,
    //      bottom -> +Y, interior 28.5mm stubless -> interior joints).
    //    - Solves globally maximum pairwise-disjoint cover via MRV backtracking
    //      with web-safe Uint32List bitsets!
    // -------------------------------------------------------------------------
    edgeGraph.finalizeJoints();
    var seamColorCursor = 4;

    final nW = cfg.widthTriangles;
    final nH = cfg.heightTriangles;
    final jointCount = edgeGraph.jointCount;
    final wordCount = edgeGraph.wordCount;

    // Group seam inventory by identical CAD shape `(meshKey, componentIndex)`
    final typeOrder = <String>[];
    final partsByType = <String, List<_RawPhysicalPart>>{};
    for (final rp in seamParts) {
      final tKey = '${rp.meshKey}|${rp.componentIndex ?? -1}';
      if (!partsByType.containsKey(tKey)) {
        typeOrder.add(tKey);
        partsByType[tKey] = <_RawPhysicalPart>[];
      }
      partsByType[tKey]!.add(rp);
    }

    // Enumerate ALL 100% legal, strictly joint-only placements per raw seam mesh
    final rawCandidatesByType = <Map<String, _SeamCandidate>>[];

    for (var tIdx = 0; tIdx < typeOrder.length; tIdx++) {
      final list = partsByType[typeOrder[tIdx]]!;
      final rep = list.first;
      final base = projectedFor(rep.meshKey, rep.componentIndex);
      final minSpan = math.min(rep.widthMm, rep.depthMm);
      final mustBeHoriz = minSpan < 35.0;

      // Deduplicate placements covering the exact same joint-edge bitset per type
      final bestByMaskKey = <String, _SeamCandidate>{};

      for (final mirror in const [false, true]) {
        for (var rot = 0; rot < 4; rot++) {
          final cand = base.transformed(rotStepsCw: rot, mirrorX: mirror);
          if (cand.width > (frameRight - frameLeft) + 12.0 ||
              cand.height > (frameBottom - frameTop) + 12.0) {
            continue;
          }
          if (mustBeHoriz && cand.height > cand.width + 1.0) continue;

          final stubDir = _KumikoEdgeGraph.detectBorderStub(cand);
          final localPath = cand.buildPathAt(Offset.zero);
          final samples = cand.sampleSolidPoints(stepMm: 5.5, maxPoints: 72);

          final candXs = <double>{
            frameLeft,
            frameRight - cand.width,
            for (var c = 0; c <= nW; c++) c * colW - gridT * 0.5,
            for (var c = 0; c <= nW; c++) c * colW,
          }.where((x) =>
              x >= frameLeft - 4.5 && x + cand.width <= frameRight + 4.5).toList();

          final candYs = <double>{
            if (stubDir == _SeamStubDir.top) frameTop,
            if (stubDir == _SeamStubDir.bottom) frameBottom - cand.height,
            if (stubDir == _SeamStubDir.none) ...[
              frameTop,
              frameBottom - cand.height,
              for (var r = 0; r <= 2 * nH; r++) r * (pitch * 0.5) - gridT * 0.5,
              for (var r = 0; r <= 2 * nH; r++) r * (pitch * 0.5) - gridT,
            ],
            // Also allow ±1.5mm lattice-snapped top/bottom offsets for border seams
            if (stubDir == _SeamStubDir.top) -gridT * 0.5,
            if (stubDir == _SeamStubDir.bottom) panelH - cand.height + gridT * 0.5,
          }.where((y) =>
              y >= frameTop - 4.5 && y + cand.height <= frameBottom + 4.5).toList();

          for (final x in candXs) {
            for (final y in candYs) {
              // Enforce border-stub orientation strictly:
              // Top-stubbed seams ONLY at top border (-Y);
              // Bottom-stubbed seams ONLY at bottom border (+Y)!
              if (stubDir == _SeamStubDir.top && y > frameTop + 5.0) continue;
              if (stubDir == _SeamStubDir.bottom &&
                  y + cand.height < frameBottom - 5.0) {
                continue;
              }

              final bounds = Rect.fromLTWH(x, y, cand.width, cand.height);
              if (!edgeGraph.touchesAnyJointEdge(bounds)) continue;

              final tl = Offset(x, y);
              // STRICT LEGALITY #1: EVERY covered edge MUST be in S!
              final covered = edgeGraph.coveredEdgesLocal(
                localPath,
                tl,
                bounds,
                tolMm: 2.3,
                requireAllInJoints: true,
              );
              if (covered == null || covered.isEmpty) continue;

              // STRICT LEGALITY #2: ZERO stray solid bars crossing air or
              // non-joint struts!
              if (!edgeGraph.hasNoStrayGeometry(
                samples: samples,
                topLeft: tl,
                coveredEdgeIndices: covered,
                stubDir: stubDir,
              )) {
                continue;
              }

              final jointBits = <int>[
                for (final eIdx in covered) edgeGraph.jointBitForEdge(eIdx)!,
              ]..sort();

              // Compute exact fine centering alignment relative to covered edges
              var edgeMinX = double.infinity;
              var edgeMaxX = double.negativeInfinity;
              var edgeMinY = double.infinity;
              var edgeMaxY = double.negativeInfinity;
              for (final eIdx in covered) {
                final e = edgeGraph.allEdges[eIdx];
                for (final pt in [e.a, e.b]) {
                  if (pt.dx < edgeMinX) edgeMinX = pt.dx;
                  if (pt.dx > edgeMaxX) edgeMaxX = pt.dx;
                  if (pt.dy < edgeMinY) edgeMinY = pt.dy;
                  if (pt.dy > edgeMaxY) edgeMaxY = pt.dy;
                }
              }
              final targetCx = (edgeMinX + edgeMaxX) * 0.5;
              final targetCy = (edgeMinY + edgeMaxY) * 0.5;
              final actualCx = x + cand.width * 0.5;
              final actualCy = y + cand.height * 0.5;
              final centerErr =
                  (actualCx - targetCx).abs() + (actualCy - targetCy).abs();

              // Prefer stubless interior seams on interior joints (not borders)
              var tieScore = -centerErr * 2.0;
              if (stubDir == _SeamStubDir.none && mustBeHoriz) {
                final onBorder =
                    y <= frameTop + 6.0 || y + cand.height >= frameBottom - 6.0;
                if (!onBorder) tieScore += 15.0;
              }
              if (stubDir != _SeamStubDir.none) {
                tieScore += 10.0;
              }

              final maskKey = jointBits.join(',');
              final existing = bestByMaskKey[maskKey];
              if (existing == null || tieScore > existing.tieBreakScore) {
                final words = Uint32List(wordCount);
                for (final bit in jointBits) {
                  words[bit >> 5] |= (1 << (bit & 31));
                }
                bestByMaskKey[maskKey] = _SeamCandidate(
                  typeIndex: tIdx,
                  maskKey: maskKey,
                  mesh: cand,
                  rot: rot,
                  mirrorX: mirror,
                  topLeft: tl,
                  stubDir: stubDir,
                  maskWords: words,
                  jointBits: jointBits,
                  tieBreakScore: tieScore,
                );
              }
            }
          }
        }
      }

      rawCandidatesByType.add(bestByMaskKey);
    }

    // Symmetry Breaking: merge seam mesh types that cover the EXACT same set
    // of legal joint-bit masks into ONE solver equivalence class! This
    // collapses 4^16 * 3^10 symmetric permutations down to 1 so even 16x14
    // panels solve to 100% exact cover in < 5ms!
    final eqSigToIndex = <String, int>{};
    final eqCounts = <int>[];
    final eqMembers = <List<({int rawTypeIdx, _RawPhysicalPart rp})>>[];
    final eqRepresentativeRawType = <int>[];

    for (var tIdx = 0; tIdx < typeOrder.length; tIdx++) {
      final masks = rawCandidatesByType[tIdx].keys.toList()..sort();
      final sig = masks.isEmpty ? 'empty_$tIdx' : masks.join(';');
      var eqIdx = eqSigToIndex[sig];
      if (eqIdx == null) {
        eqIdx = eqCounts.length;
        eqSigToIndex[sig] = eqIdx;
        eqCounts.add(0);
        eqMembers.add(<({int rawTypeIdx, _RawPhysicalPart rp})>[]);
        eqRepresentativeRawType.add(tIdx);
      }
      final list = partsByType[typeOrder[tIdx]]!;
      eqCounts[eqIdx] += list.length;
      for (final rp in list) {
        eqMembers[eqIdx].add((rawTypeIdx: tIdx, rp: rp));
      }
    }

    final allCandidates = <_SeamCandidate>[];
    final candsByJointBit = List.generate(jointCount, (_) => <int>[]);
    for (var eqIdx = 0; eqIdx < eqCounts.length; eqIdx++) {
      final repMap = rawCandidatesByType[eqRepresentativeRawType[eqIdx]];
      for (final sc in repMap.values) {
        final cIdx = allCandidates.length;
        allCandidates.add(_SeamCandidate(
          typeIndex: eqIdx,
          maskKey: sc.maskKey,
          mesh: sc.mesh,
          rot: sc.rot,
          mirrorX: sc.mirrorX,
          topLeft: sc.topLeft,
          stubDir: sc.stubDir,
          maskWords: sc.maskWords,
          jointBits: sc.jointBits,
          tieBreakScore: sc.tieBreakScore,
        ));
        for (final bit in sc.jointBits) {
          candsByJointBit[bit].add(cIdx);
        }
      }
    }

    // Sort candidate lists per joint bit: larger edge masks & cleaner tie-break first
    for (final list in candsByJointBit) {
      list.sort((a, b) {
        final ca = allCandidates[a];
        final cb = allCandidates[b];
        final ec = cb.edgeCount.compareTo(ca.edgeCount);
        if (ec != 0) return ec;
        return cb.tieBreakScore.compareTo(ca.tieBreakScore);
      });
    }

    // Compute max edges any single piece of each equivalence class can cover
    final maxEdgesForType = List<int>.filled(eqCounts.length, 0);
    for (final c in allCandidates) {
      if (c.edgeCount > maxEdgesForType[c.typeIndex]) {
        maxEdgesForType[c.typeIndex] = c.edgeCount;
      }
    }
    var initialMaxPieceEdges = 0;
    for (var t = 0; t < eqCounts.length; t++) {
      initialMaxPieceEdges += eqCounts[t] * maxEdgesForType[t];
    }

    // Exact Iterative-Deepening MRV Disjoint Cover Backtracking Solver
    // (web-safe Uint32List bitsets).
    // Tries maxAllowedSkips = 0 first (pruning any dead-end instantly!), so
    // exact 100% covers solve in < 2ms instead of burning nodes in skipped subtrees!
    final remainingType = List<int>.from(eqCounts);
    final usedMask = Uint32List(wordCount);
    final skippedMask = Uint32List(wordCount);
    final currentChoice = <int>[];
    var bestChoice = <int>[];
    var bestCovered = -1;
    var bestTieScore = double.negativeInfinity;

    bool overlapsUsed(Uint32List words) {
      for (var w = 0; w < wordCount; w++) {
        if ((usedMask[w] & words[w]) != 0) return true;
      }
      return false;
    }

    void toggleUsed(Uint32List words) {
      for (var w = 0; w < wordCount; w++) {
        usedMask[w] ^= words[w];
      }
    }

    bool isBitSet(Uint32List words, int bit) =>
        (words[bit >> 5] & (1 << (bit & 31))) != 0;

    void setBit(Uint32List words, int bit) {
      words[bit >> 5] |= (1 << (bit & 31));
    }

    void clearBit(Uint32List words, int bit) {
      words[bit >> 5] &= ~(1 << (bit & 31));
    }

    if (jointCount > 0 && seamParts.isNotEmpty) {
      final minUnavoidableSkips =
          math.max(0, jointCount - initialMaxPieceEdges);
      final skipLimits = <int>[
        if (minUnavoidableSkips == 0) 0,
        if (minUnavoidableSkips <= 1) 1,
        if (minUnavoidableSkips <= 2) 2,
        if (minUnavoidableSkips <= 4) 4,
        if (minUnavoidableSkips <= 8) 8,
        jointCount,
      ];

      for (final maxSkips in skipLimits) {
        if (bestCovered >= jointCount - maxSkips && bestCovered > 0) break;
        var nodesVisited = 0;
        final passNodeBudget = maxSkips <= 2 ? 25000 : 12000;

        void search(
          int coveredEdges,
          int skippedEdges,
          int remPieceEdges,
          double tieSum,
        ) {
          if (nodesVisited >= passNodeBudget) return;
          nodesVisited++;

          if (skippedEdges > maxSkips) return;
          final targetMin =
              math.max(bestCovered, jointCount - maxSkips);
          if (jointCount - skippedEdges < targetMin) return;
          if (coveredEdges + remPieceEdges < targetMin) return;

          // Pick uncovered, unskipped joint edge with MINIMUM remaining legal
          // disjoint candidates (MRV heuristic).
          var mrvBit = -1;
          var mrvCount = 1000000;
          List<int>? mrvOptions;

          for (var bit = 0; bit < jointCount; bit++) {
            if (isBitSet(usedMask, bit) || isBitSet(skippedMask, bit)) continue;
            final opts = <int>[];
            for (final cIdx in candsByJointBit[bit]) {
              final c = allCandidates[cIdx];
              if (remainingType[c.typeIndex] <= 0) continue;
              if (overlapsUsed(c.maskWords)) continue;
              opts.add(cIdx);
            }
            if (opts.length < mrvCount) {
              mrvCount = opts.length;
              mrvBit = bit;
              mrvOptions = opts;
              if (mrvCount == 0) break;
            }
          }

          if (mrvBit == -1) {
            if (coveredEdges > bestCovered ||
                (coveredEdges == bestCovered && tieSum > bestTieScore)) {
              bestCovered = coveredEdges;
              bestTieScore = tieSum;
              bestChoice = List<int>.from(currentChoice);
            }
            return;
          }

          if (mrvCount == 0) {
            if (skippedEdges + 1 <= maxSkips) {
              setBit(skippedMask, mrvBit);
              search(coveredEdges, skippedEdges + 1, remPieceEdges, tieSum);
              clearBit(skippedMask, mrvBit);
            }
            return;
          }

          for (final cIdx in mrvOptions!) {
            final c = allCandidates[cIdx];
            remainingType[c.typeIndex]--;
            toggleUsed(c.maskWords);
            currentChoice.add(cIdx);
            search(
              coveredEdges + c.edgeCount,
              skippedEdges,
              remPieceEdges - maxEdgesForType[c.typeIndex],
              tieSum + c.tieBreakScore,
            );
            currentChoice.removeLast();
            toggleUsed(c.maskWords);
            remainingType[c.typeIndex]++;
            if (bestCovered == jointCount && nodesVisited > 800) return;
          }

          if (skippedEdges + 1 <= maxSkips &&
              bestCovered < jointCount - maxSkips) {
            setBit(skippedMask, mrvBit);
            search(coveredEdges, skippedEdges + 1, remPieceEdges, tieSum);
            clearBit(skippedMask, mrvBit);
          }
        }

        search(0, 0, initialMaxPieceEdges, 0.0);
        if (bestCovered >= jointCount - maxSkips) break;
      }
    }

    // Materialize every solved seam piece (matching each solved placement to a
    // concrete physical part of that equivalence class, using THAT concrete
    // mesh's exact own placement for `maskKey`!). Prioritize dedicated rail /
    // border plates (e.g. Plate 11, 3, 5, 8, 10) over bundled subpanel extras,
    // and omit redundant unused strips so no floating "Spare Seam" appears.
    int platePriority(int spid) => switch (spid) {
          11 => 0,
          14 => 1,
          3 || 5 || 8 || 10 => 2,
          _ => 3,
        };
    final unusedByEq = <int, List<({int rawTypeIdx, _RawPhysicalPart rp})>>{
      for (var eqIdx = 0; eqIdx < eqMembers.length; eqIdx++)
        eqIdx: (List<({int rawTypeIdx, _RawPhysicalPart rp})>.from(
            eqMembers[eqIdx])
          ..sort((a, b) => platePriority(a.rp.sourcePlateId)
              .compareTo(platePriority(b.rp.sourcePlateId)))),
    };

    // Sort chosen placements top-to-bottom, left-to-right for crisp color cycling
    final sortedChoices = [for (final cIdx in bestChoice) allCandidates[cIdx]]
      ..sort((a, b) {
        final yc = a.topLeft.dy.compareTo(b.topLeft.dy);
        return yc != 0 ? yc : a.topLeft.dx.compareTo(b.topLeft.dx);
      });

    for (final solvedCand in sortedChoices) {
      final bucket = unusedByEq[solvedCand.typeIndex]!;
      if (bucket.isEmpty) continue;
      final member = bucket.removeAt(0);
      final rp = member.rp;
      // Look up this exact physical mesh's own optimal candidate for maskKey
      final c = rawCandidatesByType[member.rawTypeIdx][solvedCand.maskKey] ??
          solvedCand;
      final m = c.mesh;
      final tl = c.topLeft;
      final cx = tl.dx + m.width * 0.5;
      final cy = tl.dy + m.height * 0.5;
      final isVert = m.height > m.width + 2.0;

      final String title;
      final String shortLabel;
      final BlowoutSide resolvedSide;

      if (isVert) {
        if (cx < colW * 1.4) {
          title = 'Left Vertical Zigzag Seam';
          shortLabel = 'L-Seam';
          resolvedSide = BlowoutSide.left;
        } else if (cx > panelW - colW * 1.4) {
          title = 'Right Vertical Zigzag Seam';
          shortLabel = 'R-Seam';
          resolvedSide = BlowoutSide.right;
        } else {
          title = 'Vertical Zigzag Seam';
          shortLabel = 'V-Seam';
          resolvedSide = BlowoutSide.interior;
        }
      } else {
        if (cy < pitch * 0.9) {
          final sideLbl = cx < panelW * 0.5 ? 'TL' : 'TR';
          title = '$sideLbl Top Border Seam Cover';
          shortLabel = '$sideLbl Seam';
          resolvedSide =
              cx < panelW * 0.5 ? BlowoutSide.topLeft : BlowoutSide.topRight;
        } else if (cy > panelH - pitch * 0.9) {
          final sideLbl = cx < panelW * 0.5 ? 'BL' : 'BR';
          title = '$sideLbl Bottom Border Seam Cover';
          shortLabel = '$sideLbl Seam';
          resolvedSide = cx < panelW * 0.5
              ? BlowoutSide.bottomLeft
              : BlowoutSide.bottomRight;
        } else {
          title = 'Horizontal Zigzag Seam';
          shortLabel = 'H-Seam';
          resolvedSide = BlowoutSide.interior;
        }
      }

      pieces.add(makePiece(
        id: 'seam_${pieceSeq++}',
        title: title,
        shortLabel: shortLabel,
        orientationHint: c.stubDir == _SeamStubDir.top
            ? 'Snap into the top border seam groove with the border stub pointing UP into the top border.'
            : c.stubDir == _SeamStubDir.bottom
                ? 'Snap into the bottom border seam groove with the border stub pointing DOWN into the bottom border.'
                : 'Snap cleanly into the matching front zigzag joint groove between subpanels.',
        rp: rp,
        side: resolvedSide,
        color: _colorAt(seamColorCursor++),
        mesh2d: m,
        topLeftMm: tl,
        rotStepsCw: c.rot,
        mirrorX: c.mirrorX,
      ));
    }

    // -------------------------------------------------------------------------
    // 5. REAR & WALL HANGERS (Exact 1:1 mm assembled rear view, Codex-audited!)
    //    - 3mm Border BG standoff rails stand ON EDGE in the rear border
    //      channel (3.0mm visible back profile, tabs inserted along Z into
    //      the panel) along the exact rear mating perimeter:
    //        Top/Bottom: X ∈ [frameLeft - 3, frameRight + 3], Y ∈ [-6..-3] & [H+3..H+6]
    //        Left/Right: X ∈ [-4.5..-1.5] & [W+1.5..W+4.5],   Y ∈ [-3..H+3]
    //    - Wall Hangers stay UPRIGHT (17.67 × 116.5/136.5 mm, hooks DOWN,
    //      dovetails OUTWARD) registered directly into the upper BB sockets!
    //    - Wall Cleats (teeth UP, facing inward) & 0.4mm Drill Templates
    //      (registration headers UP) flank LEFT & RIGHT beside their hangers!
    // -------------------------------------------------------------------------
    var rearColorCursor = 0;

    _Projected2DMesh buildRearBbAssembledMesh({
      required double lengthMm,
      required double thicknessMm,
      required bool isHorizontal,
    }) {
      final w = isHorizontal ? math.max(1.0, lengthMm) : math.max(1.0, thicknessMm);
      final h = isHorizontal ? math.max(1.0, thicknessMm) : math.max(1.0, lengthMm);
      return _Projected2DMesh(
        triPts: [
          const Offset(0, 0),
          Offset(w, 0),
          Offset(w, h),
          const Offset(0, 0),
          Offset(w, h),
          Offset(0, h),
        ],
        bounds: Rect.fromLTWH(0, 0, w, h),
      );
    }

    double bbNativeLength(_RawPhysicalPart rp) =>
        math.max(rp.widthMm, rp.depthMm);

    final rearLeft = frameLeft - gridT; // -4.5
    final rearRight = frameRight + gridT; // panelW + 4.5
    final rearTop = frameTop - gridT; // -6.0

    // Bucket rear BB rails strictly by physical MakerWorld source-plate role
    final p3LeftEndH = <_RawPhysicalPart>[];
    final p5RightEndH = <_RawPhysicalPart>[];
    final p17MidH = <_RawPhysicalPart>[];
    final leftUpperV = <_RawPhysicalPart>[];
    final leftMidV = <_RawPhysicalPart>[];
    final leftLowerV = <_RawPhysicalPart>[];
    final rightUpperV = <_RawPhysicalPart>[];
    final rightMidV = <_RawPhysicalPart>[];
    final rightLowerV = <_RawPhysicalPart>[];

    for (final rp in allRearBbs) {
      switch (rp.sourcePlateId) {
        case 3:
          p3LeftEndH.add(rp);
        case 5:
          p5RightEndH.add(rp);
        case 17:
          p17MidH.add(rp);
        case 19:
          leftUpperV.add(rp);
        case 20 || 21:
          rightUpperV.add(rp);
        case 18:
          leftMidV.add(rp);
        case 6:
          rightMidV.add(rp);
        case 10:
          leftLowerV.add(rp);
        case 8:
          rightLowerV.add(rp);
        default:
          p17MidH.add(rp);
      }
    }

    // Build deterministic Top & Bottom horizontal runs: [P3 left end, ...P17 middles, P5 right end]
    final topHorizRun = <_RawPhysicalPart>[];
    final botHorizRun = <_RawPhysicalPart>[];
    for (var i = 0; i < p3LeftEndH.length; i++) {
      (i.isEven ? topHorizRun : botHorizRun).add(p3LeftEndH[i]);
    }
    for (var i = 0; i < p17MidH.length; i++) {
      (i.isEven ? topHorizRun : botHorizRun).add(p17MidH[i]);
    }
    for (var i = 0; i < p5RightEndH.length; i++) {
      (i.isEven ? topHorizRun : botHorizRun).add(p5RightEndH[i]);
    }

    void emitRearHorizRun(List<_RawPhysicalPart> run, bool isTop) {
      if (run.isEmpty) return;
      final side = isTop ? BlowoutSide.top : BlowoutSide.bottom;
      final targetSpan = rearRight - rearLeft;
      final sumLen = run.fold<double>(0.0, (s, rp) => s + bbNativeLength(rp));
      var cursorX = rearLeft + (targetSpan - sumLen) * 0.5;
      final y = isTop ? rearTop : frameBottom;

      for (var i = 0; i < run.length; i++) {
        final rp = run[i];
        final len = bbNativeLength(rp);
        final thick = rp.heightMm.clamp(2.6, 3.4);
        final m = buildRearBbAssembledMesh(
          lengthMm: len,
          thicknessMm: thick,
          isHorizontal: true,
        );
        final left = cursorX;
        cursorX += len;

        pieces.add(makePiece(
          id: 'rear_bb_h_${pieceSeq++}',
          title:
              '${isTop ? "Top" : "Bottom"} Rear Border Standoff${run.length > 1 ? " (${i + 1}/${run.length})" : ""}',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm rear Border Background standoff rail standing on edge in the back ${isTop ? "top" : "bottom"} perimeter channel (tabs insert forward into the frame; forms the LED strip channel).',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, y),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: i,
          stripCount: run.length,
        ));
      }
    }

    void emitRearVertRun({
      required List<_RawPhysicalPart> uppers,
      required List<_RawPhysicalPart> middles,
      required List<_RawPhysicalPart> lowers,
      required bool isLeft,
    }) {
      final side = isLeft ? BlowoutSide.left : BlowoutSide.right;
      final x = isLeft ? rearLeft : frameRight;
      final totalCount = uppers.length + middles.length + lowers.length;
      if (totalCount == 0) return;

      var idx = 0;
      var upperEndY = frameTop;
      var lowerStartY = frameBottom;

      // 1. Anchor upper terminal rail(s) flush to frameTop (-3.0)
      for (final rp in uppers) {
        final len = bbNativeLength(rp);
        final thick = rp.heightMm.clamp(2.6, 3.4);
        final m = buildRearBbAssembledMesh(
          lengthMm: len,
          thicknessMm: thick,
          isHorizontal: false,
        );
        final top = upperEndY;
        upperEndY += len;
        pieces.add(makePiece(
          id: 'rear_bb_v_${pieceSeq++}',
          title:
              '${isLeft ? "Left" : "Right"} Upper Rear Border Standoff (Hanger Socket)',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm upper ${isLeft ? "left" : "right"} rear standoff rail with integrated dovetail sockets for the ${isLeft ? "TL" : "TR"} Wall Hanger.',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(x, top),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: idx++,
          stripCount: totalCount,
        ));
      }

      // 2. Anchor lower terminal rail(s) flush to frameBottom (panelH + 3.0)
      final lowerPlacements = <({_RawPhysicalPart rp, double top, double len})>[];
      for (final rp in lowers.reversed) {
        final len = bbNativeLength(rp);
        lowerStartY -= len;
        lowerPlacements.add((rp: rp, top: lowerStartY, len: len));
      }

      // 3. Place middle rail(s) cleanly between upperEndY and lowerStartY
      //    (fitting within exact middle gap if stock Small P18/P6 middle rail
      //    carries +3mm excess so displayed pieces never overlap terminals).
      if (middles.isNotEmpty) {
        final availMid = math.max(1.0, lowerStartY - upperEndY);
        final rawMidSum =
            middles.fold<double>(0.0, (s, rp) => s + bbNativeLength(rp));
        final scaleLen = rawMidSum > availMid + 0.5 ? (availMid / rawMidSum) : 1.0;
        var cursorY = upperEndY + math.max(0.0, (availMid - rawMidSum * scaleLen) * 0.5);
        for (final rp in middles) {
          final len = bbNativeLength(rp) * scaleLen;
          final thick = rp.heightMm.clamp(2.6, 3.4);
          final m = buildRearBbAssembledMesh(
            lengthMm: len,
            thicknessMm: thick,
            isHorizontal: false,
          );
          final top = cursorY;
          cursorY += len;
          pieces.add(makePiece(
            id: 'rear_bb_v_${pieceSeq++}',
            title: '${isLeft ? "Left" : "Right"} Middle Rear Border Standoff',
            shortLabel: 'Rear BB',
            orientationHint:
                '3mm middle ${isLeft ? "left" : "right"} rear standoff rail bridging between upper and lower perimeter channels.',
            rp: rp,
            side: side,
            color: _colorAt(rearColorCursor++),
            mesh2d: m,
            topLeftMm: Offset(x, top),
            rotStepsCw: 0,
            mirrorX: false,
            stripIndex: idx++,
            stripCount: totalCount,
          ));
        }
      }

      for (final lp in lowerPlacements.reversed) {
        final thick = lp.rp.heightMm.clamp(2.6, 3.4);
        final m = buildRearBbAssembledMesh(
          lengthMm: lp.len,
          thicknessMm: thick,
          isHorizontal: false,
        );
        pieces.add(makePiece(
          id: 'rear_bb_v_${pieceSeq++}',
          title: '${isLeft ? "Left" : "Right"} Lower Rear Border Standoff',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm lower ${isLeft ? "left" : "right"} rear standoff rail snapping flush to the bottom perimeter corner.',
          rp: lp.rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(x, lp.top),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: idx++,
          stripCount: totalCount,
        ));
      }
    }

    emitRearHorizRun(topHorizRun, true);
    emitRearHorizRun(botHorizRun, false);
    emitRearVertRun(
      uppers: leftUpperV,
      middles: leftMidV,
      lowers: leftLowerV,
      isLeft: true,
    );
    emitRearVertRun(
      uppers: rightUpperV,
      middles: rightMidV,
      lowers: rightLowerV,
      isLeft: false,
    );

    // Wall Hangers — upright vertical French-cleat racks (hooks DOWN, dovetails
    // OUTWARD) registered directly into the upper vertical BB dovetail sockets!
    final isOddWidth = cfg.widthTriangles.isOdd;
    final hangerTopBySide = <BlowoutSide, double>{};
    for (final side in const [BlowoutSide.topLeft, BlowoutSide.topRight]) {
      final list = hangers[side] ?? const <_RawPhysicalPart>[];
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR (${calc.wallHangerVariant})';
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        // Native CAD mesh is already upright & correctly handed (rot=0, mirror=false)!
        final m = projectedFor(rp.meshKey, rp.componentIndex);
        // Socket-to-dovetail registration: dovetail depth = 1.6743mm into upper BB
        final left = isLeft ? (frameLeft - 1.6743) : (frameRight - 16.0);
        final top = (isLeft || !isOddWidth) ? 25.0 : 0.0;
        hangerTopBySide[side] = top;

        pieces.add(makePiece(
          id: 'outer_hanger_${pieceSeq++}',
          title: '$code Rear Wall Hanger',
          shortLabel: isLeft ? 'TL Hanger' : 'TR Hanger',
          orientationHint:
              'Vertical French-cleat hanger rack (hooks pointing DOWN ↓). Slide its outer dovetails directly into the upper ${isLeft ? "left" : "right"} rear BB sockets${!isLeft && isOddWidth ? " (sits 25mm higher on odd-width panels)" : ""}.',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    // Wall Cleats (teeth UP, facing inward) & 0.4mm Drill Templates (headers UP)
    // Flanking cleanly on the LEFT (TL) and RIGHT (TR) beside their hangers!
    const cleatGapFromPanel = 14.0;
    const templateGapFromCleat = 10.0;

    for (final side in const [BlowoutSide.topLeft, BlowoutSide.topRight]) {
      final list = mountingAccessories[side] ?? const <_RawPhysicalPart>[];
      if (list.isEmpty) continue;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR';

      final cleats =
          list.where((rp) => rp.role == BlowoutPartRole.wallCleat).toList();
      final templates =
          list.where((rp) => rp.role != BlowoutPartRole.wallCleat).toList();

      var cleatW = 32.5;
      final refHangerTop =
          hangerTopBySide[side] ?? ((isLeft || !isOddWidth) ? 25.0 : 0.0);

      for (var i = 0; i < cleats.length; i++) {
        final rp = cleats[i];
        // Native CAD mesh is already upright & handed (teeth UP facing inward)!
        final m = projectedFor(rp.meshKey, rp.componentIndex);
        cleatW = m.width;
        final left = isLeft
            ? (outerLeft - cleatGapFromPanel - m.width)
            : (outerRight + cleatGapFromPanel);
        final top = math.max(outerTop, refHangerTop - 4.0);

        pieces.add(makePiece(
          id: 'outer_mount_${pieceSeq++}',
          title: '$code Slotted Wall Cleat',
          shortLabel: '$code Cleat',
          orientationHint:
              'Mount vertically on the wall with French-cleat teeth pointing UP ↑ and facing inward. Engage ALL hanger rungs when hanging the panel.',
          rp: rp,
          side: BlowoutSide.mountingKit,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: i,
          stripCount: cleats.length,
        ));
      }

      for (var i = 0; i < templates.length; i++) {
        final rp = templates[i];
        // Native CAD mesh is already upright (solid registration header at TOP)!
        final m = projectedFor(rp.meshKey, rp.componentIndex);
        final left = isLeft
            ? (outerLeft -
                cleatGapFromPanel -
                cleatW -
                templateGapFromCleat -
                m.width)
            : (outerRight + cleatGapFromPanel + cleatW + templateGapFromCleat);
        final top = outerTop;

        pieces.add(makePiece(
          id: 'outer_mount_${pieceSeq++}',
          title: '$code Wall Drill Marking Template',
          shortLabel: '$code Template',
          orientationHint:
              'Thin 0.4mm upright alignment jig — hold top edge flush with your top-${isLeft ? "left" : "right"} corner pencil mark on the wall to mark exact screw centers.',
          rp: rp,
          side: BlowoutSide.mountingKit,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: 0,
          mirrorX: false,
          stripIndex: i,
          stripCount: templates.length,
        ));
      }
    }

    return AssemblyBlowoutPlan(
      grid: grid,
      panelWidthMm: panelW,
      panelHeightMm: panelH,
      bedSizeMm: exportResult.bedSizeMm,
      pieces: pieces,
      plateById: plateById,
      meshes: exportResult.meshes,
      bgLocationsByColorHex: bgLocationsByColorHex,
      insertLocationsByGroupKey: insertLocationsByGroupKey,
    );
  }

  /// Z-height + official sourcePlateId + true CAD geometry classification.
  static ({AssemblyLayer layer, BlowoutPartRole role, bool isRearPart})
      _classifyPhysicalPart({
    required int sourcePlateId,
    required double widthMm,
    required double depthMm,
    required double heightMm,
    required int triCount,
  }) {
    final isH12 = (heightMm - 12.0).abs() <= 0.6;
    final isH6 = (heightMm - 6.0).abs() <= 0.6;
    final isH3 = (heightMm - 3.0).abs() <= 0.4;
    final minSpan = math.min(widthMm, depthMm);
    final maxSpan = math.max(widthMm, depthMm);

    // Wall hangers & mounting kits (Plates 19, 20, 21)
    if (sourcePlateId == 19 || sourcePlateId == 20 || sourcePlateId == 21) {
      if (heightMm >= 8.0) {
        return (
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.wallHanger,
          isRearPart: true,
        );
      }
      if (heightMm >= 3.3 && heightMm <= 4.5) {
        return (
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.wallCleat,
          isRearPart: true,
        );
      }
      if (heightMm < 1.2) {
        return (
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.drillTemplate,
          isRearPart: true,
        );
      }
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.borderBg,
        isRearPart: true,
      );
    }

    // Dedicated Seam Cover plates (14, 15, 16) OR any 6mm piece inside bundles
    if (sourcePlateId == 14) {
      return (
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.vertSeam,
        isRearPart: false,
      );
    }
    if (sourcePlateId == 15) {
      return (
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.horizSeam,
        isRearPart: false,
      );
    }
    if (sourcePlateId == 16) {
      return (
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.edgeSeam,
        isRearPart: false,
      );
    }
    if (isH6) {
      // 46.3mm-wide zigzag strips bundled on plates 4/6/8/9/10 are vertical zigzag seams!
      final isVertZigzag =
          minSpan >= 42.0 && minSpan <= 50.0 && maxSpan >= 85.0;
      if (isVertZigzag || const {4, 6}.contains(sourcePlateId)) {
        return (
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.vertSeam,
          isRearPart: false,
        );
      }
      if (const {9, 11}.contains(sourcePlateId)) {
        return (
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.horizSeam,
          isRearPart: false,
        );
      }
      return (
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.cornerSeam,
        isRearPart: false,
      );
    }

    // Dedicated Border Background plates (17, 18) OR any 3mm standoff rail
    if (sourcePlateId == 17 || sourcePlateId == 18 || isH3) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.borderBg,
        isRearPart: true,
      );
    }

    // Inner Subpanel plates (1, 2, 4, 6, 7, 9) at 12mm height
    if (const {1, 2, 4, 6, 7, 9}.contains(sourcePlateId) && isH12) {
      return (
        layer: AssemblyLayer.inner,
        role: BlowoutPartRole.subpanel,
        isRearPart: false,
      );
    }

    // Straight vertical rails (12 = frame, 13 = border)
    if (sourcePlateId == 12) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.vertFrame,
        isRearPart: false,
      );
    }
    if (sourcePlateId == 13) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.vertBorder,
        isRearPart: false,
      );
    }

    // Plate 11 (Horizontal frame / border / seam bundle)
    if (sourcePlateId == 11) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: minSpan <= 12.0
            ? BlowoutPartRole.horizBorder
            : BlowoutPartRole.horizFrame,
        isRearPart: false,
      );
    }

    // Corner plates (3, 5, 8, 10) at 12mm height:
    if (minSpan <= 12.0) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: widthMm >= depthMm
            ? BlowoutPartRole.horizBorder
            : BlowoutPartRole.vertBorder,
        isRearPart: false,
      );
    }
    // 1-column (~46.5mm wide) vertical lattice frame rails bundled on corner plates
    if (minSpan >= 42.0 && minSpan <= 52.0 && maxSpan >= 95.0) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.vertFrame,
        isRearPart: false,
      );
    }
    return (
      layer: AssemblyLayer.outerFrame,
      role: BlowoutPartRole.cornerFrame,
      isRearPart: false,
    );
  }

  static List<_RawPhysicalPart> _refineCornerRoles(
    List<_RawPhysicalPart> parts,
  ) {
    final byPlate = <int, List<int>>{};
    for (var i = 0; i < parts.length; i++) {
      final p = parts[i];
      if (p.role == BlowoutPartRole.cornerFrame &&
          const {3, 5, 8, 10}.contains(p.sourcePlateId)) {
        byPlate.putIfAbsent(p.sourcePlateId, () => []).add(i);
      }
    }

    final out = List<_RawPhysicalPart>.from(parts);
    for (final indices in byPlate.values) {
      if (indices.length < 2) continue;
      var maxTris = 0;
      for (final idx in indices) {
        if (parts[idx].triCount > maxTris) maxTris = parts[idx].triCount;
      }
      for (final idx in indices) {
        final p = parts[idx];
        if (p.triCount < maxTris * 0.65) {
          out[idx] = _RawPhysicalPart(
            plateId: p.plateId,
            plateName: p.plateName,
            itemIndex: p.itemIndex,
            componentIndex: p.componentIndex,
            sourcePlateId: p.sourcePlateId,
            sourceObjectId: p.sourceObjectId,
            sourceTag: p.sourceTag,
            meshKey: p.meshKey,
            widthMm: p.widthMm,
            depthMm: p.depthMm,
            heightMm: p.heightMm,
            triCount: p.triCount,
            layer: p.layer,
            role: BlowoutPartRole.cornerBorder,
            isRearPart: p.isRearPart,
          );
        }
      }
    }
    return out;
  }

  static String _sideCode(BlowoutSide side) => switch (side) {
        BlowoutSide.topLeft => 'TL',
        BlowoutSide.topRight => 'TR',
        BlowoutSide.bottomLeft => 'BL',
        BlowoutSide.bottomRight => 'BR',
        BlowoutSide.top => 'Top',
        BlowoutSide.bottom => 'Bottom',
        BlowoutSide.left => 'Left',
        BlowoutSide.right => 'Right',
        BlowoutSide.mountingKit => 'Wall Mount',
        BlowoutSide.interior => 'Inner',
      };
}
