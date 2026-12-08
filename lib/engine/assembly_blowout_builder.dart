import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'mesh_builder.dart';
import 'panel_calculator.dart';
import 'plate_packer.dart';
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
  final List<Offset> assembledTriPtsMm;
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
    this.assembledTriPtsMm = const [],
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
  final Offset sourceOrigin;

  const _Projected2DMesh({
    required this.triPts,
    required this.bounds,
    this.sourceOrigin = Offset.zero,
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

  /// True for up-right / down-left bars (`n_+ = (0.5, sqrt3/2)`, `t_+ = (sqrt3/2, -0.5)`).
  /// False for down-right / up-left bars (`n_- = (-0.5, sqrt3/2)`, `t_- = (sqrt3/2, 0.5)`).
  final bool isPlusSlope;
  final double intercept; // p50 · n
  final double tMid; // p50 · t
  final int lineK; // integer lattice line index: intercept ≈ (lineK + 0.5) * colW

  const _LatticeEdge({
    required this.index,
    required this.a,
    required this.b,
    required this.p25,
    required this.p50,
    required this.p75,
    required this.touchesTopBorder,
    required this.touchesBottomBorder,
    required this.isPlusSlope,
    required this.intercept,
    required this.tMid,
    required this.lineK,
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
  final double colWidthMm;
  final double panelWidthMm;
  final double panelHeightMm;
  final Int16List _ownerCount;
  final Int16List _firstOwner;
  final Map<int, List<_LatticeEdge>> _plusLineBuckets;
  final Map<int, List<_LatticeEdge>> _minusLineBuckets;

  // Compact mapping for true seam edges S (ownerCount >= 2):
  List<int> _jointEdgeIndices = const [];
  Map<int, int> _edgeToJointBit = const {};

  _KumikoEdgeGraph._({
    required this.allEdges,
    required this.colWidthMm,
    required this.panelWidthMm,
    required this.panelHeightMm,
    required this._plusLineBuckets,
    required this._minusLineBuckets,
  })  : _ownerCount = Int16List(allEdges.length),
        _firstOwner = Int16List(allEdges.length)..fillRange(0, allEdges.length, -1);

  factory _KumikoEdgeGraph.fromGrid(KumikoGrid grid) {
    final edges = <_LatticeEdge>[];
    final seen = <String>{};
    final panelH = grid.innerHeightMm;
    final colW = grid.colWidthMm;
    final sqrt3 = math.sqrt(3.0);
    final halfSqrt3 = sqrt3 * 0.5;
    final plusBuckets = <int, List<_LatticeEdge>>{};
    final minusBuckets = <int, List<_LatticeEdge>>{};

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
      final p50 = Offset.lerp(a, b, 0.50)!;
      final isPlus = (b.dx - a.dx) * (b.dy - a.dy) < 0.0;
      final nx = isPlus ? 0.5 : -0.5;
      final ny = halfSqrt3;
      final tx = halfSqrt3;
      final ty = isPlus ? -0.5 : 0.5;
      final intercept = p50.dx * nx + p50.dy * ny;
      final tMid = p50.dx * tx + p50.dy * ty;
      final lineK = ((intercept / colW) - 0.5).round();
      final edge = _LatticeEdge(
        index: edges.length,
        a: a,
        b: b,
        p25: Offset.lerp(a, b, 0.25)!,
        p50: p50,
        p75: Offset.lerp(a, b, 0.75)!,
        touchesTopBorder: math.min(a.dy, b.dy) <= 1.5,
        touchesBottomBorder: math.max(a.dy, b.dy) >= panelH - 1.5,
        isPlusSlope: isPlus,
        intercept: intercept,
        tMid: tMid,
        lineK: lineK,
      );
      edges.add(edge);
      (isPlus ? plusBuckets : minusBuckets)
          .putIfAbsent(lineK, () => <_LatticeEdge>[])
          .add(edge);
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
      colWidthMm: colW,
      panelWidthMm: grid.innerWidthMm,
      panelHeightMm: panelH,
      plusLineBuckets: plusBuckets,
      minusLineBuckets: minusBuckets,
    );
  }

  /// Exact O(1) lookup of the lattice edge matching a translated seam strut
  /// centerline `(isPlusSlope, bWorld, tMidWorld)`. Returns null if off-line
  /// (> [lineTolMm]) or if no lattice edge sits at [tMidWorld] (within [tTolMm]).
  _LatticeEdge? lookupEdgeByLine({
    required bool isPlusSlope,
    required double bWorld,
    required double tMidWorld,
    double lineTolMm = 0.08,
    double tTolMm = 5.0,
  }) {
    final k = ((bWorld / colWidthMm) - 0.5).round();
    final expectedB = (k + 0.5) * colWidthMm;
    if ((bWorld - expectedB).abs() > lineTolMm) return null;
    final bucket =
        isPlusSlope ? _plusLineBuckets[k] : _minusLineBuckets[k];
    if (bucket == null) return null;
    _LatticeEdge? best;
    var bestDt = tTolMm;
    for (final e in bucket) {
      final dt = (e.tMid - tMidWorld).abs();
      if (dt < bestDt) {
        bestDt = dt;
        best = e;
      }
    }
    return best;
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
    // Border-stubbed horizontal seams protrude ~4.73mm past a multiple of 25mm
    // (29.73mm, 54.73mm). Stubless flush-ended seams sit at 25*k - 0.03mm
    // (e.g. 49.97mm -> rem ≈ 24.97mm) or 25*k + 3.46mm (28.46mm).
    if (rem <= 4.1 || rem >= 8.0) return _SeamStubDir.none;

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

/// One paired-flank diagonal strut centerline extracted from a 6mm seam cover's
/// assembled-front 2D cap mesh.
class _SeamStrut {
  final bool isPlusSlope;
  final double b; // centerline intercept along n_+ or n_-
  final double t0;
  final double t1;
  final double tMid;

  const _SeamStrut({
    required this.isPlusSlope,
    required this.b,
    required this.t0,
    required this.t1,
    required this.tMid,
  });
}

/// Precomputed CCW 2D triangle array + per-triangle AABBs for fast, exact
/// Sutherland-Hodgman 2D triangle-triangle overlap checks (`0.0 mm²` invariant).
class _MeshTriCache {
  final int count;
  final double width;
  final double height;
  // Packed 6 doubles per triangle: ax, ay, bx, by, cx, cy (always CCW: cross > 0)
  final Float64List coords;
  // Packed 4 doubles per triangle: minX, minY, maxX, maxY
  final Float64List aabbs;

  const _MeshTriCache({
    required this.count,
    required this.width,
    required this.height,
    required this.coords,
    required this.aabbs,
  });

  factory _MeshTriCache.fromMesh(_Projected2DMesh mesh) {
    final pts = mesh.triPts;
    final rawCount = pts.length ~/ 3;
    final tmpCoords = <double>[];
    final tmpAabbs = <double>[];

    for (var i = 0; i < rawCount; i++) {
      final a = pts[i * 3];
      var b = pts[i * 3 + 1];
      var c = pts[i * 3 + 2];
      final cross =
          (b.dx - a.dx) * (c.dy - a.dy) - (c.dx - a.dx) * (b.dy - a.dy);
      if (cross.abs() <= 1e-8) continue;
      if (cross < 0.0) {
        final swap = b;
        b = c;
        c = swap;
      }
      tmpCoords
        ..add(a.dx)
        ..add(a.dy)
        ..add(b.dx)
        ..add(b.dy)
        ..add(c.dx)
        ..add(c.dy);
      final minX = math.min(a.dx, math.min(b.dx, c.dx));
      final maxX = math.max(a.dx, math.max(b.dx, c.dx));
      final minY = math.min(a.dy, math.min(b.dy, c.dy));
      final maxY = math.max(a.dy, math.max(b.dy, c.dy));
      tmpAabbs
        ..add(minX)
        ..add(minY)
        ..add(maxX)
        ..add(maxY);
    }

    return _MeshTriCache(
      count: tmpCoords.length ~/ 6,
      width: mesh.width,
      height: mesh.height,
      coords: Float64List.fromList(tmpCoords),
      aabbs: Float64List.fromList(tmpAabbs),
    );
  }

  /// Fast exact point-in-CCW-triangle-mesh test in local coordinates.
  bool containsPoint(double x, double y) {
    for (var i = 0; i < count; i++) {
      final ib = i * 4;
      if (x < aabbs[ib] - 1e-6 ||
          x > aabbs[ib + 2] + 1e-6 ||
          y < aabbs[ib + 1] - 1e-6 ||
          y > aabbs[ib + 3] + 1e-6) {
        continue;
      }
      final ic = i * 6;
      final ax = coords[ic];
      final ay = coords[ic + 1];
      final bx = coords[ic + 2];
      final by = coords[ic + 3];
      final cx = coords[ic + 4];
      final cy = coords[ic + 5];
      if ((bx - ax) * (y - ay) - (by - ay) * (x - ax) >= -1e-9 &&
          (cx - bx) * (y - by) - (cy - by) * (x - bx) >= -1e-9 &&
          (ax - cx) * (y - cy) - (ay - cy) * (x - cx) >= -1e-9) {
        return true;
      }
    }
    return false;
  }
}

class _SeamCandidate {
  final int typeIndex;
  final String maskKey;
  final _Projected2DMesh mesh;
  final _MeshTriCache triCache;
  final int canonicalRot;
  final Offset topLeft;
  final _SeamStubDir stubDir;
  final Uint32List maskWords;
  final List<int> jointBits;
  final double tieBreakScore;

  const _SeamCandidate({
    required this.typeIndex,
    required this.maskKey,
    required this.mesh,
    required this.triCache,
    required this.canonicalRot,
    required this.topLeft,
    required this.stubDir,
    required this.maskWords,
    required this.jointBits,
    required this.tieBreakScore,
  });

  int get edgeCount => jointBits.length;
  double get minX => topLeft.dx;
  double get minY => topLeft.dy;
  double get maxX => topLeft.dx + mesh.width;
  double get maxY => topLeft.dy + mesh.height;
}

/// Builds a 100% real-shape, 1:1 millimeter, color-coded Assembly Schema
/// directly from the compiled `.3mf` [ThreeMfExportResult]'s real CAD meshes!
class AssemblyBlowoutBuilder {
  static Color _colorAt(int index) =>
      kAssemblyPartColors[((index % kAssemblyPartColors.length) +
              kAssemblyPartColors.length) %
          kAssemblyPartColors.length];

  /// Maps a point in the preview mesh's CAD coordinates to its assembled cell.
  /// Uses the same projection, reflection and rigid rotation as the diagram.
  static Offset meshPointInPanel(Mesh3D mesh, BlowoutPiece piece, Vec3 point) {
    final base = _projectMeshTopDown(mesh, piece.componentIndex);
    var p = Offset(point.x, -point.y) - base.sourceOrigin - base.bounds.center;
    if (piece.mirrorX) p = Offset(-p.dx, p.dy);
    final turn = (piece.displayRotDeg / 90).round() % 4;
    final rotated = switch (turn) {
      0 => p, 1 => Offset(-p.dy, p.dx), 2 => -p, _ => Offset(p.dy, -p.dx),
    };
    final extent = turn.isOdd ? Offset(base.height, base.width) : Offset(base.width, base.height);
    return piece.assembledBoundsMm.topLeft + rotated + extent / 2;
  }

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
      sourceOrigin: Offset(minX, minY),
      bounds: Rect.fromLTWH(
        0,
        0,
        math.max(1e-3, maxX - minX),
        math.max(1e-3, maxY - minY),
      ),
    );
  }

  /// Projects a face-down printed 6mm seam cover after applying its FIXED
  /// physical 3D front-face turnover `F(x, y, z) = (x, -y, -z)` (`det = +1`).
  ///
  /// Every 6mm seam cover is printed cap-down at `Z-min` with underside grooves
  /// facing `+Z`. Applying `F` turns the smooth front cap upward (`nz' = -nz > 0`)
  /// and projects `(x', -y') = (x, +y)` in screen coordinates. This is a single
  /// fixed 3D rigid turnover — the solver then uses ONLY in-plane rotations
  /// `rot ∈ {0, 1, 2, 3}` with `mirrorX = false`.
  static _Projected2DMesh _projectMeshFrontTurnover(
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
      // Under F(x, y, z) = (x, -y, -z), nz' = -nz > 0 selects the Z-min cap!
      if (nz >= -1e-6) continue;
      final nLenSq = nx * nx + ny * ny + nz * nz;
      if (nz * nz < 0.12 * nLenSq) continue;

      // Screen (x', -y') = (a.x, -(-a.y)) = (a.x, +a.y)
      final pa = Offset(a.x, a.y);
      final pb = Offset(b.x, b.y);
      final pc = Offset(c.x, c.y);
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
      return _projectMeshTopDown(mesh, componentIndex);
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

  /// Extracts exact paired-flank diagonal strut centerlines from an oriented
  /// 2D seam cap mesh. Opposite flanks ~3.0mm apart with >= 12mm tangent
  /// overlap are paired to recover exact centerline intercepts `b = (b1+b2)/2`.
  static ({List<_SeamStrut> plusStruts, List<_SeamStrut> minusStruts})
      _extractSeamStruts(_Projected2DMesh mesh, double colW) {
    final sqrt3 = math.sqrt(3.0);
    final halfSqrt3 = sqrt3 * 0.5;
    final pts = mesh.triPts;

    // 1. Extract outer boundary edges via unordered quantized edge count == 1
    final edgeCnt = <String, int>{};
    final edgePts = <String, (Offset, Offset)>{};
    String qPt(Offset p) =>
        '${(p.dx * 1000.0).round()},${(p.dy * 1000.0).round()}';

    for (var i = 0; i + 2 < pts.length; i += 3) {
      final a = pts[i];
      final b = pts[i + 1];
      final c = pts[i + 2];
      for (final (u, v) in [(a, b), (b, c), (c, a)]) {
        final qu = qPt(u);
        final qv = qPt(v);
        if (qu == qv) continue;
        final key = qu.compareTo(qv) <= 0 ? '$qu|$qv' : '$qv|$qu';
        edgeCnt[key] = (edgeCnt[key] ?? 0) + 1;
        edgePts[key] = (u, v);
      }
    }

    final bEdges = <(Offset, Offset)>[];
    edgeCnt.forEach((key, cnt) {
      if (cnt == 1) bEdges.add(edgePts[key]!);
    });

    List<_SeamStrut> collectFamily({
      required bool isPlus,
      required double nx,
      required double ny,
      required double tx,
      required double ty,
    }) {
      final segs = <({double b, double t0, double t1})>[];
      for (final (u, v) in bEdges) {
        final dx = v.dx - u.dx;
        final dy = v.dy - u.dy;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len < 3.0) continue;
        final dn = (dx * nx + dy * ny).abs() / len;
        if (dn > 0.02) continue;
        final b = ((u.dx + v.dx) * 0.5) * nx + ((u.dy + v.dy) * 0.5) * ny;
        var t0 = u.dx * tx + u.dy * ty;
        var t1 = v.dx * tx + v.dy * ty;
        if (t0 > t1) {
          final tmp = t0;
          t0 = t1;
          t1 = tmp;
        }
        segs.add((b: b, t0: t0, t1: t1));
      }
      if (segs.isEmpty) return const [];

      segs.sort((a, b) => a.b.compareTo(b.b));
      final clusters = <List<({double b, double t0, double t1})>>[];
      for (final s in segs) {
        if (clusters.isNotEmpty && (s.b - clusters.last.first.b).abs() < 0.05) {
          clusters.last.add(s);
        } else {
          clusters.add([s]);
        }
      }

      final flanks = <({double b, double t0, double t1})>[];
      for (final cl in clusters) {
        cl.sort((a, b) => a.t0.compareTo(b.t0));
        final merged = <({double b, double t0, double t1, double w})>[];
        for (final s in cl) {
          final w = s.t1 - s.t0;
          if (merged.isNotEmpty && s.t0 <= merged.last.t1 + 0.25) {
            final prev = merged.last;
            final nw = prev.w + w;
            merged[merged.length - 1] = (
              b: (prev.b * prev.w + s.b * w) / nw,
              t0: prev.t0,
              t1: math.max(prev.t1, s.t1),
              w: nw,
            );
          } else {
            merged.add((b: s.b, t0: s.t0, t1: s.t1, w: w));
          }
        }
        for (final f in merged) {
          if (f.t1 - f.t0 >= 15.0) {
            flanks.add((b: f.b, t0: f.t0, t1: f.t1));
          }
        }
      }

      // Pair ALL opposite flanks ~3.0mm apart with >= 12mm tangent overlap.
      // Note: a continuous multi-edge outer flank (e.g. 99.6mm on oid=88) can
      // pair against multiple inner split flanks (46.5mm + 50.0mm), and any
      // paired span >= 75mm splits cleanly into ~50mm lattice-edge sub-struts!
      final pitchMm = colW * 2.0 / sqrt3;
      final out = <_SeamStrut>[];
      for (var i = 0; i < flanks.length; i++) {
        final fi = flanks[i];
        for (var j = i + 1; j < flanks.length; j++) {
          final fj = flanks[j];
          final gapErr = ((fj.b - fi.b).abs() - 3.0).abs();
          if (gapErr >= 0.25) continue;
          final ovStart = math.max(fi.t0, fj.t0);
          final ovEnd = math.min(fi.t1, fj.t1);
          final ovLen = ovEnd - ovStart;
          if (ovLen < 12.0) continue;

          final bMid = (fi.b + fj.b) * 0.5;
          final subCount = math.max(1, (ovLen / pitchMm).round());
          final step = ovLen / subCount;
          for (var s = 0; s < subCount; s++) {
            final st0 = ovStart + s * step;
            final st1 = st0 + step;
            final stMid = (st0 + st1) * 0.5;
            // Deduplicate if already emitted on same centerline & edge slot
            var dup = false;
            for (final existing in out) {
              if ((existing.b - bMid).abs() < 0.25 &&
                  (existing.tMid - stMid).abs() < 12.0) {
                dup = true;
                break;
              }
            }
            if (!dup) {
              out.add(_SeamStrut(
                isPlusSlope: isPlus,
                b: bMid,
                t0: st0,
                t1: st1,
                tMid: stMid,
              ));
            }
          }
        }
      }
      return out;
    }

    final plus = collectFamily(
      isPlus: true,
      nx: 0.5,
      ny: halfSqrt3,
      tx: halfSqrt3,
      ty: -0.5,
    );
    final minus = collectFamily(
      isPlus: false,
      nx: -0.5,
      ny: halfSqrt3,
      tx: halfSqrt3,
      ty: 0.5,
    );

    // Reject orientations whose parallel struts don't sit on integer multiples of colW
    if (plus.isEmpty || minus.isEmpty) {
      return (plusStruts: const [], minusStruts: const []);
    }
    final b0p = plus.first.b;
    for (final s in plus) {
      final d = (s.b - b0p) / colW;
      if ((d - d.round()).abs() * colW > 0.08) {
        return (plusStruts: const [], minusStruts: const []);
      }
    }
    final b0m = minus.first.b;
    for (final s in minus) {
      final d = (s.b - b0m) / colW;
      if ((d - d.round()).abs() * colW > 0.08) {
        return (plusStruts: const [], minusStruts: const []);
      }
    }

    return (plusStruts: plus, minusStruts: minus);
  }

  /// Detects whether a horizontal seam cap (`width > height + 5mm`) carries a
  /// blunt ~1.73mm vertical flat cut ("double-cut end") at its extreme left
  /// (`x ≈ 0`) and/or extreme right (`x ≈ width`). Such wall-terminated ends
  /// are CAD-designed to sit flush against the panel's outer vertical frame
  /// walls (`x = frameLeft` / `x = frameRight`) and must NEVER appear in the
  /// interior of the panel!
  static ({bool leftWallFlat, bool rightWallFlat}) _detectHorizWallFlats(
    _Projected2DMesh mesh,
  ) {
    if (mesh.width <= mesh.height + 5.0) {
      return (leftWallFlat: false, rightWallFlat: false);
    }
    final pts = mesh.triPts;
    final edgeCnt = <String, int>{};
    final edgePts = <String, (Offset, Offset)>{};
    String qPt(Offset p) =>
        '${(p.dx * 1000.0).round()},${(p.dy * 1000.0).round()}';

    for (var i = 0; i + 2 < pts.length; i += 3) {
      final a = pts[i];
      final b = pts[i + 1];
      final c = pts[i + 2];
      for (final (u, v) in [(a, b), (b, c), (c, a)]) {
        final qu = qPt(u);
        final qv = qPt(v);
        if (qu == qv) continue;
        final key = qu.compareTo(qv) <= 0 ? '$qu|$qv' : '$qv|$qu';
        edgeCnt[key] = (edgeCnt[key] ?? 0) + 1;
        edgePts[key] = (u, v);
      }
    }

    var leftFlat = false;
    var rightFlat = false;
    final w = mesh.width;
    edgeCnt.forEach((key, cnt) {
      if (cnt != 1) return;
      final (u, v) = edgePts[key]!;
      if ((u.dx - v.dx).abs() > 0.03) return;
      final dy = (u.dy - v.dy).abs();
      if (dy < 1.2 || dy > 2.2) return;
      final x = (u.dx + v.dx) * 0.5;
      if (x <= 0.15) leftFlat = true;
      if (x >= w - 0.15) rightFlat = true;
    });
    return (leftWallFlat: leftFlat, rightWallFlat: rightFlat);
  }

  /// Computes a canonical rigid-rotation-invariant 2D vertex signature (0.02mm
  /// resolution) for a seam cap mesh so ONLY truly rigidly congruent meshes
  /// share an inventory equivalence class (never merging different miters!).
  static ({String sig, int deltaToCanonical, List<String> rotSigs})
      _canonicalCapSignature(_Projected2DMesh baseFront) {
    final rotSigs = <String>[];
    var bestRot = 0;
    String? bestSig;

    for (var rot = 0; rot < 4; rot++) {
      final m = baseFront.transformed(rotStepsCw: rot, mirrorX: false);
      final uniq = <String>{};
      for (final p in m.triPts) {
        final qx = (p.dx * 50.0).round();
        final qy = (p.dy * 50.0).round();
        uniq.add('$qx,$qy');
      }
      final sorted = uniq.toList()..sort();
      final s = sorted.join(';');
      rotSigs.add(s);
      if (bestSig == null || s.compareTo(bestSig) < 0) {
        bestSig = s;
        bestRot = rot;
      }
    }
    return (
      sig: bestSig!,
      deltaToCanonical: bestRot,
      rotSigs: rotSigs,
    );
  }

  // Reusable zero-allocation scratch buffers for 2D triangle-triangle clipping
  static final Float64List _clipInX = Float64List(12);
  static final Float64List _clipInY = Float64List(12);
  static final Float64List _clipOutX = Float64List(12);
  static final Float64List _clipOutY = Float64List(12);

  /// Exact 2D intersection area (in mm²) of two CCW triangles `(a0,a1,a2)` and
  /// `(b0,b1,b2)` via Sutherland-Hodgman half-plane clipping.
  static double _ccwTriIntersectionAreaMm2(
    double a0x,
    double a0y,
    double a1x,
    double a1y,
    double a2x,
    double a2y,
    double b0x,
    double b0y,
    double b1x,
    double b1y,
    double b2x,
    double b2y,
  ) {
    var n = 3;
    _clipInX[0] = b0x;
    _clipInY[0] = b0y;
    _clipInX[1] = b1x;
    _clipInY[1] = b1y;
    _clipInX[2] = b2x;
    _clipInY[2] = b2y;

    for (var edge = 0; edge < 3; edge++) {
      final double ex0, ey0, ex1, ey1;
      if (edge == 0) {
        ex0 = a0x;
        ey0 = a0y;
        ex1 = a1x;
        ey1 = a1y;
      } else if (edge == 1) {
        ex0 = a1x;
        ey0 = a1y;
        ex1 = a2x;
        ey1 = a2y;
      } else {
        ex0 = a2x;
        ey0 = a2y;
        ex1 = a0x;
        ey1 = a0y;
      }
      final edx = ex1 - ex0;
      final edy = ey1 - ey0;

      var outN = 0;
      var px = _clipInX[n - 1];
      var py = _clipInY[n - 1];
      var sp = edx * (py - ey0) - edy * (px - ex0);

      for (var i = 0; i < n; i++) {
        final qx = _clipInX[i];
        final qy = _clipInY[i];
        final sq = edx * (qy - ey0) - edy * (qx - ex0);
        final pIn = sp >= 0.0;
        final qIn = sq >= 0.0;

        if (pIn != qIn) {
          final denom = sp - sq;
          if (denom.abs() > 1e-18) {
            final t = sp / denom;
            _clipOutX[outN] = px + (qx - px) * t;
            _clipOutY[outN] = py + (qy - py) * t;
            outN++;
          }
        }
        if (qIn) {
          _clipOutX[outN] = qx;
          _clipOutY[outN] = qy;
          outN++;
        }
        px = qx;
        py = qy;
        sp = sq;
      }

      if (outN < 3) return 0.0;
      for (var i = 0; i < outN; i++) {
        _clipInX[i] = _clipOutX[i];
        _clipInY[i] = _clipOutY[i];
      }
      n = outN;
    }

    var area2 = 0.0;
    var j = n - 1;
    for (var i = 0; i < n; i++) {
      area2 += _clipInX[j] * _clipInY[i] - _clipInX[i] * _clipInY[j];
      j = i;
    }
    return area2.abs() * 0.5;
  }

  /// Fast exact test: returns true iff two placed 2D meshes share any positive
  /// solid intersection area (`> [areaEpsMm2]`, allowing exact boundary contact
  /// and designed 0.025–0.05mm CAD clearances).
  static bool _meshesOverlap2D(
    _MeshTriCache a,
    Offset offA,
    _MeshTriCache b,
    Offset offB, {
    double areaEpsMm2 = 1e-4,
  }) {
    const aabbEps = 1e-4;
    if (offA.dx + a.width <= offB.dx + aabbEps ||
        offB.dx + b.width <= offA.dx + aabbEps ||
        offA.dy + a.height <= offB.dy + aabbEps ||
        offB.dy + b.height <= offA.dy + aabbEps) {
      return false;
    }

    final dx = offB.dx - offA.dx;
    final dy = offB.dy - offA.dy;
    final aCoords = a.coords;
    final aAabbs = a.aabbs;
    final bCoords = b.coords;
    final bAabbs = b.aabbs;
    final aCount = a.count;
    final bCount = b.count;

    for (var i = 0; i < aCount; i++) {
      final ia = i * 4;
      final aMinX = aAabbs[ia];
      final aMinY = aAabbs[ia + 1];
      final aMaxX = aAabbs[ia + 2];
      final aMaxY = aAabbs[ia + 3];
      final ic = i * 6;
      final a0x = aCoords[ic];
      final a0y = aCoords[ic + 1];
      final a1x = aCoords[ic + 2];
      final a1y = aCoords[ic + 3];
      final a2x = aCoords[ic + 4];
      final a2y = aCoords[ic + 5];

      for (var j = 0; j < bCount; j++) {
        final jb = j * 4;
        if (aMaxX <= bAabbs[jb] + dx + aabbEps ||
            bAabbs[jb + 2] + dx <= aMinX + aabbEps ||
            aMaxY <= bAabbs[jb + 1] + dy + aabbEps ||
            bAabbs[jb + 3] + dy <= aMinY + aabbEps) {
          continue;
        }
        final jc = j * 6;
        final area = _ccwTriIntersectionAreaMm2(
          a0x,
          a0y,
          a1x,
          a1y,
          a2x,
          a2y,
          bCoords[jc] + dx,
          bCoords[jc + 1] + dy,
          bCoords[jc + 2] + dx,
          bCoords[jc + 3] + dy,
          bCoords[jc + 4] + dx,
          bCoords[jc + 5] + dy,
        );
        if (area > areaEpsMm2) return true;
      }
    }
    return false;
  }

  /// Computes exact total 2D pairwise solid intersection area (in mm²) between
  /// two world-space triangle lists (used by automated zero-overlap invariant
  /// verification tests).
  static double meshPairOverlapAreaMm2(
    List<Offset> trisA,
    List<Offset> trisB,
  ) {
    if (trisA.length < 3 || trisB.length < 3) return 0.0;
    final cacheA = _MeshTriCache.fromMesh(
      _Projected2DMesh(triPts: trisA, bounds: Rect.zero),
    );
    final cacheB = _MeshTriCache.fromMesh(
      _Projected2DMesh(triPts: trisB, bounds: Rect.zero),
    );
    var total = 0.0;
    const aabbEps = 1e-6;
    for (var i = 0; i < cacheA.count; i++) {
      final ia = i * 4;
      final aMinX = cacheA.aabbs[ia];
      final aMinY = cacheA.aabbs[ia + 1];
      final aMaxX = cacheA.aabbs[ia + 2];
      final aMaxY = cacheA.aabbs[ia + 3];
      final ic = i * 6;
      for (var j = 0; j < cacheB.count; j++) {
        final jb = j * 4;
        if (aMaxX <= cacheB.aabbs[jb] + aabbEps ||
            cacheB.aabbs[jb + 2] <= aMinX + aabbEps ||
            aMaxY <= cacheB.aabbs[jb + 1] + aabbEps ||
            cacheB.aabbs[jb + 3] <= aMinY + aabbEps) {
          continue;
        }
        final jc = j * 6;
        total += _ccwTriIntersectionAreaMm2(
          cacheA.coords[ic],
          cacheA.coords[ic + 1],
          cacheA.coords[ic + 2],
          cacheA.coords[ic + 3],
          cacheA.coords[ic + 4],
          cacheA.coords[ic + 5],
          cacheB.coords[jc],
          cacheB.coords[jc + 1],
          cacheB.coords[jc + 2],
          cacheB.coords[jc + 3],
          cacheB.coords[jc + 4],
          cacheB.coords[jc + 5],
        );
      }
    }
    return total;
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

      if (isFaceDownPrinted) {
        // A corner border must present both continuous walls to its corner.
        // Raw area plus the inner-panel width estimate can incorrectly rotate
        // a long L-border onto its short arm (notably Medium TR, column 1).
        final horizontal = needTop ? em.top : em.bottom;
        final vertical = needLeft ? em.left : em.right;
        final otherHorizontal = needTop ? em.bottom : em.top;
        final otherVertical = needLeft ? em.right : em.left;
        score = horizontal / cand.width + vertical / cand.height -
            1.15 * (otherHorizontal / cand.width + otherVertical / cand.height);
      }

      // Gentle width tie-breaker when both arms have similar thickness
      if (expectedWidthMm != null && expectedWidthMm > 0) {
        final err = (cand.width - expectedWidthMm).abs();
        score -= err * (isFaceDownPrinted ? 0.001 : 8.0);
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

  /// Consume the same solver synchronously for offline validation.
  static AssemblyBlowoutPlan build({
    required KumikoProject project,
    required KumikoGrid grid,
    required PanelCalculationResult calc,
    required ThreeMfExportResult exportResult,
  }) {
    return _build(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: exportResult,
    ) as AssemblyBlowoutPlan;
  }

  // Weak keys keep only plans whose compiled meshes are still in use. Config
  // and cells distinguish callers that reuse an export result for a new design.
  static final _planCache = Expando<({
    PanelConfig config,
    Map<String, TriangleCellDesign> cells,
    AssemblyBlowoutPlan plan,
  })>();

  /// Time-slice the actual seam search, including backtracking, on
  /// every platform (compute/isolate alone would still block Flutter Web).
  static Future<AssemblyBlowoutPlan> buildAsync({
    required KumikoProject project,
    required KumikoGrid grid,
    required PanelCalculationResult calc,
    required ThreeMfExportResult exportResult,
    bool Function()? isCancelled,
  }) async {
    void checkCancelled() {
      if (isCancelled?.call() == true) throw const PackCancelledException();
    }
    checkCancelled();
    final cached = _planCache[exportResult];
    if (cached != null &&
        identical(cached.config, project.config) &&
        identical(cached.cells, project.cells)) {
      return cached.plan;
    }
    // Let navigation and the loading indicator render before starting work.
    await Future<void>.delayed(Duration.zero);
    checkCancelled();
    final plan = await _build(
      project: project,
      grid: grid,
      calc: calc,
      exportResult: exportResult,
      asynchronous: true,
      checkCancelled: checkCancelled,
    );
    checkCancelled();
    _planCache[exportResult] = (
      config: project.config,
      cells: project.cells,
      plan: plan,
    );
    return plan;
  }

  static FutureOr<AssemblyBlowoutPlan> _build({
    required KumikoProject project,
    required KumikoGrid grid,
    required PanelCalculationResult calc,
    required ThreeMfExportResult exportResult,
    bool asynchronous = false,
    void Function()? checkCancelled,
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

    // Cache fixed-turnover assembled-front 2D cap projections for 6mm seams
    final seamFrontProjCache = <String, _Projected2DMesh>{};
    _Projected2DMesh projectedSeamFrontFor(String meshKey, int? compIdx) {
      final key = '$meshKey|${compIdx ?? -1}';
      return seamFrontProjCache.putIfAbsent(key, () {
        final mesh = exportResult.meshes[meshKey];
        if (mesh == null || mesh.isEmpty) {
          return const _Projected2DMesh(
            triPts: [],
            bounds: Rect.fromLTWH(0, 0, 10, 10),
          );
        }
        return _projectMeshFrontTurnover(mesh, compIdx);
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
          final placement = mesh.borderPlacement;
          final cls = placement == null ? _classifyPhysicalPart(
            sourcePlateId: spid,
            widthMm: mesh.widthMm,
            depthMm: mesh.depthMm,
            heightMm: mesh.heightMm,
            triCount: mesh.triangles.length,
          ) : (layer: AssemblyLayer.outerFrame,
              role: BlowoutPartRole.values.byName(placement.role), isRearPart: false);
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
        assembledTriPtsMm: rp.layer == AssemblyLayer.seamCovers
            ? [
                for (final p in mesh2d.triPts)
                  Offset(topLeftMm.dx + p.dx, topLeftMm.dy + p.dy),
              ]
            : const [],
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
        final placement = exportResult.meshes[rp.meshKey]?.borderPlacement;
        final oriented = placement == null ? _orientCornerPiece(
          base: base,
          side: side,
          isFaceDownPrinted: true,
          expectedWidthMm: isLeft ? leftColSpanMm + borderW : rightColSpanMm + borderW,
        ) : (mesh: base.transformed(rotStepsCw: placement.rotationSteps, mirrorX: placement.mirrorX),
            rotStepsCw: placement.rotationSteps, mirrorX: placement.mirrorX);
        final m = oriented.mesh;
        final left = placement?.bounds.left ?? (isLeft ? outerLeft : (outerRight - m.width));
        final top = placement?.bounds.top ?? (isTop ? outerTop : (outerBottom - m.height));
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

      final explicit = isBorder && list.every((p) => exportResult.meshes[p.meshKey]?.borderPlacement != null);
      final partitioned = explicit ? (
        sideA: list.where((p) => exportResult.meshes[p.meshKey]!.borderPlacement!.side == BlowoutSide.top.name).toList(),
        sideB: list.where((p) => exportResult.meshes[p.meshKey]!.borderPlacement!.side == BlowoutSide.bottom.name).toList(),
      ) : _partitionRailsByExactSpan<_RawPhysicalPart>(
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
            if (explicit) { return exportResult.meshes[a.meshKey]!.borderPlacement!.bounds.left
                .compareTo(exportResult.meshes[b.meshKey]!.borderPlacement!.bounds.left);
            }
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
              oriented: explicit ? (
                mesh: projectedFor(rp.meshKey, rp.componentIndex).transformed(
                  rotStepsCw: exportResult.meshes[rp.meshKey]!.borderPlacement!.rotationSteps,
                  mirrorX: exportResult.meshes[rp.meshKey]!.borderPlacement!.mirrorX),
                rotStepsCw: exportResult.meshes[rp.meshKey]!.borderPlacement!.rotationSteps,
                mirrorX: exportResult.meshes[rp.meshKey]!.borderPlacement!.mirrorX,
              ) : _orientEdgePiece(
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
          final placement = exportResult.meshes[rp.meshKey]?.borderPlacement;
          final left = placement?.bounds.left ?? cursorX;
          cursorX += m.width;
          final top = placement?.bounds.top ?? (isTop
              ? (isBorder
                  ? outerTop
                  : frameTop - frameOuterDovetailOverhangMm)
              : ((isBorder
                      ? outerBottom
                      : frameBottom + frameOuterDovetailOverhangMm) -
                  m.height));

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

      final explicit = isBorder && list.every((p) => exportResult.meshes[p.meshKey]?.borderPlacement != null);
      final partitioned = explicit ? (
        sideA: list.where((p) => exportResult.meshes[p.meshKey]!.borderPlacement!.side == BlowoutSide.left.name).toList(),
        sideB: list.where((p) => exportResult.meshes[p.meshKey]!.borderPlacement!.side == BlowoutSide.right.name).toList(),
      ) : _partitionRailsByExactSpan<_RawPhysicalPart>(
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
            if (explicit) { return exportResult.meshes[a.meshKey]!.borderPlacement!.bounds.top
                .compareTo(exportResult.meshes[b.meshKey]!.borderPlacement!.bounds.top);
            }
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
              oriented: explicit ? (
                mesh: projectedFor(rp.meshKey, rp.componentIndex).transformed(
                  rotStepsCw: exportResult.meshes[rp.meshKey]!.borderPlacement!.rotationSteps,
                  mirrorX: exportResult.meshes[rp.meshKey]!.borderPlacement!.mirrorX),
                rotStepsCw: exportResult.meshes[rp.meshKey]!.borderPlacement!.rotationSteps,
                mirrorX: exportResult.meshes[rp.meshKey]!.borderPlacement!.mirrorX,
              ) : _orientEdgePiece(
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
          final placement = exportResult.meshes[rp.meshKey]?.borderPlacement;
          final top = placement?.bounds.top ?? cursorY;
          cursorY += m.height;
          final left = placement?.bounds.left ?? (isLeft
              ? (isBorder
                  ? outerLeft
                  : frameLeft - frameOuterDovetailOverhangMm)
              : ((isBorder
                      ? outerRight
                      : frameRight + frameOuterDovetailOverhangMm) -
                  m.width));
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
    // 4. LAYER 3: SEAM COVERS — Exact Continuous Lattice-Datum & Zero-Overlap
    //    Miter-Safe Disjoint Cover Solver (Codex-verified across all 123 seams)!
    //    - Applies the fixed physical 3D front-face turnover F(x,y,z)=(x,-y,-z)
    //      ONCE per seam, then allows ONLY rigid in-plane rotations (mirrorX=false).
    //    - Computes exact continuous (tx, ty) directly from paired diagonal
    //      flank centerlines (< 0.001mm strut alignment, zero coarse grid drift).
    //    - Preserves every distinct miter shape & bevel orientation (merges
    //      inventory ONLY when 2D front-cap vertices are rigidly congruent to
    //      0.02mm — never merging different lengths/miters by edge mask!).
    //    - Precomputes an exact pairwise 2D triangle-clipping conflict graph
    //      forbidding ANY positive-area solid overlap (> 1e-4 mm²), while
    //      preserving designed 0.025–0.050mm CAD miter clearances!
    // -------------------------------------------------------------------------
    edgeGraph.finalizeJoints();
    var seamColorCursor = 4;

    final jointCount = edgeGraph.jointCount;
    final wordCount = edgeGraph.wordCount;
    final sqrt3 = math.sqrt(3.0);
    final halfSqrt3 = sqrt3 * 0.5;

    // 4a. Group physical seam parts ONLY by exact rigid 2D cap congruence
    //     (0.02mm vertex tolerance). Distinct miter shapes stay strictly separate!
    final eqSigToIndex = <String, int>{};
    final eqCounts = <int>[];
    final eqCanonicalBase = <_Projected2DMesh>[];
    final eqMembers =
        <List<({_RawPhysicalPart rp, int deltaToCanonical})>>[];

    for (final rp in seamParts) {
      final baseFront = projectedSeamFrontFor(rp.meshKey, rp.componentIndex);
      final canon = _canonicalCapSignature(baseFront);
      var eqIdx = eqSigToIndex[canon.sig];
      if (eqIdx == null) {
        eqIdx = eqCounts.length;
        eqSigToIndex[canon.sig] = eqIdx;
        eqCounts.add(0);
        eqCanonicalBase.add(
          baseFront.transformed(
            rotStepsCw: canon.deltaToCanonical,
            mirrorX: false,
          ),
        );
        eqMembers.add(<({_RawPhysicalPart rp, int deltaToCanonical})>[]);
      }
      eqCounts[eqIdx]++;
      eqMembers[eqIdx].add((
        rp: rp,
        deltaToCanonical: canon.deltaToCanonical,
      ));
    }

    // Collect all +-slope joint edges in S for exact datum anchoring
    final plusJointEdges = <_LatticeEdge>[
      for (var bit = 0; bit < jointCount; bit++)
        if (edgeGraph.jointEdgeAt(bit).isPlusSlope) edgeGraph.jointEdgeAt(bit),
    ];

    // 4b. Enumerate ALL exact-datum, strictly joint-only rigid candidates
    final allCandidates = <_SeamCandidate>[];
    final candsByJointBit = List.generate(jointCount, (_) => <int>[]);

    for (var eqIdx = 0; eqIdx < eqCounts.length; eqIdx++) {
      final canonBase = eqCanonicalBase[eqIdx];
      // Track exact geometric duplicates across 180°-symmetric rotations only:
      // key = '$maskKey|$qx|$qy|$rotVertexSig'
      final seenGeomPlacement = <String>{};

      for (var rot = 0; rot < 4; rot++) {
        final cand = canonBase.transformed(rotStepsCw: rot, mirrorX: false);
        if (cand.width > (frameRight - frameLeft) + 12.0 ||
            cand.height > (frameBottom - frameTop) + 12.0) {
          continue;
        }

        final struts = _extractSeamStruts(cand, colW);
        if (struts.plusStruts.isEmpty || struts.minusStruts.isEmpty) continue;

        final stubDir = _KumikoEdgeGraph.detectBorderStub(cand);
        final wallFlats = _detectHorizWallFlats(cand);
        final triCache = _MeshTriCache.fromMesh(cand);

        // Compute normalized vertex signature for exact 180°-symmetry dedup
        final uniqVerts = <String>{
          for (final p in cand.triPts)
            '${(p.dx * 50.0).round()},${(p.dy * 50.0).round()}',
        }.toList()
          ..sort();
        final rotVertSig = uniqVerts.join(';');

        final p0 = struts.plusStruts.first;
        final m0 = struts.minusStruts.first;
        final allStruts = <_SeamStrut>[
          ...struts.plusStruts,
          ...struts.minusStruts,
        ];

        final seenDatum = <String>{};
        for (final anchorEdge in plusJointEdges) {
          final kPlus = anchorEdge.lineK;
          final dPlus = (kPlus + 0.5) * colW - p0.b;
          final dMinusApprox =
              (dPlus - sqrt3 * (anchorEdge.tMid - p0.tMid)) * 0.5;
          final kMinusCenter =
              (((m0.b + dMinusApprox) / colW) - 0.5).round();

          for (var dk = -1; dk <= 1; dk++) {
            final kMinus = kMinusCenter + dk;
            if (!seenDatum.add('$kPlus|$kMinus')) continue;

            final dMinus = (kMinus + 0.5) * colW - m0.b;
            final tx = dPlus - dMinus;
            final ty = (dPlus + dMinus) / sqrt3;

            // LAW 1 — Strict inner-frame boundary check: NO seam tip may ever
            // protrude past the solid outer frame walls (frameLeft/frameRight)!
            if (tx < frameLeft - 0.15 ||
                tx + cand.width > frameRight + 0.15 ||
                ty < frameTop - 0.25 ||
                ty + cand.height > frameBottom + 0.25) {
              continue;
            }

            // LAW 2 — Double-cut (~1.73mm vertical flat) ends on horizontal
            // seams are outer-wall terminations and MUST sit flush against
            // frameLeft or frameRight (never in the interior of the panel!).
            if (wallFlats.leftWallFlat && (tx - frameLeft).abs() > 0.25) {
              continue;
            }
            if (wallFlats.rightWallFlat &&
                ((tx + cand.width) - frameRight).abs() > 0.25) {
              continue;
            }

            // Strict border-stub check: top-stubbed ONLY on top border (-Y),
            // bottom-stubbed ONLY on bottom border (+Y).
            if (stubDir == _SeamStubDir.top && ty > frameTop + 3.5) continue;
            if (stubDir == _SeamStubDir.bottom &&
                ty + cand.height < frameBottom - 3.5) {
              continue;
            }

            // Validate EVERY diagonal strut centerline of this seam against S!
            final jointBitsSet = <int>{};
            var allOnJoints = true;
            for (final st in allStruts) {
              final nx = st.isPlusSlope ? 0.5 : -0.5;
              final ny = halfSqrt3;
              final tDirX = halfSqrt3;
              final tDirY = st.isPlusSlope ? -0.5 : 0.5;
              final bWorld = st.b + tx * nx + ty * ny;
              final tWorld = st.tMid + tx * tDirX + ty * tDirY;
              final matched = edgeGraph.lookupEdgeByLine(
                isPlusSlope: st.isPlusSlope,
                bWorld: bWorld,
                tMidWorld: tWorld,
              );
              if (matched == null) {
                allOnJoints = false;
                break;
              }
              final bit = edgeGraph.jointBitForEdge(matched.index);
              if (bit == null || !jointBitsSet.add(bit)) {
                allOnJoints = false;
                break;
              }
            }
            if (!allOnJoints || jointBitsSet.length != allStruts.length) {
              continue;
            }

            final jointBits = jointBitsSet.toList()..sort();
            final maskKey = jointBits.join(',');
            final geomKey =
                '$maskKey|${(tx * 20.0).round()}|${(ty * 20.0).round()}|$rotVertSig';
            if (!seenGeomPlacement.add(geomKey)) continue;

            final words = Uint32List(wordCount);
            for (final bit in jointBits) {
              words[bit >> 5] |= (1 << (bit & 31));
            }

            // Deterministic quality tie-breaker (all candidates have <0.001mm datum accuracy)
            var tieScore = jointBits.length * 4.0;
            if (stubDir != _SeamStubDir.none) {
              tieScore += 12.0;
            } else if (cand.width > cand.height + 2.0) {
              final onBorder =
                  ty <= frameTop + 6.0 || ty + cand.height >= frameBottom - 6.0;
              if (!onBorder) tieScore += 8.0;
            }
            // Mild deterministic spatial order tie-breaker
            tieScore -= (ty * 1e-4 + tx * 1e-6);

            final cIdx = allCandidates.length;
            allCandidates.add(_SeamCandidate(
              typeIndex: eqIdx,
              maskKey: maskKey,
              mesh: cand,
              triCache: triCache,
              canonicalRot: rot,
              topLeft: Offset(tx, ty),
              stubDir: stubDir,
              maskWords: words,
              jointBits: jointBits,
              tieBreakScore: tieScore,
            ));
            for (final bit in jointBits) {
              candsByJointBit[bit].add(cIdx);
            }
          }
        }
      }
    }

    // Sort candidate lists per joint bit deterministically: larger seams & cleaner ties first
    for (final list in candsByJointBit) {
      list.sort((a, b) {
        final ca = allCandidates[a];
        final cb = allCandidates[b];
        final ec = cb.edgeCount.compareTo(ca.edgeCount);
        if (ec != 0) return ec;
        final tc = cb.tieBreakScore.compareTo(ca.tieBreakScore);
        if (tc != 0) return tc;
        return a.compareTo(b);
      });
    }

    // Build lattice-vertex incidence tables + cached uncovered miter-junction
    // area evaluator so the solver picks matching long+short miter chiralities
    // (eliminating ~3.5mm / 10.6mm² collinear short+short diamond gaps!).
    int vKeyOf(Offset p) =>
        ((p.dx * 10.0).round() + 20000) * 40000 + ((p.dy * 10.0).round() + 20000);
    final vertexPos = <int, Offset>{};
    final vertexBits = <int, List<int>>{};
    for (var bit = 0; bit < jointCount; bit++) {
      final e = edgeGraph.jointEdgeAt(bit);
      for (final p in [e.a, e.b]) {
        final k = vKeyOf(p);
        vertexPos[k] = p;
        (vertexBits[k] ??= <int>[]).add(bit);
      }
    }
    final candVerts = <List<int>>[
      for (final c in allCandidates)
        {
          for (final bit in c.jointBits) ...[
            vKeyOf(edgeGraph.jointEdgeAt(bit).a),
            vKeyOf(edgeGraph.jointEdgeAt(bit).b),
          ],
        }.toList(growable: false),
    ];

    // Open area (mm²) of the 3mm joint-strut strips meeting at a lattice vertex
    // (r = 3.6mm) not covered by [cands]. <= 0.2mm² = designed CAD clearance;
    // ~1.5mm² = T-sliver, ~6.7mm² = split bend, ~10.6mm² = short+short diamond.
    final gapCache = <String, double>{};
    double junctionGapMm2(int vKey, List<int> cands) {
      if (cands.length < 2) return 0.0;
      final sorted = List<int>.from(cands)..sort();
      final key = '$vKey|${sorted.join(',')}';
      final hit = gapCache[key];
      if (hit != null) return hit;

      final v = vertexPos[vKey]!;
      final dirs = <Offset>[];
      for (final cIdx in sorted) {
        for (final bit in allCandidates[cIdx].jointBits) {
          final e = edgeGraph.jointEdgeAt(bit);
          final Offset o;
          if (vKeyOf(e.a) == vKey) {
            o = e.b;
          } else if (vKeyOf(e.b) == vKey) {
            o = e.a;
          } else {
            continue;
          }
          final d = o - v;
          dirs.add(d / d.distance);
        }
      }

      const r = 3.6;
      const step = 0.15;
      final half = gridT * 0.5;
      final n = (r / step).floor();
      var open = 0.0;
      for (var i = -n; i <= n; i++) {
        final x = i * step;
        for (var j = -n; j <= n; j++) {
          final y = j * step;
          if (x * x + y * y > r * r) continue;
          var inStrip = false;
          for (var dIdx = 0; dIdx < dirs.length; dIdx++) {
            final d = dirs[dIdx];
            if (x * d.dx + y * d.dy >= 0.0 &&
                (y * d.dx - x * d.dy).abs() <= half) {
              inStrip = true;
              break;
            }
          }
          if (!inStrip) continue;
          final px = v.dx + x;
          final py = v.dy + y;
          var covered = false;
          for (var k = 0; k < sorted.length; k++) {
            final sc = allCandidates[sorted[k]];
            if (sc.triCache.containsPoint(
              px - sc.topLeft.dx,
              py - sc.topLeft.dy,
            )) {
              covered = true;
              break;
            }
          }
          if (!covered) open += step * step;
        }
      }
      return gapCache[key] = open;
    }

    // 4c. Precompute exact pairwise 2D geometric conflict graph (AABB + exact
    //     Sutherland-Hodgman triangle clipping > 1e-4 mm²). Only pairs with
    //     disjoint edge masks and overlapping AABBs need narrow-phase clipping.
    final numCands = allCandidates.length;
    final geoConflicts = List.generate(numCands, (_) => <int>[]);

    bool masksDisjoint(Uint32List a, Uint32List b) {
      for (var w = 0; w < wordCount; w++) {
        if ((a[w] & b[w]) != 0) return false;
      }
      return true;
    }

    // Bucket candidates into coarse 2D spatial cells (~80mm) for fast broad-phase
    const bucketMm = 80.0;
    final spatialBuckets = <int, List<int>>{};
    for (var i = 0; i < numCands; i++) {
      final c = allCandidates[i];
      final bx0 = (c.minX / bucketMm).floor();
      final bx1 = (c.maxX / bucketMm).floor();
      final by0 = (c.minY / bucketMm).floor();
      final by1 = (c.maxY / bucketMm).floor();
      for (var bx = bx0; bx <= bx1; bx++) {
        for (var by = by0; by <= by1; by++) {
          final key = (bx + 1000) * 2000 + (by + 1000);
          spatialBuckets.putIfAbsent(key, () => <int>[]).add(i);
        }
      }
    }

    final checkedPair = <int>{};
    for (final bucket in spatialBuckets.values) {
      final len = bucket.length;
      for (var ii = 0; ii < len; ii++) {
        final i = bucket[ii];
        final ci = allCandidates[i];
        for (var jj = ii + 1; jj < len; jj++) {
          final j = bucket[jj];
          final lo = i < j ? i : j;
          final hi = i < j ? j : i;
          final pairKey = lo * numCands + hi;
          if (!checkedPair.add(pairKey)) continue;
          final cj = allCandidates[j];

          // Fast world AABB reject
          if (ci.maxX <= cj.minX + 1e-4 ||
              cj.maxX <= ci.minX + 1e-4 ||
              ci.maxY <= cj.minY + 1e-4 ||
              cj.maxY <= ci.minY + 1e-4) {
            continue;
          }
          // Skip pairs already excluded by shared edge coverage
          if (!masksDisjoint(ci.maskWords, cj.maskWords)) continue;

          // Exact 2D triangle-clipping miter-collision narrow phase
          if (_meshesOverlap2D(
            ci.triCache,
            ci.topLeft,
            cj.triCache,
            cj.topLeft,
          )) {
            geoConflicts[i].add(j);
            geoConflicts[j].add(i);
          }
        }
      }
    }

    // Compute max edges any single piece of each congruence class can cover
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

    // 4d. Iterative-Deepening MRV Bitset Solver with Exact Geometric Conflict
    //     Propagation & Zero-Candidate Lookahead Pruning!
    final remainingType = List<int>.from(eqCounts);
    final usedMask = Uint32List(wordCount);
    final skippedMask = Uint32List(wordCount);
    final geoBlockedCount = Int32List(numCands);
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

    final placedAtVertex = <int, List<int>>{};
    var bestGapMm2 = double.infinity;
    var bestWorstJunctionMm2 = double.infinity;
    const gapFreeJunctionMm2 = 0.5; // > designed-clearance residual (<= 0.2mm²)

    ({double sum, double worst}) closedJunctionGap() {
      var sum = 0.0;
      var worst = 0.0;
      placedAtVertex.forEach((vk, list) {
        if (list.length < 2) return;
        for (final b in vertexBits[vk]!) {
          if (!isBitSet(usedMask, b) && !isBitSet(skippedMask, b)) return;
        }
        final g = junctionGapMm2(vk, list);
        sum += g;
        if (g > worst) worst = g;
      });
      return (sum: sum, worst: worst);
    }

    double localJunctionGap(int cIdx) {
      var s = 0.0;
      for (final vk in candVerts[cIdx]) {
        final l = placedAtVertex[vk];
        if (l != null && l.isNotEmpty) {
          s += junctionGapMm2(vk, [...l, cIdx]);
        }
      }
      return s;
    }

    Iterable<void> solveSteps() sync* {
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
          var nodesAfterHit = 0;
          final passNodeBudget = maxSkips <= 2 ? 120000 : 30000;

          bool searchDone() =>
              bestCovered >= jointCount - maxSkips &&
              nodesAfterHit > 300 &&
              bestWorstJunctionMm2 <= gapFreeJunctionMm2;

          // Explicit DFS continuation stack preserves the exact search order and
          // backtracking state, while allowing a pause between search nodes.
          final pending = <void Function()>[];
          void search(
            int coveredEdges,
            int skippedEdges,
            int remPieceEdges,
            double tieSum,
          ) {
            if (nodesVisited >= passNodeBudget) return;
            if (searchDone()) return;
            nodesVisited++;
            if (bestCovered >= jointCount - maxSkips) nodesAfterHit++;

            if (skippedEdges > maxSkips) return;
            final targetMin = math.max(bestCovered, jointCount - maxSkips);
            if (jointCount - skippedEdges < targetMin) return;
            if (coveredEdges + remPieceEdges < targetMin) return;

            final closed = closedJunctionGap();
            if (jointCount - skippedEdges == bestCovered &&
                closed.sum >= bestGapMm2 - 1e-9) {
              return;
            }

            // Scan uncovered, unskipped joint edges:
            // - Count ALL 0-option dead edges for instant multi-edge pruning!
            // - Pick the MRV edge with the fewest legal non-conflicting candidates.
            var mrvBit = -1;
            var mrvCount = 1000000;
            List<int>? mrvOptions;
            final forcedDeadBits = <int>[];

            for (var bit = 0; bit < jointCount; bit++) {
              if (isBitSet(usedMask, bit) || isBitSet(skippedMask, bit)) continue;
              final opts = <int>[];
              for (final cIdx in candsByJointBit[bit]) {
                if (geoBlockedCount[cIdx] > 0) continue;
                final c = allCandidates[cIdx];
                if (remainingType[c.typeIndex] <= 0) continue;
                if (overlapsUsed(c.maskWords)) continue;
                opts.add(cIdx);
              }
              if (opts.isEmpty) {
                forcedDeadBits.add(bit);
                if (skippedEdges + forcedDeadBits.length > maxSkips) {
                  return; // Instant dead-end prune!
                }
              } else if (opts.length < mrvCount) {
                mrvCount = opts.length;
                mrvBit = bit;
                mrvOptions = opts;
              }
            }

            // Batch-skip any forced 0-option edges in one recursion step
            if (forcedDeadBits.isNotEmpty) {
              for (final b in forcedDeadBits) {
                setBit(skippedMask, b);
              }
              pending.add(() {
                for (final b in forcedDeadBits) {
                  clearBit(skippedMask, b);
                }
              });
              pending.add(() => search(
                coveredEdges,
                skippedEdges + forcedDeadBits.length,
                remPieceEdges,
                tieSum,
              ));
              return;
            }

            if (mrvBit == -1) {
              if (coveredEdges > bestCovered ||
                  (coveredEdges == bestCovered &&
                      (closed.sum < bestGapMm2 - 1e-9 ||
                          ((closed.sum - bestGapMm2).abs() <= 1e-9 &&
                              tieSum > bestTieScore)))) {
                bestCovered = coveredEdges;
                bestGapMm2 = closed.sum;
                bestWorstJunctionMm2 = closed.worst;
                bestTieScore = tieSum;
                bestChoice = List<int>.from(currentChoice);
              }
              return;
            }

            // Order MRV options by lowest local miter-junction gap first (stable on ties)
            final ranked = [
              for (var k = 0; k < mrvOptions!.length; k++)
                (
                  c: mrvOptions[k],
                  g: (localJunctionGap(mrvOptions[k]) * 10.0).round(),
                  k: k,
                ),
            ]..sort((a, b) => a.g != b.g ? a.g.compareTo(b.g) : a.k.compareTo(b.k));

            // Push in reverse visit order. Every child is followed by its undo
            // before the next sibling can run, including dead ends and budgets.
            pending.add(() {
              if (searchDone()) return;
              if (skippedEdges + 1 <= maxSkips &&
                  (bestCovered < jointCount - maxSkips ||
                      bestWorstJunctionMm2 > gapFreeJunctionMm2)) {
                setBit(skippedMask, mrvBit);
                pending.add(() => clearBit(skippedMask, mrvBit));
                pending.add(() => search(
                  coveredEdges, skippedEdges + 1, remPieceEdges, tieSum,
                ));
              }
            });
            for (final r in ranked.reversed) {
              pending.add(() {
                if (searchDone()) return;
                final cIdx = r.c;
                final c = allCandidates[cIdx];
                remainingType[c.typeIndex]--;
                toggleUsed(c.maskWords);
                final conflicts = geoConflicts[cIdx];
                for (var k = 0; k < conflicts.length; k++) {
                  geoBlockedCount[conflicts[k]]++;
                }
                currentChoice.add(cIdx);
                for (final vk in candVerts[cIdx]) {
                  (placedAtVertex[vk] ??= <int>[]).add(cIdx);
                }
                pending.add(() {
                  for (final vk in candVerts[cIdx]) {
                    placedAtVertex[vk]!.removeLast();
                  }
                  currentChoice.removeLast();
                  for (var k = 0; k < conflicts.length; k++) {
                    geoBlockedCount[conflicts[k]]--;
                  }
                  toggleUsed(c.maskWords);
                  remainingType[c.typeIndex]++;
                });
                pending.add(() => search(
                  coveredEdges + c.edgeCount,
                  skippedEdges,
                  remPieceEdges - maxEdgesForType[c.typeIndex],
                  tieSum + c.tieBreakScore,
                ));
              });
            }
          }

          pending.add(() => search(0, 0, initialMaxPieceEdges, 0.0));
          while (pending.isNotEmpty) {
            pending.removeLast()();
            yield null;
          }
          if (bestCovered >= jointCount - maxSkips) break;
        }
      }
    }

    AssemblyBlowoutPlan finish() {
      // 4e. Materialize EVERY solved seam using its EXACT rigidly congruent mesh
      //     and EXACT solved orientation/translation (never substituting a
      //     different miter shape!). Omit unused strips (zero Spare Seams).
      int platePriority(int spid) => switch (spid) {
            11 => 0,
            14 => 1,
            3 || 5 || 8 || 10 => 2,
            _ => 3,
          };
      final unusedByEq =
          <int, List<({_RawPhysicalPart rp, int deltaToCanonical})>>{
        for (var eqIdx = 0; eqIdx < eqMembers.length; eqIdx++)
          eqIdx: (List<({_RawPhysicalPart rp, int deltaToCanonical})>.from(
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

      for (final c in sortedChoices) {
        final bucket = unusedByEq[c.typeIndex]!;
        if (bucket.isEmpty) continue;
        final member = bucket.removeAt(0);
        final rp = member.rp;
        final actualRot = (member.deltaToCanonical + c.canonicalRot) % 4;
        final m = projectedSeamFrontFor(rp.meshKey, rp.componentIndex)
            .transformed(rotStepsCw: actualRot, mirrorX: false);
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
          rotStepsCw: actualRot,
          mirrorX: false,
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

    if (!asynchronous) {
      for (final _ in solveSteps()) {}
      return finish();
    }
    return () async {
      // Give the UI a frame after CAD preparation, then time-slice the search.
      await Future<void>.delayed(Duration.zero);
      checkCancelled?.call();
      final slice = Stopwatch()..start();
      for (final _ in solveSteps()) {
        checkCancelled?.call();
        if (slice.elapsedMilliseconds >= 8) {
          await Future<void>.delayed(Duration.zero);
          checkCancelled?.call();
          slice.reset();
        }
      }
      checkCancelled?.call();
      return finish();
    }();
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
    // Short horizontal half-triangle combs are also bundled with the wider
    // corner variants (e.g. Medium TR object 365). They are straight frame
    // extensions, not extra corner borders to stack over the corner itself.
    if (minSpan >= 25.0 && minSpan <= 32.0 && maxSpan >= 40.0) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: BlowoutPartRole.horizFrame,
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
