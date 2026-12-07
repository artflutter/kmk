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
/// so every adjacent piece on the dark drafting canvas is unmistakably distinct.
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

/// Visual rendering geometry type for a piece on the assembled schema.
enum BlowoutPieceShape {
  polygon,
  seamRibbon,
  meshPart,
}

/// One physical printed component placed directly in its true assembled position
/// on the Kumiko Assembly Schema, highlighted with a distinct color and linked
/// 1-to-1 to its exact packed `.3mf` plate, item index, and optional
/// sub-component slice (for multi-part assemblies like Small Plate 11).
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

  // Assembled schema geometry in panel mm space:
  final BlowoutPieceShape shape;
  final List<Offset> polygonMm;
  final List<Offset> polylineMm;
  final double ribbonWidthMm;
  final Offset labelAnchorMm;

  // Logical panel destination (in panel mm space [0..panelW, 0..panelH]):
  final Offset targetAnchorMm;
  final Rect? slotRectMm; // For inner subpanel slots
  final int? gridCol;
  final int? gridRow;
  final int stripIndex;
  final int stripCount;

  // Bounding box / legacy center helpers (maintained for tests & bounds math):
  final Offset compactCenterMm;
  final Offset explodedCenterMm;
  final double displayWidthMm;
  final double displayHeightMm;
  final double displayRotDeg;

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
    required this.shape,
    required this.polygonMm,
    required this.polylineMm,
    required this.ribbonWidthMm,
    required this.labelAnchorMm,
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
    this.displayRotDeg = 0.0,
  });

  /// Exact axis-aligned bounding box in panel mm space.
  Rect get assembledBoundsMm => Rect.fromCenter(
        center: compactCenterMm,
        width: displayWidthMm,
        height: displayHeightMm,
      );

  /// Kept for backward compatibility; assembled schema stays crisply in place.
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

  /// Surgical hit-testing in panel mm coordinates:
  /// - Polygons (including L-shaped corners!) use exact point-in-polygon tests.
  /// - Seam ribbons use distance-to-polyline segment tests.
  bool containsPointMm(Offset pt, {double toleranceMm = 0.0}) {
    if (shape == BlowoutPieceShape.seamRibbon && polylineMm.length >= 2) {
      final threshold = ribbonWidthMm * 0.65 + toleranceMm;
      final thresholdSq = threshold * threshold;
      for (var i = 0; i < polylineMm.length - 1; i++) {
        if (_distSqToSegment(pt, polylineMm[i], polylineMm[i + 1]) <=
            thresholdSq) {
          return true;
        }
      }
      return false;
    }

    if (polygonMm.length >= 3) {
      if (!assembledBoundsMm.inflate(toleranceMm + 1.0).contains(pt)) {
        return false;
      }
      if (_pointInPolygon(pt, polygonMm)) return true;
      if (toleranceMm > 0) {
        final tolSq = toleranceMm * toleranceMm;
        for (var i = 0; i < polygonMm.length; i++) {
          final a = polygonMm[i];
          final b = polygonMm[(i + 1) % polygonMm.length];
          if (_distSqToSegment(pt, a, b) <= tolSq) return true;
        }
      }
      return false;
    }

    return assembledBoundsMm.inflate(toleranceMm).contains(pt);
  }

  String get plateBadge => 'P$plateId';

  static bool _pointInPolygon(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final xi = poly[i].dx;
      final yi = poly[i].dy;
      final xj = poly[j].dx;
      final yj = poly[j].dy;
      final intersect = ((yi > p.dy) != (yj > p.dy)) &&
          (p.dx < (xj - xi) * (p.dy - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  static double _distSqToSegment(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final lenSq = dx * dx + dy * dy;
    if (lenSq <= 1e-9) return (p - a).distanceSquared;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq).clamp(0.0, 1.0);
    final projX = a.dx + t * dx;
    final projY = a.dy + t * dy;
    final ex = p.dx - projX;
    final ey = p.dy - projY;
    return ex * ex + ey * ey;
  }
}

/// Plate location summary for Background Triangles or Pattern Insert groups
/// (used in Steps 5 & 6 to show "Take from P8, P9" + hover plate preview).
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

  /// Tight, proportional scene bounding box in panel mm coordinates so the
  /// assembled Kumiko panel fills the viewport cleanly.
  Rect sceneBoundsFor(AssemblyLayerFilter filter, [double spread = 0.0]) {
    var minX = -10.0;
    var minY = -10.0;
    var maxX = panelWidthMm + 10.0;
    var maxY = panelHeightMm + 10.0;

    for (final p in pieces) {
      if (!filter.includesPiece(p)) continue;
      final r = p.assembledBoundsMm.inflate(10.0);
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

/// Builds a clean, non-overlapping, color-coded Assembled Schema directly from
/// the compiled `.3mf` [ThreeMfExportResult].
class AssemblyBlowoutBuilder {
  static Color _colorAt(int index) =>
      kAssemblyPartColors[((index % kAssemblyPartColors.length) +
              kAssemblyPartColors.length) %
          kAssemblyPartColors.length];

  static Rect _boundsOfPoints(List<Offset> pts, {double inflate = 0.0}) {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final p in pts) {
      if (p.dx < minX) minX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy > maxY) maxY = p.dy;
    }
    if (!minX.isFinite) return const Rect.fromLTWH(0, 0, 10, 10);
    return Rect.fromLTRB(
      minX - inflate,
      minY - inflate,
      maxX + inflate,
      maxY + inflate,
    );
  }

  static List<Offset> _rectPolygon(Rect r) => [
        r.topLeft,
        r.topRight,
        r.bottomRight,
        r.bottomLeft,
      ];

  /// Clean 6-vertex L-bracket polygon hugging one of the 4 panel corners.
  static List<Offset> _cornerLPolygon({
    required BlowoutSide side,
    required double panelW,
    required double panelH,
    required double rIn,
    required double rOut,
    required double armX,
    required double armY,
  }) {
    return switch (side) {
      BlowoutSide.topLeft => [
          Offset(-rOut, -rOut),
          Offset(armX, -rOut),
          Offset(armX, -rIn),
          Offset(-rIn, -rIn),
          Offset(-rIn, armY),
          Offset(-rOut, armY),
        ],
      BlowoutSide.topRight => [
          Offset(panelW + rOut, -rOut),
          Offset(panelW + rOut, armY),
          Offset(panelW + rIn, armY),
          Offset(panelW + rIn, -rIn),
          Offset(panelW - armX, -rIn),
          Offset(panelW - armX, -rOut),
        ],
      BlowoutSide.bottomLeft => [
          Offset(-rOut, panelH + rOut),
          Offset(-rOut, panelH - armY),
          Offset(-rIn, panelH - armY),
          Offset(-rIn, panelH + rIn),
          Offset(armX, panelH + rIn),
          Offset(armX, panelH + rOut),
        ],
      BlowoutSide.bottomRight => [
          Offset(panelW + rOut, panelH + rOut),
          Offset(panelW - armX, panelH + rOut),
          Offset(panelW - armX, panelH + rIn),
          Offset(panelW + rIn, panelH + rIn),
          Offset(panelW + rIn, panelH - armY),
          Offset(panelW + rOut, panelH - armY),
        ],
      _ => _rectPolygon(Rect.fromLTWH(0, 0, 20, 20)),
    };
  }

  /// Balanced label anchor placed cleanly on the horizontal arm of an L-corner.
  static Offset _cornerLabelAnchor({
    required BlowoutSide side,
    required double panelW,
    required double panelH,
    required double rIn,
    required double rOut,
    required double armX,
  }) {
    final midBand = (rIn + rOut) * 0.5;
    final along = math.max(midBand, armX * 0.42);
    return switch (side) {
      BlowoutSide.topLeft => Offset(along, -midBand),
      BlowoutSide.topRight => Offset(panelW - along, -midBand),
      BlowoutSide.bottomLeft => Offset(along, panelH + midBand),
      BlowoutSide.bottomRight => Offset(panelW - along, panelH + midBand),
      _ => Offset(panelW * 0.5, panelH * 0.5),
    };
  }

  static AssemblyBlowoutPlan build({
    required KumikoProject project,
    required KumikoGrid grid,
    required PanelCalculationResult calc,
    required ThreeMfExportResult exportResult,
  }) {
    final panelW = grid.innerWidthMm;
    final panelH = grid.innerHeightMm;
    final colW = grid.colWidthMm;
    final pitch = project.config.pitchMm;
    final minDim = math.min(panelW, panelH);

    // Tight, proportional schematic ring thicknesses so the panel stays large
    // and every individual frame/border piece is unmistakable.
    final frameBand = (minDim * 0.088).clamp(13.0, 26.0);
    final borderBand = (frameBand * 0.74).clamp(10.0, 19.0);
    final ringGap = (frameBand * 0.14).clamp(2.2, 4.0);
    final innerInset = (minDim * 0.008).clamp(1.2, 2.6);

    final plateById = <int, BuildPlatePlan>{
      for (final pl in exportResult.plates) pl.plateId: pl,
    };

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

    // -------------------------------------------------------------------------
    // 2. LAYER 1: INNER SUBPANELS (assembled directly on the panel grid)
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

        final insetSlot = slotRect.deflate(innerInset);
        for (var k = 0; k < slotParts.length; k++) {
          final rp = slotParts[k];
          final isMulti = slotParts.length > 1;
          final Rect pieceRect;
          if (!isMulti) {
            pieceRect = insetSlot;
          } else {
            final gap = innerInset * 1.4;
            final stripH =
                (insetSlot.height - gap * (slotParts.length - 1)) /
                    slotParts.length;
            pieceRect = Rect.fromLTWH(
              insetSlot.left,
              insetSlot.top + k * (stripH + gap),
              insetSlot.width,
              math.max(8.0, stripH),
            );
          }

          final colorIdx =
              slot.rowIdx * math.max<int>(2, calc.nCols) + slot.colIdx + k * 5;
          final stripSuffix =
              isMulti ? ' (Strip ${k + 1} of ${slotParts.length})' : '';
          pieces.add(BlowoutPiece(
            id: 'inner_${pieceSeq++}',
            title:
                '${type.code} Subpanel — Col ${slot.colIdx + 1}, Row ${slot.rowIdx + 1}$stripSuffix',
            shortLabel: isMulti ? '${type.code}·${k + 1}' : type.code,
            orientationHint:
                '${type.dovetailHint} • ${slot.triCols}×${slot.triRows} triangles',
            layer: AssemblyLayer.inner,
            role: BlowoutPartRole.subpanel,
            side: BlowoutSide.interior,
            isRearPart: false,
            highlightColor: _colorAt(colorIdx),
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            shape: BlowoutPieceShape.polygon,
            polygonMm: _rectPolygon(pieceRect),
            polylineMm: const [],
            ribbonWidthMm: 0,
            labelAnchorMm: pieceRect.center,
            targetAnchorMm: pieceRect.center,
            slotRectMm: slotRect,
            gridCol: slot.colIdx,
            gridRow: slot.rowIdx,
            stripIndex: k,
            stripCount: slotParts.length,
            compactCenterMm: pieceRect.center,
            explodedCenterMm: pieceRect.center,
            displayWidthMm: math.max(12.0, pieceRect.width),
            displayHeightMm: math.max(12.0, pieceRect.height),
          ));
        }
      }
    }

    // -------------------------------------------------------------------------
    // 3. LAYER 2: FRONT OUTER FRAME & BORDERS (hugging panel perimeter)
    //    + REAR STANDOFFS & WALL HANGERS (shown cleanly in Rear & Hangers view)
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
          } else if (rp.sourcePlateId == 18 || rp.sourcePlateId == 6) {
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

    // Ring 1 = Structural Frame (inner perimeter); Ring 2 = Outer Trim Border
    final r1In = ringGap;
    final r1Out = r1In + frameBand;
    final r2In = r1Out + ringGap;
    final r2Out = r2In + borderBand;

    var outerColorCursor = 1;

    void emitFrontPerimeterRing({
      required Map<BlowoutSide, List<_RawPhysicalPart>> corners,
      required List<_RawPhysicalPart> horizRails,
      required List<_RawPhysicalPart> vertRails,
      required double rIn,
      required double rOut,
      required String cornerTitle,
      required String cornerShort,
      required String cornerHint,
      required String horizTitle,
      required String horizShort,
      required String horizHint,
      required String vertTitle,
      required String vertShort,
      required String vertHint,
      required int colorOffset,
    }) {
      outerColorCursor = colorOffset;

      // Decide arm lengths: meet cleanly at midpoint if there are no straight
      // rails on that axis, otherwise leave generous span for straight rails.
      final hasH = horizRails.isNotEmpty;
      final hasV = vertRails.isNotEmpty;
      final armX = hasH
          ? math.min(panelW * 0.26, math.max(colW * 1.1, 36.0))
          : math.max(16.0, panelW * 0.5 - ringGap * 0.65);
      final armY = hasV
          ? math.min(panelH * 0.26, math.max(pitch * 1.1, 36.0))
          : math.max(16.0, panelH * 0.5 - ringGap * 0.65);

      const orderedCorners = [
        BlowoutSide.topLeft,
        BlowoutSide.topRight,
        BlowoutSide.bottomRight,
        BlowoutSide.bottomLeft,
      ];

      for (final side in orderedCorners) {
        final list = corners[side] ?? const <_RawPhysicalPart>[];
        if (list.isEmpty) continue;
        final code = _sideCode(side);
        final isLeft =
            side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
        final isTop =
            side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
        final anchor = Offset(isLeft ? 0.0 : panelW, isTop ? 0.0 : panelH);

        if (list.length == 1) {
          final rp = list.first;
          final poly = _cornerLPolygon(
            side: side,
            panelW: panelW,
            panelH: panelH,
            rIn: rIn,
            rOut: rOut,
            armX: armX,
            armY: armY,
          );
          final b = _boundsOfPoints(poly);
          final labelPt = _cornerLabelAnchor(
            side: side,
            panelW: panelW,
            panelH: panelH,
            rIn: rIn,
            rOut: rOut,
            armX: armX,
          );
          pieces.add(BlowoutPiece(
            id: 'outer_c_${pieceSeq++}',
            title: '$code $cornerTitle',
            shortLabel: '$code $cornerShort',
            orientationHint: cornerHint,
            layer: AssemblyLayer.outerFrame,
            role: rp.role,
            side: side,
            isRearPart: false,
            highlightColor: _colorAt(outerColorCursor++),
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            shape: BlowoutPieceShape.polygon,
            polygonMm: poly,
            polylineMm: const [],
            ribbonWidthMm: 0,
            labelAnchorMm: labelPt,
            targetAnchorMm: anchor,
            slotRectMm: null,
            gridCol: null,
            gridRow: null,
            stripIndex: 0,
            stripCount: 1,
            compactCenterMm: b.center,
            explodedCenterMm: b.center,
            displayWidthMm: math.max(10.0, b.width),
            displayHeightMm: math.max(10.0, b.height),
          ));
        } else {
          // Multiple pieces at one corner: partition cleanly along the horizontal
          // and vertical arms so ZERO pieces overlap!
          final hCount = (list.length + 1) ~/ 2;
          final vCount = list.length - hCount;
          final hStart = isLeft ? -rOut : panelW - armX;
          final hEnd = isLeft ? armX : panelW + rOut;
          final hSpan = (hEnd - hStart - ringGap * (hCount - 1)) / hCount;
          final hY0 = isTop ? -rOut : panelH + rIn;
          final hY1 = isTop ? -rIn : panelH + rOut;

          for (var i = 0; i < hCount; i++) {
            final rp = list[i];
            final x0 = hStart + i * (hSpan + ringGap);
            final rect = Rect.fromLTRB(x0, hY0, x0 + hSpan, hY1);
            pieces.add(BlowoutPiece(
              id: 'outer_c_${pieceSeq++}',
              title: '$code $cornerTitle (${i + 1} of ${list.length})',
              shortLabel: '$code $cornerShort',
              orientationHint: cornerHint,
              layer: AssemblyLayer.outerFrame,
              role: rp.role,
              side: side,
              isRearPart: false,
              highlightColor: _colorAt(outerColorCursor++),
              plateId: rp.plateId,
              plateName: rp.plateName,
              itemIndex: rp.itemIndex,
              componentIndex: rp.componentIndex,
              sourcePlateId: rp.sourcePlateId,
              meshKey: rp.meshKey,
              shape: BlowoutPieceShape.polygon,
              polygonMm: _rectPolygon(rect),
              polylineMm: const [],
              ribbonWidthMm: 0,
              labelAnchorMm: rect.center,
              targetAnchorMm: anchor,
              slotRectMm: null,
              gridCol: null,
              gridRow: null,
              stripIndex: i,
              stripCount: list.length,
              compactCenterMm: rect.center,
              explodedCenterMm: rect.center,
              displayWidthMm: math.max(10.0, rect.width),
              displayHeightMm: math.max(10.0, rect.height),
            ));
          }

          if (vCount > 0) {
            final vStart = isTop ? -rIn + ringGap : panelH - armY;
            final vEnd = isTop ? armY : panelH + rIn - ringGap;
            final vSpan =
                math.max(8.0, (vEnd - vStart - ringGap * (vCount - 1)) / vCount);
            final vX0 = isLeft ? -rOut : panelW + rIn;
            final vX1 = isLeft ? -rIn : panelW + rOut;
            for (var j = 0; j < vCount; j++) {
              final idx = hCount + j;
              final rp = list[idx];
              final y0 = vStart + j * (vSpan + ringGap);
              final rect = Rect.fromLTRB(vX0, y0, vX1, y0 + vSpan);
              pieces.add(BlowoutPiece(
                id: 'outer_c_${pieceSeq++}',
                title: '$code $cornerTitle (${idx + 1} of ${list.length})',
                shortLabel: '$code $cornerShort',
                orientationHint: cornerHint,
                layer: AssemblyLayer.outerFrame,
                role: rp.role,
                side: side,
                isRearPart: false,
                highlightColor: _colorAt(outerColorCursor++),
                plateId: rp.plateId,
                plateName: rp.plateName,
                itemIndex: rp.itemIndex,
                componentIndex: rp.componentIndex,
                sourcePlateId: rp.sourcePlateId,
                meshKey: rp.meshKey,
                shape: BlowoutPieceShape.polygon,
                polygonMm: _rectPolygon(rect),
                polylineMm: const [],
                ribbonWidthMm: 0,
                labelAnchorMm: rect.center,
                targetAnchorMm: anchor,
                slotRectMm: null,
                gridCol: null,
                gridRow: null,
                stripIndex: idx,
                stripCount: list.length,
                compactCenterMm: rect.center,
                explodedCenterMm: rect.center,
                displayWidthMm: math.max(10.0, rect.width),
                displayHeightMm: math.max(10.0, rect.height),
              ));
            }
          }
        }
      }

      // Straight Horizontal Rails (Top & Bottom) cleanly filling between corners
      if (horizRails.isNotEmpty) {
        final topList = <_RawPhysicalPart>[];
        final botList = <_RawPhysicalPart>[];
        for (var i = 0; i < horizRails.length; i++) {
          (i.isEven ? topList : botList).add(horizRails[i]);
        }

        void emitHEdge(List<_RawPhysicalPart> edgeParts, bool isTop) {
          if (edgeParts.isEmpty) return;
          final hasLeftCorner = (corners[
                  isTop ? BlowoutSide.topLeft : BlowoutSide.bottomLeft] ??
              const [])
              .isNotEmpty;
          final hasRightCorner = (corners[
                  isTop ? BlowoutSide.topRight : BlowoutSide.bottomRight] ??
              const [])
              .isNotEmpty;
          final spanStart = hasLeftCorner ? armX + ringGap : 0.0;
          final spanEnd =
              hasRightCorner ? panelW - armX - ringGap : panelW;
          final totalW = math.max(20.0, spanEnd - spanStart);
          final segW =
              (totalW - ringGap * (edgeParts.length - 1)) / edgeParts.length;
          final y0 = isTop ? -rOut : panelH + rIn;
          final y1 = isTop ? -rIn : panelH + rOut;
          final edgeName = isTop ? 'Top' : 'Bottom';

          for (var i = 0; i < edgeParts.length; i++) {
            final rp = edgeParts[i];
            final x0 = spanStart + i * (segW + ringGap);
            final rect = Rect.fromLTRB(x0, y0, x0 + segW, y1);
            pieces.add(BlowoutPiece(
              id: 'outer_h_${pieceSeq++}',
              title:
                  '$edgeName $horizTitle${edgeParts.length > 1 ? " (${i + 1} of ${edgeParts.length})" : ""}',
              shortLabel: horizShort,
              orientationHint: horizHint,
              layer: AssemblyLayer.outerFrame,
              role: rp.role,
              side: isTop ? BlowoutSide.top : BlowoutSide.bottom,
              isRearPart: false,
              highlightColor: _colorAt(outerColorCursor++),
              plateId: rp.plateId,
              plateName: rp.plateName,
              itemIndex: rp.itemIndex,
              componentIndex: rp.componentIndex,
              sourcePlateId: rp.sourcePlateId,
              meshKey: rp.meshKey,
              shape: BlowoutPieceShape.polygon,
              polygonMm: _rectPolygon(rect),
              polylineMm: const [],
              ribbonWidthMm: 0,
              labelAnchorMm: rect.center,
              targetAnchorMm: Offset(rect.center.dx, isTop ? 0.0 : panelH),
              slotRectMm: null,
              gridCol: null,
              gridRow: null,
              stripIndex: i,
              stripCount: edgeParts.length,
              compactCenterMm: rect.center,
              explodedCenterMm: rect.center,
              displayWidthMm: math.max(10.0, rect.width),
              displayHeightMm: math.max(10.0, rect.height),
            ));
          }
        }

        emitHEdge(topList, true);
        emitHEdge(botList, false);
      }

      // Straight Vertical Rails (Left & Right) cleanly filling between corners
      if (vertRails.isNotEmpty) {
        final leftList = <_RawPhysicalPart>[];
        final rightList = <_RawPhysicalPart>[];
        for (var i = 0; i < vertRails.length; i++) {
          (i.isEven ? leftList : rightList).add(vertRails[i]);
        }

        void emitVEdge(List<_RawPhysicalPart> edgeParts, bool isLeft) {
          if (edgeParts.isEmpty) return;
          final hasTopCorner = (corners[
                  isLeft ? BlowoutSide.topLeft : BlowoutSide.topRight] ??
              const [])
              .isNotEmpty;
          final hasBotCorner = (corners[
                  isLeft ? BlowoutSide.bottomLeft : BlowoutSide.bottomRight] ??
              const [])
              .isNotEmpty;
          final spanStart = hasTopCorner ? armY + ringGap : 0.0;
          final spanEnd =
              hasBotCorner ? panelH - armY - ringGap : panelH;
          final totalH = math.max(20.0, spanEnd - spanStart);
          final segH =
              (totalH - ringGap * (edgeParts.length - 1)) / edgeParts.length;
          final x0 = isLeft ? -rOut : panelW + rIn;
          final x1 = isLeft ? -rIn : panelW + rOut;
          final sideName = isLeft ? 'Left' : 'Right';

          for (var i = 0; i < edgeParts.length; i++) {
            final rp = edgeParts[i];
            final y0 = spanStart + i * (segH + ringGap);
            final rect = Rect.fromLTRB(x0, y0, x1, y0 + segH);
            // Offset Ring 1 vs Ring 2 vertical rail labels slightly so adjacent
            // vertical pills never crowd each other at 1x zoom.
            final vLabelDy =
                (rIn < frameBand) ? -rect.height * 0.14 : rect.height * 0.14;
            pieces.add(BlowoutPiece(
              id: 'outer_v_${pieceSeq++}',
              title:
                  '$sideName $vertTitle${edgeParts.length > 1 ? " (${i + 1} of ${edgeParts.length})" : ""}',
              shortLabel: vertShort,
              orientationHint: vertHint,
              layer: AssemblyLayer.outerFrame,
              role: rp.role,
              side: isLeft ? BlowoutSide.left : BlowoutSide.right,
              isRearPart: false,
              highlightColor: _colorAt(outerColorCursor++),
              plateId: rp.plateId,
              plateName: rp.plateName,
              itemIndex: rp.itemIndex,
              componentIndex: rp.componentIndex,
              sourcePlateId: rp.sourcePlateId,
              meshKey: rp.meshKey,
              shape: BlowoutPieceShape.polygon,
              polygonMm: _rectPolygon(rect),
              polylineMm: const [],
              ribbonWidthMm: 0,
              labelAnchorMm: rect.center + Offset(0, vLabelDy),
              targetAnchorMm: Offset(isLeft ? 0.0 : panelW, rect.center.dy),
              slotRectMm: null,
              gridCol: null,
              gridRow: null,
              stripIndex: i,
              stripCount: edgeParts.length,
              compactCenterMm: rect.center,
              explodedCenterMm: rect.center,
              displayWidthMm: math.max(10.0, rect.width),
              displayHeightMm: math.max(10.0, rect.height),
            ));
          }
        }

        emitVEdge(leftList, true);
        emitVEdge(rightList, false);
      }
    }

    // Ring 1: Structural Outer Frame (Corner Frames + Straight Frame Rails)
    emitFrontPerimeterRing(
      corners: cornerFrames,
      horizRails: horizFrames,
      vertRails: vertFrames,
      rIn: r1In,
      rOut: r1Out,
      cornerTitle: 'Corner Frame',
      cornerShort: 'Frame',
      cornerHint:
          'Interlocks directly onto the outer corner subpanel dovetails. Fit flush before sliding the outer border over it.',
      horizTitle: 'Horizontal Frame Rail',
      horizShort: 'H-Frame',
      horizHint:
          'Bridges the straight horizontal edge between TL & TR (or BL & BR) corner frames.',
      vertTitle: 'Vertical Frame Rail',
      vertShort: 'V-Frame',
      vertHint:
          'Vertical outer lattice frame section along the left/right panel perimeter.',
      colorOffset: 2,
    );

    // Ring 2: Outer Trim Border (Corner Borders + Straight Border Bars)
    emitFrontPerimeterRing(
      corners: cornerBorders,
      horizRails: horizBorders,
      vertRails: vertBorders,
      rIn: r2In,
      rOut: r2Out,
      cornerTitle: 'Corner Border',
      cornerShort: 'Border',
      cornerHint:
          'L-shaped outer corner border trim. Slides around the corner frame to lock the perimeter miter cleanly.',
      horizTitle: 'Horizontal Border Bar',
      horizShort: 'H-Border',
      horizHint:
          'Straight outer horizontal trim bar along the top/bottom perimeter.',
      vertTitle: 'Vertical Border Bar',
      vertShort: 'V-Border',
      vertHint:
          'Straight outer vertical trim bar along the left/right perimeter.',
      colorOffset: 8,
    );

    // -------------------------------------------------------------------------
    // 4. LAYER 3: SEAM COVERS (placed directly ON the exact subpanel joints!)
    // -------------------------------------------------------------------------
    final vertSeams = <_RawPhysicalPart>[];
    final horizSeams = <_RawPhysicalPart>[];
    final edgeSeams = <_RawPhysicalPart>[];
    final cornerSeams = <BlowoutSide, List<_RawPhysicalPart>>{};

    for (final rp in seamParts) {
      if (rp.sourcePlateId == 14 ||
          rp.sourcePlateId == 4 ||
          rp.sourcePlateId == 6) {
        vertSeams.add(rp);
      } else if (rp.sourcePlateId == 15 ||
          rp.sourcePlateId == 11 ||
          rp.sourcePlateId == 9) {
        horizSeams.add(rp);
      } else if (rp.sourcePlateId == 16) {
        edgeSeams.add(rp);
      } else if (rp.sourcePlateId == 3) {
        cornerSeams.putIfAbsent(BlowoutSide.topLeft, () => []).add(rp);
      } else if (rp.sourcePlateId == 5) {
        cornerSeams.putIfAbsent(BlowoutSide.topRight, () => []).add(rp);
      } else if (rp.sourcePlateId == 10) {
        cornerSeams.putIfAbsent(BlowoutSide.bottomLeft, () => []).add(rp);
      } else if (rp.sourcePlateId == 8) {
        cornerSeams.putIfAbsent(BlowoutSide.bottomRight, () => []).add(rp);
      } else {
        edgeSeams.add(rp);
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

    final seamWidth = (minDim * 0.024).clamp(4.5, 8.5);
    final zigAmp = math.min(colW * 0.24, 11.0);
    var seamColorCursor = 4;

    // 4a. Vertical Zigzag Seams — subdivided cleanly along each vertical joint
    final vJointSlots = <({double x, double y0, double y1, int cIdx, int rIdx})>[
      for (var c = 0; c < colJointXs.length; c++)
        for (final rs in rowSpans)
          (x: colJointXs[c], y0: rs.y0, y1: rs.y1, cIdx: c, rIdx: rs.rowIdx),
    ];
    final vGrouped = <int, List<_RawPhysicalPart>>{};
    for (var i = 0; i < vertSeams.length; i++) {
      final slotIdx = vJointSlots.isNotEmpty ? i % vJointSlots.length : 0;
      vGrouped.putIfAbsent(slotIdx, () => []).add(vertSeams[i]);
    }
    for (final entry in vGrouped.entries) {
      final slot = vJointSlots.isNotEmpty
          ? vJointSlots[entry.key]
          : (
              x: panelW * 0.5,
              y0: 4.0,
              y1: panelH - 4.0,
              cIdx: 0,
              rIdx: 0,
            );
      final list = entry.value;
      final pad = 3.0;
      final totalLen = math.max(18.0, (slot.y1 - slot.y0) - pad * 2);
      final segLen = (totalLen - ringGap * (list.length - 1)) / list.length;

      for (var k = 0; k < list.length; k++) {
        final rp = list[k];
        final sy0 = slot.y0 + pad + k * (segLen + ringGap);
        final sy1 = sy0 + segLen;
        final pts = _buildVerticalZigzag(
          x: slot.x,
          y0: sy0,
          y1: sy1,
          stepY: pitch * 0.5,
          ampX: zigAmp,
        );
        final b = _boundsOfPoints(pts, inflate: seamWidth * 0.6);
        final mid = Offset(slot.x, (sy0 + sy1) * 0.5);
        pieces.add(BlowoutPiece(
          id: 'seam_v_${pieceSeq++}',
          title:
              'Vertical Zigzag Seam — Joint C${slot.cIdx + 1}↔C${slot.cIdx + 2}, Row ${slot.rIdx + 1}${list.length > 1 ? " (${k + 1}/${list.length})" : ""}',
          shortLabel: 'V-Seam',
          orientationHint:
              'Snap directly into the front vertical zigzag joint between columns ${slot.cIdx + 1} & ${slot.cIdx + 2}. Mirror-flip if teeth do not drop in cleanly.',
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.vertSeam,
          side: BlowoutSide.interior,
          isRearPart: false,
          highlightColor: _colorAt(seamColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.seamRibbon,
          polygonMm: const [],
          polylineMm: pts,
          ribbonWidthMm: seamWidth,
          labelAnchorMm: mid,
          targetAnchorMm: mid,
          slotRectMm: null,
          gridCol: slot.cIdx,
          gridRow: slot.rIdx,
          stripIndex: k,
          stripCount: list.length,
          compactCenterMm: b.center,
          explodedCenterMm: b.center,
          displayWidthMm: math.max(10.0, b.width),
          displayHeightMm: math.max(10.0, b.height),
        ));
      }
    }

    // 4b. Horizontal Zigzag Seams — subdivided cleanly along each horizontal joint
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
              x0: 4.0,
              x1: panelW - 4.0,
              y: panelH * 0.5,
              cIdx: 0,
              rIdx: 0,
            );
      final list = entry.value;
      final pad = 3.0;
      final totalLen = math.max(18.0, (slot.x1 - slot.x0) - pad * 2);
      final segLen = (totalLen - ringGap * (list.length - 1)) / list.length;

      for (var k = 0; k < list.length; k++) {
        final rp = list[k];
        final sx0 = slot.x0 + pad + k * (segLen + ringGap);
        final sx1 = sx0 + segLen;
        final pts = [Offset(sx0, slot.y), Offset(sx1, slot.y)];
        final b = _boundsOfPoints(pts, inflate: seamWidth * 0.6);
        final mid = Offset((sx0 + sx1) * 0.5, slot.y);
        pieces.add(BlowoutPiece(
          id: 'seam_h_${pieceSeq++}',
          title:
              'Horizontal Seam — Joint R${slot.rIdx + 1}↔R${slot.rIdx + 2}, Col ${slot.cIdx + 1}${list.length > 1 ? " (${k + 1}/${list.length})" : ""}',
          shortLabel: 'H-Seam',
          orientationHint:
              'Snap into the front horizontal joint between rows ${slot.rIdx + 1} & ${slot.rIdx + 2}. Add a tiny dab of super glue underneath if desired.',
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.horizSeam,
          side: BlowoutSide.interior,
          isRearPart: false,
          highlightColor: _colorAt(seamColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.seamRibbon,
          polygonMm: const [],
          polylineMm: pts,
          ribbonWidthMm: seamWidth,
          labelAnchorMm: mid,
          targetAnchorMm: mid,
          slotRectMm: null,
          gridCol: slot.cIdx,
          gridRow: slot.rIdx,
          stripIndex: k,
          stripCount: list.length,
          compactCenterMm: b.center,
          explodedCenterMm: b.center,
          displayWidthMm: math.max(10.0, b.width),
          displayHeightMm: math.max(10.0, b.height),
        ));
      }
    }

    // 4c. Edge Seams — along left & right outer edges without overlap
    if (edgeSeams.isNotEmpty) {
      final leftEdges = <_RawPhysicalPart>[];
      final rightEdges = <_RawPhysicalPart>[];
      for (var i = 0; i < edgeSeams.length; i++) {
        (i.isEven ? leftEdges : rightEdges).add(edgeSeams[i]);
      }

      void emitEdgeSeams(List<_RawPhysicalPart> list, bool onLeft) {
        if (list.isEmpty) return;
        final x = onLeft ? 0.0 : panelW;
        final segH = math.max(14.0, (panelH - 16.0 - ringGap * (list.length - 1)) / list.length);
        for (var i = 0; i < list.length; i++) {
          final rp = list[i];
          final y0 = 8.0 + i * (segH + ringGap);
          final y1 = y0 + segH;
          final pts = [Offset(x, y0), Offset(x, y1)];
          final b = _boundsOfPoints(pts, inflate: seamWidth * 0.65);
          final mid = Offset(x, (y0 + y1) * 0.5);
          pieces.add(BlowoutPiece(
            id: 'seam_e_${pieceSeq++}',
            title:
                'Edge Seam Cover — ${onLeft ? "Left" : "Right"} Side${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
            shortLabel: 'Edge',
            orientationHint:
                'Snap into the ${onLeft ? "left" : "right"} outer subpanel edge seam groove before locking the final borders.',
            layer: AssemblyLayer.seamCovers,
            role: BlowoutPartRole.edgeSeam,
            side: onLeft ? BlowoutSide.left : BlowoutSide.right,
            isRearPart: false,
            highlightColor: _colorAt(seamColorCursor++),
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            shape: BlowoutPieceShape.seamRibbon,
            polygonMm: const [],
            polylineMm: pts,
            ribbonWidthMm: seamWidth,
            labelAnchorMm: mid,
            targetAnchorMm: mid,
            slotRectMm: null,
            gridCol: null,
            gridRow: i,
            stripIndex: i,
            stripCount: list.length,
            compactCenterMm: b.center,
            explodedCenterMm: b.center,
            displayWidthMm: math.max(10.0, b.width),
            displayHeightMm: math.max(10.0, b.height),
          ));
        }
      }

      emitEdgeSeams(leftEdges, true);
      emitEdgeSeams(rightEdges, false);
    }

    // 4d. Corner-bundled Seams — along the top/bottom corner border seam lines
    for (final entry in cornerSeams.entries) {
      final side = entry.key;
      final list = entry.value;
      if (list.isEmpty) continue;
      final isLeft =
          side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
      final isTop =
          side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
      final y = isTop ? 0.0 : panelH;
      final xStart = isLeft ? 6.0 : panelW * 0.5 + 4.0;
      final xEnd = isLeft ? panelW * 0.5 - 4.0 : panelW - 6.0;
      final totalW = math.max(18.0, xEnd - xStart);
      final segW = (totalW - ringGap * (list.length - 1)) / list.length;
      final code = _sideCode(side);

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final sx0 = xStart + i * (segW + ringGap);
        final sx1 = sx0 + segW;
        final pts = [Offset(sx0, y), Offset(sx1, y)];
        final b = _boundsOfPoints(pts, inflate: seamWidth * 0.65);
        final mid = Offset((sx0 + sx1) * 0.5, y);
        pieces.add(BlowoutPiece(
          id: 'seam_c_${pieceSeq++}',
          title:
              '$code Border Seam Cover${list.length > 1 ? " (${i + 1}/${list.length})" : ""}',
          shortLabel: '$code Seam',
          orientationHint:
              'Snaps cleanly into the $code border-to-subpanel front seam groove.',
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.cornerSeam,
          side: side,
          isRearPart: false,
          highlightColor: _colorAt(seamColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.seamRibbon,
          polygonMm: const [],
          polylineMm: pts,
          ribbonWidthMm: seamWidth,
          labelAnchorMm: mid,
          targetAnchorMm: mid,
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: list.length,
          compactCenterMm: b.center,
          explodedCenterMm: b.center,
          displayWidthMm: math.max(10.0, b.width),
          displayHeightMm: math.max(10.0, b.height),
        ));
      }
    }

    // -------------------------------------------------------------------------
    // 5. REAR & WALL HANGERS (Back-of-panel perimeter standoffs + corner hangers
    //    + compact top wall-mounting strip — ZERO giant orbits!)
    // -------------------------------------------------------------------------
    final rearBand = (frameBand * 0.85).clamp(11.0, 21.0);
    final rearIn = ringGap;
    final rearOut = rearIn + rearBand;
    var rearColorCursor = 0;

    // Distribute all Rear Border BG standoff rails cleanly onto the 4 back edges
    final topBbs = <_RawPhysicalPart>[];
    final botBbs = <_RawPhysicalPart>[];
    final leftBbs = <_RawPhysicalPart>[];
    final rightBbs = <_RawPhysicalPart>[];

    for (var i = 0; i < horizBbs.length; i++) {
      (i.isEven ? topBbs : botBbs).add(horizBbs[i]);
    }
    for (var i = 0; i < vertBbs.length; i++) {
      (i.isEven ? leftBbs : rightBbs).add(vertBbs[i]);
    }
    // Corner-bundled Rear BBs: distribute cleanly across their adjacent edges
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
        // Alternate between horizontal and vertical edge of that corner
        if (i.isEven) {
          final hBucket = isTop ? topBbs : botBbs;
          if (isLeft) {
            hBucket.insert(0, list[i]);
          } else {
            hBucket.add(list[i]);
          }
        } else {
          final vBucket = isLeft ? leftBbs : rightBbs;
          if (isTop) {
            vBucket.insert(0, list[i]);
          } else {
            vBucket.add(list[i]);
          }
        }
      }
    }

    void emitRearHorizEdge(List<_RawPhysicalPart> list, bool isTop) {
      if (list.isEmpty) return;
      final startX = -rearOut;
      final endX = panelW + rearOut;
      final totalW = endX - startX;
      final segW = (totalW - ringGap * (list.length - 1)) / list.length;
      final y0 = isTop ? -rearOut : panelH + rearIn;
      final y1 = isTop ? -rearIn : panelH + rearOut;
      final edgeName = isTop ? 'Top' : 'Bottom';
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final x0 = startX + i * (segW + ringGap);
        final rect = Rect.fromLTRB(x0, y0, x0 + segW, y1);
        pieces.add(BlowoutPiece(
          id: 'rear_bb_h_${pieceSeq++}',
          title:
              '$edgeName Rear Border Standoff${list.length > 1 ? " (${i + 1} of ${list.length})" : ""}',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm rear Border Background standoff rail. Snaps into the back $edgeName perimeter channel (doubles as LED strip channel).',
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.borderBg,
          side: isTop ? BlowoutSide.top : BlowoutSide.bottom,
          isRearPart: true,
          highlightColor: _colorAt(rearColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.polygon,
          polygonMm: _rectPolygon(rect),
          polylineMm: const [],
          ribbonWidthMm: 0,
          labelAnchorMm: rect.center,
          targetAnchorMm: Offset(rect.center.dx, isTop ? 0.0 : panelH),
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: list.length,
          compactCenterMm: rect.center,
          explodedCenterMm: rect.center,
          displayWidthMm: math.max(10.0, rect.width),
          displayHeightMm: math.max(10.0, rect.height),
        ));
      }
    }

    void emitRearVertEdge(List<_RawPhysicalPart> list, bool isLeft) {
      if (list.isEmpty) return;
      final startY = -rearIn + ringGap;
      final endY = panelH + rearIn - ringGap;
      final totalH = math.max(20.0, endY - startY);
      final segH = (totalH - ringGap * (list.length - 1)) / list.length;
      final x0 = isLeft ? -rearOut : panelW + rearIn;
      final x1 = isLeft ? -rearIn : panelW + rearOut;
      final sideName = isLeft ? 'Left' : 'Right';
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final y0 = startY + i * (segH + ringGap);
        final rect = Rect.fromLTRB(x0, y0, x1, y0 + segH);
        pieces.add(BlowoutPiece(
          id: 'rear_bb_v_${pieceSeq++}',
          title:
              '$sideName Rear Border Standoff${list.length > 1 ? " (${i + 1} of ${list.length})" : ""}',
          shortLabel: 'Rear BB',
          orientationHint:
              '3mm rear Border Background standoff rail. Snaps into the back $sideName perimeter channel (doubles as LED strip channel).',
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.borderBg,
          side: isLeft ? BlowoutSide.left : BlowoutSide.right,
          isRearPart: true,
          highlightColor: _colorAt(rearColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.polygon,
          polygonMm: _rectPolygon(rect),
          polylineMm: const [],
          ribbonWidthMm: 0,
          labelAnchorMm: rect.center,
          targetAnchorMm: Offset(isLeft ? 0.0 : panelW, rect.center.dy),
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: list.length,
          compactCenterMm: rect.center,
          explodedCenterMm: rect.center,
          displayWidthMm: math.max(10.0, rect.width),
          displayHeightMm: math.max(10.0, rect.height),
        ));
      }
    }

    emitRearHorizEdge(topBbs, true);
    emitRearHorizEdge(botBbs, false);
    emitRearVertEdge(leftBbs, true);
    emitRearVertEdge(rightBbs, false);

    // Wall Hangers — placed right inside the TL & TR rear corners of the panel!
    final hangerW = math.min(panelW * 0.34, 68.0);
    final hangerH = math.min(panelH * 0.24, 38.0);
    for (final entry in hangers.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR (${calc.wallHangerVariant})';
      for (var i = 0; i < entry.value.length; i++) {
        final rp = entry.value[i];
        final x0 = isLeft ? 8.0 : panelW - hangerW - 8.0;
        final y0 = 8.0 + i * (hangerH + 6.0);
        final rect = Rect.fromLTWH(x0, y0, hangerW, hangerH);
        pieces.add(BlowoutPiece(
          id: 'outer_hanger_${pieceSeq++}',
          title: '$code Rear Wall Hanger',
          shortLabel: isLeft ? 'TL Hanger' : 'TR Hanger',
          orientationHint:
              'Attach face-down onto the rear ${isLeft ? "top-left" : "top-right"} corner (5 walls, 15% gyroid for strength). Engages wall French cleat.',
          layer: AssemblyLayer.outerFrame,
          role: BlowoutPartRole.wallHanger,
          side: side,
          isRearPart: true,
          highlightColor: _colorAt(rearColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.meshPart,
          polygonMm: _rectPolygon(rect),
          polylineMm: const [],
          ribbonWidthMm: 0,
          labelAnchorMm: rect.center,
          targetAnchorMm: rect.center,
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: entry.value.length,
          compactCenterMm: rect.center,
          explodedCenterMm: rect.center,
          displayWidthMm: rect.width,
          displayHeightMm: rect.height,
        ));
      }
    }

    // Wall Cleats & 0.4mm Drill Templates — compact wall-mount strip right above top edge
    final kitH = math.min(28.0, math.max(18.0, panelH * 0.14));
    final kitBottom = -rearOut - 8.0;
    final kitTop = kitBottom - kitH;
    for (final entry in mountingAccessories.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR';
      final list = entry.value;
      final halfSpan = math.max(40.0, panelW * 0.46);
      final segW = math.min(
        56.0,
        (halfSpan - ringGap * (list.length - 1)) / math.max(1, list.length),
      );

      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final isCleat = rp.role == BlowoutPartRole.wallCleat;
        final x0 = isLeft
            ? i * (segW + ringGap)
            : panelW - (i + 1) * segW - i * ringGap;
        final rect = Rect.fromLTRB(x0, kitTop, x0 + segW, kitBottom);
        pieces.add(BlowoutPiece(
          id: 'outer_mount_${pieceSeq++}',
          title: isCleat
              ? '$code Slotted Wall Cleat'
              : '$code Wall Drill Marking Template',
          shortLabel: isCleat ? '$code Cleat' : '$code Template',
          orientationHint: isCleat
              ? 'Screw firmly into drywall anchors on your wall. Panel French cleat hangs across ALL rungs.'
              : 'Thin 0.4mm alignment jig — hold against top corner pencil mark on the wall to mark exact screw centers.',
          layer: AssemblyLayer.outerFrame,
          role: rp.role,
          side: BlowoutSide.mountingKit,
          isRearPart: true,
          highlightColor: _colorAt(rearColorCursor++),
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          shape: BlowoutPieceShape.meshPart,
          polygonMm: _rectPolygon(rect),
          polylineMm: const [],
          ribbonWidthMm: 0,
          labelAnchorMm: rect.center,
          targetAnchorMm: Offset(isLeft ? 18.0 : panelW - 18.0, 0.0),
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: list.length,
          compactCenterMm: rect.center,
          explodedCenterMm: rect.center,
          displayWidthMm: rect.width,
          displayHeightMm: rect.height,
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

  static List<Offset> _buildVerticalZigzag({
    required double x,
    required double y0,
    required double y1,
    required double stepY,
    required double ampX,
  }) {
    final len = math.max(4.0, y1 - y0);
    final steps = math.max(2, (len / math.max(8.0, stepY)).round());
    final dy = len / steps;
    final pts = <Offset>[];
    for (var i = 0; i <= steps; i++) {
      final y = y0 + i * dy;
      final dir = (i == 0 || i == steps) ? 0.0 : (i.isOdd ? 1.0 : -1.0);
      pts.add(Offset(x + dir * ampX, y));
    }
    return pts;
  }

  /// Codex-verified Z-height + official sourcePlateId classification rule.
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
      return (
        layer: AssemblyLayer.seamCovers,
        role: const {4, 6}.contains(sourcePlateId)
            ? BlowoutPartRole.vertSeam
            : const {9, 11}.contains(sourcePlateId)
                ? BlowoutPartRole.horizSeam
                : BlowoutPartRole.cornerSeam,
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

    // Corner plates (3, 5, 8, 10) at 12mm height
    if (minSpan <= 12.0) {
      return (
        layer: AssemblyLayer.outerFrame,
        role: widthMm >= depthMm
            ? BlowoutPartRole.horizBorder
            : BlowoutPartRole.vertBorder,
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
