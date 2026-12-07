import 'dart:math' as math;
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
        AssemblyLayerFilter.inner => piece.layer == AssemblyLayer.inner,
        AssemblyLayerFilter.outerFrame =>
          piece.layer == AssemblyLayer.outerFrame && !piece.isRearPart,
        AssemblyLayerFilter.seamCovers => piece.layer == AssemblyLayer.seamCovers,
        AssemblyLayerFilter.rearMount => piece.isRearPart,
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

  /// Tight 1:1 mm bounding box covering all visible real CAD meshes + panel.
  Rect sceneBoundsFor(AssemblyLayerFilter filter, [double spread = 0.0]) {
    var minX = -12.0;
    var minY = -12.0;
    var maxX = panelWidthMm + 12.0;
    var maxY = panelHeightMm + 12.0;

    for (final p in pieces) {
      if (!filter.includesPiece(p)) continue;
      final r = p.assembledBoundsMm.inflate(8.0);
      if (r.left < minX) minX = r.left;
      if (r.top < minY) minY = r.top;
      if (r.right > maxX) maxX = r.right;
      if (r.bottom > maxY) maxY = r.bottom;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }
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
        math.max(4.0, mesh2d.width),
        math.max(4.0, mesh2d.height),
      );
      final labelPt = mesh2d.solidLabelAnchorAt(
        topLeftMm,
        preferredLocal: preferredLocalLabel,
      );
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
    for (final list in innerBySourcePlate.values) {
      list.sort((a, b) {
        final c0 = a.sourceObjectId.compareTo(b.sourceObjectId);
        if (c0 != 0) return c0;
        final c1 = a.plateId.compareTo(b.plateId);
        if (c1 != 0) return c1;
        return a.itemIndex.compareTo(b.itemIndex);
      });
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

      final perSlot = math.max(1, (parts.length / slots.length).round());
      var cursor = 0;

      for (var sIdx = 0; sIdx < slots.length; sIdx++) {
        final slot = slots[sIdx];
        final slotRect = Rect.fromLTWH(
          slot.startTriCol * colW,
          slot.startTriRow * pitch,
          slot.triCols * colW,
          slot.triRows * pitch,
        );
        final remainingSlots = slots.length - sIdx;
        final remainingParts = parts.length - cursor;
        final takeCount = sIdx == slots.length - 1
            ? remainingParts
            : math.min(
                perSlot,
                math.max(1, remainingParts - (remainingSlots - 1)),
              );
        if (takeCount <= 0) continue;

        final slotParts = parts.sublist(cursor, cursor + takeCount);
        cursor += takeCount;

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

          // Exact 1:1 mm alignment on the Kumiko grid:
          // Leftmost column snaps flush to frameLeft; rightmost snaps flush to
          // frameRight; middle columns align to slot.startTriCol * colW!
          double leftMm;
          if (slot.colIdx == 0) {
            leftMm = frameLeft;
          } else if (slot.colIdx == calc.nCols - 1) {
            leftMm = frameRight - mesh2d.width;
          } else {
            leftMm = slot.startTriCol * colW - gridT * 0.5;
          }

          double topMm;
          if (slotParts.length == 1) {
            if (slot.rowIdx == 0) {
              topMm = frameTop;
            } else if (slot.rowIdx == calc.nRows - 1) {
              topMm = frameBottom - mesh2d.height;
            } else {
              topMm = slotRect.center.dy - mesh2d.height * 0.5;
            }
          } else {
            final stepY =
                (slotRect.height - mesh2d.height) /
                    math.max(1, slotParts.length - 1);
            topMm = slotRect.top + k * stepY;
          }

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
    final horizBbs = <_RawPhysicalPart>[];
    final vertBbs = <_RawPhysicalPart>[];
    final cornerBbs = <BlowoutSide, List<_RawPhysicalPart>>{};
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
          if (rp.sourcePlateId == 17) {
            horizBbs.add(rp);
          } else if (rp.sourcePlateId == 18 ||
              rp.sourcePlateId == 6 ||
              rp.sourcePlateId == 19 ||
              rp.sourcePlateId == 20 ||
              rp.sourcePlateId == 21) {
            // Plates 19/20/21 bundle the vertical upper-left/upper-right rear standoffs!
            vertBbs.add(rp);
          } else if (cSide != null) {
            cornerBbs.putIfAbsent(cSide, () => []).add(rp);
          } else {
            horizBbs.add(rp);
          }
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

    // 3a. Corner Frames (face-up printed, snapped flush to frameRect corners)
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
        final left = isLeft ? frameLeft : (frameRight - m.width);
        final top = isTop ? frameTop : (frameBottom - m.height);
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
    void emitHorizRails(
      List<_RawPhysicalPart> list, {
      required bool isBorder,
      required String roleTitle,
      required String shortLabel,
      required String hint,
    }) {
      if (list.isEmpty) return;
      final topList = <_RawPhysicalPart>[];
      final botList = <_RawPhysicalPart>[];
      for (var i = 0; i < list.length; i++) {
        (i.isEven ? topList : botList).add(list[i]);
      }

      void emitEdge(List<_RawPhysicalPart> edgeParts, bool isTop) {
        if (edgeParts.isEmpty) return;
        final side = isTop ? BlowoutSide.top : BlowoutSide.bottom;
        final leftRect = (isBorder ? cornerBorderBounds : cornerFrameBounds)[
            isTop ? BlowoutSide.topLeft : BlowoutSide.bottomLeft];
        final rightRect = (isBorder ? cornerBorderBounds : cornerFrameBounds)[
            isTop ? BlowoutSide.topRight : BlowoutSide.bottomRight];
        final spanStart =
            leftRect?.right ?? (isBorder ? outerLeft : frameLeft);
        final spanEnd =
            rightRect?.left ?? (isBorder ? outerRight : frameRight);
        final spanW = math.max(20.0, spanEnd - spanStart);

        for (var i = 0; i < edgeParts.length; i++) {
          final rp = edgeParts[i];
          final base = projectedFor(rp.meshKey, rp.componentIndex);
          final oriented = _orientEdgePiece(
            base: base,
            side: side,
            mirrorX: isBorder,
          );
          final m = oriented.mesh;
          final slotCx = spanStart + spanW * ((i + 0.5) / edgeParts.length);
          final left = slotCx - m.width * 0.5;
          final top = isTop
              ? (isBorder ? outerTop : frameTop)
              : ((isBorder ? outerBottom : frameBottom) - m.height);

          pieces.add(makePiece(
            id: 'outer_h_${pieceSeq++}',
            title:
                '${isTop ? "Top" : "Bottom"} $roleTitle${edgeParts.length > 1 ? " (${i + 1}/${edgeParts.length})" : ""}',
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
            stripCount: edgeParts.length,
          ));
        }
      }

      emitEdge(topList, true);
      emitEdge(botList, false);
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
    void emitVertRails(
      List<_RawPhysicalPart> list, {
      required bool isBorder,
      required String roleTitle,
      required String shortLabel,
      required String hint,
    }) {
      if (list.isEmpty) return;
      final leftList = <_RawPhysicalPart>[];
      final rightList = <_RawPhysicalPart>[];
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        // Respect corner-plate provenance when a vertical frame rail was bundled on a side plate
        if (rp.sourcePlateId == 5 || rp.sourcePlateId == 8) {
          rightList.add(rp);
        } else if (rp.sourcePlateId == 3 || rp.sourcePlateId == 10) {
          if (leftList.length <= rightList.length) {
            leftList.add(rp);
          } else {
            rightList.add(rp);
          }
        } else {
          (leftList.length <= rightList.length ? leftList : rightList).add(rp);
        }
      }

      void emitSide(List<_RawPhysicalPart> sideParts, bool isLeft) {
        if (sideParts.isEmpty) return;
        final side = isLeft ? BlowoutSide.left : BlowoutSide.right;
        final topRect = (isBorder ? cornerBorderBounds : cornerFrameBounds)[
            isLeft ? BlowoutSide.topLeft : BlowoutSide.topRight];
        final botRect = (isBorder ? cornerBorderBounds : cornerFrameBounds)[
            isLeft ? BlowoutSide.bottomLeft : BlowoutSide.bottomRight];
        final spanStart =
            topRect?.bottom ?? (isBorder ? outerTop : frameTop);
        final spanEnd =
            botRect?.top ?? (isBorder ? outerBottom : frameBottom);
        final spanH = math.max(20.0, spanEnd - spanStart);

        for (var i = 0; i < sideParts.length; i++) {
          final rp = sideParts[i];
          final base = projectedFor(rp.meshKey, rp.componentIndex);
          final oriented = _orientEdgePiece(
            base: base,
            side: side,
            mirrorX: isBorder,
          );
          final m = oriented.mesh;
          final slotCy = spanStart + spanH * ((i + 0.5) / sideParts.length);
          final top = slotCy - m.height * 0.5;
          final left = isLeft
              ? (isBorder ? outerLeft : frameLeft)
              : ((isBorder ? outerRight : frameRight) - m.width);
          final prefLabel = Offset(
            isLeft ? math.min(m.width * 0.35, 10.0) : math.max(m.width * 0.65, m.width - 10.0),
            m.height * (isBorder ? 0.58 : 0.42),
          );

          pieces.add(makePiece(
            id: 'outer_v_${pieceSeq++}',
            title:
                '${isLeft ? "Left" : "Right"} $roleTitle${sideParts.length > 1 ? " (${i + 1}/${sideParts.length})" : ""}',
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
            stripCount: sideParts.length,
          ));
        }
      }

      emitSide(leftList, true);
      emitSide(rightList, false);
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
    // 4. LAYER 3: SEAM COVERS (Real 1:1 mm zigzag CAD meshes on exact joints!)
    // -------------------------------------------------------------------------
    final vertSeams = <_RawPhysicalPart>[];
    final horizSeams = <_RawPhysicalPart>[];
    final edgeSeams = <_RawPhysicalPart>[];
    final cornerSeams = <BlowoutSide, List<_RawPhysicalPart>>{};

    for (final rp in seamParts) {
      if (rp.role == BlowoutPartRole.vertSeam) {
        vertSeams.add(rp);
      } else if (rp.role == BlowoutPartRole.edgeSeam) {
        edgeSeams.add(rp);
      } else if (rp.role == BlowoutPartRole.cornerSeam) {
        final cSide = cornerSideForPlate(rp.sourcePlateId) ?? BlowoutSide.topLeft;
        cornerSeams.putIfAbsent(cSide, () => []).add(rp);
      } else {
        horizSeams.add(rp);
      }
    }

    final uniqueStartCols =
        calc.subpanels.map((s) => s.startTriCol).toSet().toList()..sort();
    final uniqueStartRows =
        calc.subpanels.map((s) => s.startTriRow).toSet().toList()..sort();

    final colJointXs = <double>[
      for (var i = 1; i < uniqueStartCols.length; i++)
        uniqueStartCols[i] * colW,
    ];
    final rowJointYs = <double>[
      for (var i = 1; i < uniqueStartRows.length; i++)
        uniqueStartRows[i] * pitch,
    ];

    final rowSpans = <({double y0, double y1, int rowIdx})>[
      for (var r = 0; r < uniqueStartRows.length; r++)
        (
          y0: uniqueStartRows[r] * pitch,
          y1: r + 1 < uniqueStartRows.length
              ? uniqueStartRows[r + 1] * pitch
              : panelH,
          rowIdx: r,
        ),
    ];
    final colSpans = <({double x0, double x1, int colIdx})>[
      for (var c = 0; c < uniqueStartCols.length; c++)
        (
          x0: uniqueStartCols[c] * colW,
          x1: c + 1 < uniqueStartCols.length
              ? uniqueStartCols[c + 1] * colW
              : panelW,
          colIdx: c,
        ),
    ];

    var seamColorCursor = 4;

    // 4a. Vertical Zigzag Seams — route corner/side-bundled vertical seams
    //     to their true left/right edge joints and interior seams to colJointXs!
    final leftVertSeams = <_RawPhysicalPart>[];
    final rightVertSeams = <_RawPhysicalPart>[];
    final centerVertSeams = <_RawPhysicalPart>[];

    final p4VertSeams = <_RawPhysicalPart>[];
    for (final rp in vertSeams) {
      if (rp.sourcePlateId == 3 ||
          rp.sourcePlateId == 9 ||
          rp.sourcePlateId == 10) {
        leftVertSeams.add(rp);
      } else if (rp.sourcePlateId == 5 || rp.sourcePlateId == 8) {
        rightVertSeams.add(rp);
      } else if (rp.sourcePlateId == 4) {
        p4VertSeams.add(rp);
      } else {
        centerVertSeams.add(rp);
      }
    }
    // Plate 4 bundles both a center vertical seam and (when needed) a right-side vertical seam
    for (var i = 0; i < p4VertSeams.length; i++) {
      if (i == 0 || rightVertSeams.length >= leftVertSeams.length + 1) {
        centerVertSeams.add(p4VertSeams[i]);
      } else {
        rightVertSeams.add(p4VertSeams[i]);
      }
    }

    void emitSideVertSeams(List<_RawPhysicalPart> list, {required bool isLeft}) {
      if (list.isEmpty) return;
      final edgeX = isLeft ? (colW * 0.5) : (panelW - colW * 0.5);
      final sideName = isLeft ? 'Left' : 'Right';
      for (var k = 0; k < list.length; k++) {
        final rp = list[k];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final rotSteps = base.width > base.height + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
        final targetCy = panelH * ((k + 0.5) / list.length);
        final left = (edgeX - m.width * 0.5)
            .clamp(frameLeft, math.max(frameLeft, frameRight - m.width))
            .toDouble();
        final top = (targetCy - m.height * 0.5)
            .clamp(frameTop, math.max(frameTop, frameBottom - m.height))
            .toDouble();

        pieces.add(makePiece(
          id: 'seam_v_${pieceSeq++}',
          title:
              '$sideName Vertical Zigzag Seam${list.length > 1 ? " (${k + 1}/${list.length})" : ""}',
          shortLabel: isLeft ? 'L-Seam' : 'R-Seam',
          orientationHint:
              'Snap into the $sideName vertical zigzag frame-to-subpanel seam groove.',
          rp: rp,
          side: isLeft ? BlowoutSide.left : BlowoutSide.right,
          color: _colorAt(seamColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          stripIndex: k,
          stripCount: list.length,
        ));
      }
    }

    emitSideVertSeams(leftVertSeams, isLeft: true);
    emitSideVertSeams(rightVertSeams, isLeft: false);

    final vJointSlots = <({double x, double y0, double y1, int cIdx, int rIdx})>[
      for (var c = 0; c < colJointXs.length; c++)
        for (final rs in rowSpans)
          (x: colJointXs[c], y0: rs.y0, y1: rs.y1, cIdx: c, rIdx: rs.rowIdx),
    ];
    final vGrouped = <int, List<_RawPhysicalPart>>{};
    for (var i = 0; i < centerVertSeams.length; i++) {
      final slotIdx = vJointSlots.isNotEmpty ? i % vJointSlots.length : 0;
      vGrouped.putIfAbsent(slotIdx, () => []).add(centerVertSeams[i]);
    }
    for (final entry in vGrouped.entries) {
      final slot = vJointSlots.isNotEmpty
          ? vJointSlots[entry.key]
          : (
              x: panelW * 0.5,
              y0: 0.0,
              y1: panelH,
              cIdx: 0,
              rIdx: 0,
            );
      final list = entry.value;
      for (var k = 0; k < list.length; k++) {
        final rp = list[k];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final rotSteps = base.width > base.height + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);

        final slotCenterY = list.length == 1
            ? (slot.y0 + slot.y1) * 0.5
            : slot.y0 + (slot.y1 - slot.y0) * ((k + 0.5) / list.length);
        final stackShiftX = list.length > 1
            ? (k - (list.length - 1) * 0.5) * 6.0
            : 0.0;
        final left = slot.x - m.width * 0.5 + stackShiftX;
        final top = (slotCenterY - m.height * 0.5)
            .clamp(frameTop, math.max(frameTop, frameBottom - m.height))
            .toDouble();

        pieces.add(makePiece(
          id: 'seam_v_${pieceSeq++}',
          title:
              'Vertical Zigzag Seam — Joint C${slot.cIdx + 1}↔C${slot.cIdx + 2}, Row ${slot.rIdx + 1}${list.length > 1 ? " (${k + 1}/${list.length})" : ""}',
          shortLabel: 'V-Seam',
          orientationHint:
              'Snap into the front vertical zigzag joint between columns ${slot.cIdx + 1} & ${slot.cIdx + 2}. Mirror-flip if teeth do not drop in cleanly.',
          rp: rp,
          side: BlowoutSide.interior,
          color: _colorAt(seamColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          gridCol: slot.cIdx,
          gridRow: slot.rIdx,
          stripIndex: k,
          stripCount: list.length,
        ));
      }
    }

    // 4b. Horizontal Zigzag Seams (real horizontal zigzag CAD meshes!)
    final hJointSlots = <({double x0, double x1, double y, int cIdx, int rIdx})>[
      for (var r = 0; r < rowJointYs.length; r++)
        for (final cs in colSpans)
          (x0: cs.x0, x1: cs.x1, y: rowJointYs[r], cIdx: cs.colIdx, rIdx: r),
    ];
    final hGrouped = <int, List<_RawPhysicalPart>>{};
    for (var i = 0; i < horizSeams.length; i++) {
      final slotIdx = hJointSlots.isNotEmpty ? i % hJointSlots.length : 0;
      hGrouped.putIfAbsent(slotIdx, () => []).add(horizSeams[i]);
    }
    for (final entry in hGrouped.entries) {
      final slot = hJointSlots.isNotEmpty
          ? hJointSlots[entry.key]
          : (
              x0: 0.0,
              x1: panelW,
              y: panelH * 0.5,
              cIdx: 0,
              rIdx: 0,
            );
      final list = entry.value;
      for (var k = 0; k < list.length; k++) {
        final rp = list[k];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final rotSteps = base.height > base.width + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
        final cx = slot.x0 + (slot.x1 - slot.x0) * ((k + 0.5) / list.length);
        final left = (cx - m.width * 0.5)
            .clamp(frameLeft, math.max(frameLeft, frameRight - m.width))
            .toDouble();
        final top = slot.y - m.height * 0.5;

        pieces.add(makePiece(
          id: 'seam_h_${pieceSeq++}',
          title:
              'Horizontal Zigzag Seam — Joint R${slot.rIdx + 1}↔R${slot.rIdx + 2}, Col ${slot.cIdx + 1}${list.length > 1 ? " (${k + 1}/${list.length})" : ""}',
          shortLabel: 'H-Seam',
          orientationHint:
              'Snap into the front horizontal zigzag joint between rows ${slot.rIdx + 1} & ${slot.rIdx + 2}.',
          rp: rp,
          side: BlowoutSide.interior,
          color: _colorAt(seamColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          gridCol: slot.cIdx,
          gridRow: slot.rIdx,
          stripIndex: k,
          stripCount: list.length,
        ));
      }
    }

    // 4c. Edge Seams (along left/right outer transitions)
    for (var i = 0; i < edgeSeams.length; i++) {
      final rp = edgeSeams[i];
      final onLeft = i.isEven;
      final base = projectedFor(rp.meshKey, rp.componentIndex);
      final rotSteps = base.width > base.height + 4.0 ? 1 : 0;
      final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
      final rIdx = rowJointYs.isNotEmpty ? (i ~/ 2) % rowJointYs.length : 0;
      final cy = rowJointYs.isNotEmpty
          ? rowJointYs[rIdx]
          : panelH * ((i + 1) / (edgeSeams.length + 1));
      final left = onLeft ? frameLeft : (frameRight - m.width);
      final top = (cy - m.height * 0.5)
          .clamp(frameTop, math.max(frameTop, frameBottom - m.height))
          .toDouble();

      pieces.add(makePiece(
        id: 'seam_e_${pieceSeq++}',
        title: 'Edge Seam Cover — ${onLeft ? "Left" : "Right"} Side',
        shortLabel: 'Edge Seam',
        orientationHint:
            'Snap into the ${onLeft ? "left" : "right"} outer subpanel edge seam groove.',
        rp: rp,
        side: onLeft ? BlowoutSide.left : BlowoutSide.right,
        color: _colorAt(seamColorCursor++),
        mesh2d: m,
        topLeftMm: Offset(left, top),
        rotStepsCw: rotSteps,
        mirrorX: false,
        gridRow: rIdx,
      ));
    }

    // 4d. Corner-bundled Border Seams (along top/bottom border-to-subpanel zigzag seams)
    for (final entry in cornerSeams.entries) {
      final side = entry.key;
      final list = entry.value;
      final isLeft =
          side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
      final isTop =
          side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
      final code = _sideCode(side);

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final rotSteps = base.height > base.width + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
        final left = isLeft ? frameLeft : (frameRight - m.width);
        // Place along the top/bottom border-subpanel zigzag transition (offset slightly if 2 stacked)
        final baseTop = isTop
            ? (frameTop + pitch * 0.5 - m.height * 0.5)
            : (frameBottom - pitch * 0.5 - m.height * 0.5);
        final stackDy = i * (isTop ? pitch * 0.55 : -pitch * 0.55);
        final top = (baseTop + stackDy)
            .clamp(frameTop, math.max(frameTop, frameBottom - m.height))
            .toDouble();

        pieces.add(makePiece(
          id: 'seam_c_${pieceSeq++}',
          title:
              '$code Border Seam Cover${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: '$code Seam',
          orientationHint:
              'Snaps cleanly into the $code border-to-subpanel front seam groove.',
          rp: rp,
          side: side,
          color: _colorAt(seamColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    // -------------------------------------------------------------------------
    // 5. REAR & WALL HANGERS (Real 1:1 mm back-of-panel CAD meshes!)
    // -------------------------------------------------------------------------
    var rearColorCursor = 0;

    // Group rear Border BG standoffs onto the 4 back perimeter edges
    final topBbs = <_RawPhysicalPart>[];
    final botBbs = <_RawPhysicalPart>[];
    final leftBbs = <_RawPhysicalPart>[];
    final rightBbs = <_RawPhysicalPart>[];

    for (var i = 0; i < horizBbs.length; i++) {
      (i.isEven ? topBbs : botBbs).add(horizBbs[i]);
    }
    for (var i = 0; i < vertBbs.length; i++) {
      final rp = vertBbs[i];
      if (rp.sourcePlateId == 19) {
        leftBbs.insert(0, rp);
      } else if (rp.sourcePlateId == 20 || rp.sourcePlateId == 21) {
        rightBbs.insert(0, rp);
      } else {
        (leftBbs.length <= rightBbs.length ? leftBbs : rightBbs).add(rp);
      }
    }
    for (final side in const [
      BlowoutSide.topLeft,
      BlowoutSide.topRight,
      BlowoutSide.bottomLeft,
      BlowoutSide.bottomRight,
    ]) {
      final list = cornerBbs[side] ?? const <_RawPhysicalPart>[];
      final isTop =
          side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
      final isLeft =
          side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
      for (var i = 0; i < list.length; i++) {
        // Place corner-bundled BBs onto horizontal vs vertical edge by order
        if (i.isEven) {
          final bucket = isTop ? topBbs : botBbs;
          if (isLeft) {
            bucket.insert(0, list[i]);
          } else {
            bucket.add(list[i]);
          }
        } else {
          final bucket = isLeft ? leftBbs : rightBbs;
          if (isTop) {
            bucket.insert(0, list[i]);
          } else {
            bucket.add(list[i]);
          }
        }
      }
    }

    void emitRearHorizBbs(List<_RawPhysicalPart> list, bool isTop) {
      if (list.isEmpty) return;
      final side = isTop ? BlowoutSide.top : BlowoutSide.bottom;
      final spanW = outerRight - outerLeft;
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final oriented = _orientEdgePiece(base: base, side: side);
        final m = oriented.mesh;
        final cx = outerLeft + spanW * ((i + 0.5) / list.length);
        final left = (cx - m.width * 0.5)
            .clamp(outerLeft, math.max(outerLeft, outerRight - m.width))
            .toDouble();
        final top = isTop ? outerTop : (outerBottom - m.height);

        pieces.add(makePiece(
          id: 'rear_bb_h_${pieceSeq++}',
          title:
              '${isTop ? "Top" : "Bottom"} Rear Border Standoff${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm rear Border Background standoff rail. Snaps into the back ${isTop ? "top" : "bottom"} perimeter channel (doubles as LED strip channel).',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: oriented.rotStepsCw,
          mirrorX: oriented.mirrorX,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    void emitRearVertBbs(List<_RawPhysicalPart> list, bool isLeft) {
      if (list.isEmpty) return;
      final side = isLeft ? BlowoutSide.left : BlowoutSide.right;
      final spanStart = outerTop + 24.0;
      final spanEnd = outerBottom - 24.0;
      final spanH = math.max(20.0, spanEnd - spanStart);
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final oriented = _orientEdgePiece(base: base, side: side);
        final m = oriented.mesh;
        final cy = spanStart + spanH * ((i + 0.5) / list.length);
        final top = (cy - m.height * 0.5)
            .clamp(outerTop, math.max(outerTop, outerBottom - m.height))
            .toDouble();
        final left = isLeft ? outerLeft : (outerRight - m.width);

        pieces.add(makePiece(
          id: 'rear_bb_v_${pieceSeq++}',
          title:
              '${isLeft ? "Left" : "Right"} Rear Border Standoff${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm rear Border Background standoff rail. Snaps into the back ${isLeft ? "left" : "right"} perimeter channel (doubles as LED strip channel).',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: oriented.rotStepsCw,
          mirrorX: oriented.mirrorX,
          stripIndex: i,
          stripCount: list.length,
        ));
      }
    }

    emitRearHorizBbs(topBbs, true);
    emitRearHorizBbs(botBbs, false);
    emitRearVertBbs(leftBbs, true);
    emitRearVertBbs(rightBbs, false);

    // Wall Hangers — real French cleat CAD meshes inside TL & TR rear corners
    for (final entry in hangers.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR (${calc.wallHangerVariant})';
      for (var i = 0; i < entry.value.length; i++) {
        final rp = entry.value[i];
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        // Wall hangers sit horizontally along the upper rear corner
        final rotSteps = base.height > base.width + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
        final left = isLeft ? (frameLeft + 24.0) : (frameRight - m.width - 24.0);
        final top = frameTop + 26.0 + i * (m.height + 8.0);

        pieces.add(makePiece(
          id: 'outer_hanger_${pieceSeq++}',
          title: '$code Rear Wall Hanger',
          shortLabel: isLeft ? 'TL Hanger' : 'TR Hanger',
          orientationHint:
              'Attach face-down onto the rear ${isLeft ? "top-left" : "top-right"} corner (5 walls, 15% gyroid for strength). Engages wall French cleat.',
          rp: rp,
          side: side,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          stripIndex: i,
          stripCount: entry.value.length,
        ));
      }
    }

    // Wall Cleats & 0.4mm Drill Templates — real CAD meshes neatly above top edge
    for (final entry in mountingAccessories.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR';
      final list = entry.value;
      var cursorY = outerTop - 10.0;

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final isCleat = rp.role == BlowoutPartRole.wallCleat;
        final base = projectedFor(rp.meshKey, rp.componentIndex);
        final rotSteps = base.height > base.width + 4.0 ? 1 : 0;
        final m = base.transformed(rotStepsCw: rotSteps, mirrorX: false);
        final top = cursorY - m.height;
        cursorY = top - 8.0;
        final left = isLeft ? outerLeft : (outerRight - m.width);

        pieces.add(makePiece(
          id: 'outer_mount_${pieceSeq++}',
          title: isCleat
              ? '$code Slotted Wall Cleat'
              : '$code Wall Drill Marking Template',
          shortLabel: isCleat ? '$code Cleat' : '$code Template',
          orientationHint: isCleat
              ? 'Screw firmly into drywall anchors on your wall. Panel French cleat hangs across ALL rungs.'
              : 'Thin 0.4mm alignment jig — hold against top corner pencil mark on the wall to mark exact screw centers.',
          rp: rp,
          side: BlowoutSide.mountingKit,
          color: _colorAt(rearColorCursor++),
          mesh2d: m,
          topLeftMm: Offset(left, top),
          rotStepsCw: rotSteps,
          mirrorX: false,
          stripIndex: i,
          stripCount: list.length,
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
