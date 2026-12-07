import 'dart:math' as math;
import 'dart:ui';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'mesh_builder.dart';
import 'panel_calculator.dart';
import 'threemf_exporter.dart';

/// The 3 architectural layers of the Kumiko Blowout Assembly Schema.
enum AssemblyLayer {
  inner(
    label: 'Inner',
    subtitle: 'Modular subpanels (TL / ML / BL / TR / MR / BR)',
    accentColor: Color(0xFF4DB6AC),
  ),
  outerFrame(
    label: 'Outer Frame',
    subtitle: 'Corner frames, outer borders, rear standoffs & wall hangers',
    accentColor: Color(0xFFD99B5E),
  ),
  seamCovers(
    label: 'Seam Covers',
    subtitle: 'Vertical zigzag, horizontal zigzag & edge joint seams',
    accentColor: Color(0xFF7986CB),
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
  all('All Layers'),
  inner('Inner'),
  outerFrame('Outer Frame'),
  seamCovers('Seam Covers');

  final String label;
  const AssemblyLayerFilter(this.label);

  bool includes(AssemblyLayer layer) => switch (this) {
        AssemblyLayerFilter.all => true,
        AssemblyLayerFilter.inner => layer == AssemblyLayer.inner,
        AssemblyLayerFilter.outerFrame => layer == AssemblyLayer.outerFrame,
        AssemblyLayerFilter.seamCovers => layer == AssemblyLayer.seamCovers,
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

/// One physical printed component placed in the Blowout Assembly Schema,
/// linked 1-to-1 to its exact packed `.3mf` plate, item index, and optional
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

  // Exact provenance in the compiled `.3mf` export:
  final int plateId; // 1-based packed output plate (P1..PN)
  final String plateName;
  final int itemIndex; // 0-based index inside BuildPlatePlan.items
  final int? componentIndex; // non-null for multi-component assemblies
  final int sourcePlateId; // Official MakerWorld source plate (1..21)
  final String meshKey;

  // Logical panel destination (in panel mm space [0..panelW, 0..panelH]):
  final Offset targetAnchorMm;
  final Rect? slotRectMm; // For inner subpanel slots
  final int? gridCol;
  final int? gridRow;
  final int stripIndex; // 0-based strip index when a slot splits into k pieces
  final int stripCount;

  // Base exploded placement anchor (computed for spread = 0 and spread = 1):
  final Offset compactCenterMm;
  final Offset explodedCenterMm;
  final double displayWidthMm;
  final double displayHeightMm;
  final double displayRotDeg; // visual rotation in schema space

  const BlowoutPiece({
    required this.id,
    required this.title,
    required this.shortLabel,
    required this.orientationHint,
    required this.layer,
    required this.role,
    required this.side,
    required this.isRearPart,
    required this.plateId,
    required this.plateName,
    required this.itemIndex,
    required this.componentIndex,
    required this.sourcePlateId,
    required this.meshKey,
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

  /// Interpolated center for `spread ∈ [0.0, 1.0]`.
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

  String get plateBadge => 'P$plateId';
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
  final double panelWidthMm;
  final double panelHeightMm;
  final double bedSizeMm;
  final List<BlowoutPiece> pieces;
  final Map<int, BuildPlatePlan> plateById;
  final Map<String, Mesh3D> meshes;
  final Map<String, List<InsertPlateLocation>> bgLocationsByColorHex;
  final Map<String, List<InsertPlateLocation>> insertLocationsByGroupKey;

  const AssemblyBlowoutPlan({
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
          if (filter.includes(p.layer)) p,
      ];

  int countForLayer(AssemblyLayer layer) {
    var n = 0;
    for (final p in pieces) {
      if (p.layer == layer) n++;
    }
    return n;
  }

  /// Overall scene bounding box in logical mm coordinates for a given filter & spread.
  Rect sceneBoundsFor(AssemblyLayerFilter filter, double spread) {
    var minX = -18.0;
    var minY = -18.0;
    var maxX = panelWidthMm + 18.0;
    var maxY = panelHeightMm + 18.0;

    for (final p in pieces) {
      if (!filter.includes(p.layer)) continue;
      final r = p.rectForSpread(spread).inflate(18.0);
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

/// Builds a collision-free, provenance-backed 3-layer Blowout Assembly Schema
/// directly from the compiled `.3mf` [ThreeMfExportResult].
class AssemblyBlowoutBuilder {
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

    final plateById = <int, BuildPlatePlan>{
      for (final pl in exportResult.plates) pl.plateId: pl,
    };

    // -------------------------------------------------------------------------
    // 1. Extract & classify EVERY physical frame/border/seam/hanger part
    //    (splitting multi-component root objects like Small Plate 11's 6-part
    //    assembly and 2-rail BB bundles into distinct physical pieces).
    // -------------------------------------------------------------------------
    final rawParts = <_RawPhysicalPart>[];
    final bgLocationsByColorHex = <String, List<InsertPlateLocation>>{};
    final insertLocationsByGroupKey = <String, List<InsertPlateLocation>>{};

    // Build reverse lookup for pattern inserts (`mw_insert_<n>_...` -> patternId)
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

      // Frame / Border / Seam / Hanger packed plate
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

    // Refine corner frame vs corner border on Plates 3, 5, 8, 10 using relative
    // triangle density within each corner plate (lattice frames always have
    // significantly more triangles than smooth L-shaped corner borders).
    final refinedParts = _refineCornerRoles(rawParts);

    // -------------------------------------------------------------------------
    // 2. Build Exploded Layout for Layer 1: INNER (Subpanels)
    // -------------------------------------------------------------------------
    final pieces = <BlowoutPiece>[];
    final innerParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.inner).toList();
    final outerParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.outerFrame).toList();
    final seamParts =
        refinedParts.where((p) => p.layer == AssemblyLayer.seamCovers).toList();

    final nCols = math.max(1, calc.nCols);
    final nRows = math.max(1, calc.nRows);

    // Inner explosion gap scales cleanly with spread so seams fit in between!
    const innerGapCompact = 10.0;
    const innerGapExpanded = 38.0;

    Offset innerSlotShift(int gridCol, int gridRow, double gap) => Offset(
          (gridCol - (nCols - 1) * 0.5) * gap,
          (gridRow - (nRows - 1) * 0.5) * gap,
        );

    final innerBySourcePlate = <int, List<_RawPhysicalPart>>{};
    for (final p in innerParts) {
      innerBySourcePlate.putIfAbsent(p.sourcePlateId, () => []).add(p);
    }
    // Sort deterministically by plateId, itemIndex, sourceObjectId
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

    var pieceSeq = 0;
    for (final type in SubpanelType.values) {
      final slots = slotsByType[type] ?? const <SubpanelSlot>[];
      final spid = sourcePlateForSubpanelType(type);
      final parts = List<_RawPhysicalPart>.from(
        innerBySourcePlate[spid] ?? const <_RawPhysicalPart>[],
      );
      if (slots.isEmpty || parts.isEmpty) continue;

      // Determine how many physical pieces belong to each logical slot of this
      // SubpanelType (e.g., 1 for TL/ML, or 3–4 strips per slot for colIdx=1 TR/MR).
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
            : math.min(perSlot, math.max(1, remainingParts - (remainingSlots - 1)));
        if (takeCount <= 0) continue;

        final slotParts = parts.sublist(cursor, cursor + takeCount);
        cursor += takeCount;

        final compactShift =
            innerSlotShift(slot.colIdx, slot.rowIdx, innerGapCompact);
        final expandedShift =
            innerSlotShift(slot.colIdx, slot.rowIdx, innerGapExpanded);

        for (var k = 0; k < slotParts.length; k++) {
          final rp = slotParts[k];
          final isMulti = slotParts.length > 1;
          final subW = slotRect.width;
          final subH = isMulti
              ? (slotRect.height - (slotParts.length - 1) * 4.0) /
                  slotParts.length
              : slotRect.height;
          final localDy = isMulti
              ? (k - (slotParts.length - 1) * 0.5) * (subH + 4.0)
              : 0.0;
          final extraExpDy = isMulti
              ? (k - (slotParts.length - 1) * 0.5) * 9.0
              : 0.0;

          final baseCenter = slotRect.center + Offset(0, localDy);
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
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            targetAnchorMm: baseCenter,
            slotRectMm: slotRect,
            gridCol: slot.colIdx,
            gridRow: slot.rowIdx,
            stripIndex: k,
            stripCount: slotParts.length,
            compactCenterMm: baseCenter + compactShift,
            explodedCenterMm:
                baseCenter + expandedShift + Offset(0, extraExpDy),
            displayWidthMm: math.max(26.0, subW * 0.90),
            displayHeightMm: math.max(22.0, subH * 0.90),
          ));
        }
      }
    }

    // Effective outer extent of the inner subpanel explosion (so Outer Frame
    // lanes always sit cleanly OUTSIDE the exploded subpanels!).
    final innerHalfExpandX = ((nCols - 1) * 0.5) * innerGapExpanded;
    final innerHalfExpandY = ((nRows - 1) * 0.5) * innerGapExpanded;
    final innerHalfCompactX = ((nCols - 1) * 0.5) * innerGapCompact;
    final innerHalfCompactY = ((nRows - 1) * 0.5) * innerGapCompact;

    // -------------------------------------------------------------------------
    // 3. Build Exploded Layout for Layer 3: SEAM COVERS
    //    Positioned cleanly along inter-subpanel joint lines so in "All Layers"
    //    they sit right in the opened gaps between subpanels, and in "Seam
    //    Covers" they float cleanly on their exact joint grooves!
    // -------------------------------------------------------------------------
    final vertSeams = <_RawPhysicalPart>[];
    final horizSeams = <_RawPhysicalPart>[];
    final edgeSeams = <_RawPhysicalPart>[];
    final cornerSeams = <BlowoutSide, List<_RawPhysicalPart>>{};

    for (final rp in seamParts) {
      if (rp.sourcePlateId == 14) {
        vertSeams.add(rp);
      } else if (rp.sourcePlateId == 15) {
        horizSeams.add(rp);
      } else if (rp.sourcePlateId == 16) {
        edgeSeams.add(rp);
      } else if (rp.sourcePlateId == 11) {
        horizSeams.add(rp);
      } else if (rp.sourcePlateId == 4 || rp.sourcePlateId == 6) {
        vertSeams.add(rp);
      } else if (rp.sourcePlateId == 9) {
        horizSeams.add(rp);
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

    // Collect vertical joint coordinates (between col c and col c+1, for each row r)
    final colJointXs = <double>[];
    final rowJointYs = <double>[];
    final uniqueStartCols = calc.subpanels.map((s) => s.startTriCol).toSet().toList()..sort();
    final uniqueStartRows = calc.subpanels.map((s) => s.startTriRow).toSet().toList()..sort();
    for (var i = 1; i < uniqueStartCols.length; i++) {
      colJointXs.add(uniqueStartCols[i] * colW);
    }
    for (var i = 1; i < uniqueStartRows.length; i++) {
      rowJointYs.add(uniqueStartRows[i] * pitch);
    }

    final rowSpans = <({double y0, double y1, int rowIdx})>[];
    for (var r = 0; r < uniqueStartRows.length; r++) {
      final y0 = uniqueStartRows[r] * pitch;
      final y1 = r + 1 < uniqueStartRows.length
          ? uniqueStartRows[r + 1] * pitch
          : panelH;
      rowSpans.add((y0: y0, y1: y1, rowIdx: r));
    }
    final colSpans = <({double x0, double x1, int colIdx})>[];
    for (var c = 0; c < uniqueStartCols.length; c++) {
      final x0 = uniqueStartCols[c] * colW;
      final x1 = c + 1 < uniqueStartCols.length
          ? uniqueStartCols[c + 1] * colW
          : panelW;
      colSpans.add((x0: x0, x1: x1, colIdx: c));
    }

    // Place vertical seams along each (colJoint, rowSpan)
    final vJointSlots = <({double x, double y, double h, int cIdx, int rIdx})>[];
    for (var c = 0; c < colJointXs.length; c++) {
      for (final rs in rowSpans) {
        vJointSlots.add((
          x: colJointXs[c],
          y: (rs.y0 + rs.y1) * 0.5,
          h: rs.y1 - rs.y0,
          cIdx: c,
          rIdx: rs.rowIdx,
        ));
      }
    }
    for (var i = 0; i < vertSeams.length; i++) {
      final rp = vertSeams[i];
      final slot = vJointSlots.isNotEmpty
          ? vJointSlots[i % vJointSlots.length]
          : (x: panelW * 0.5, y: panelH * 0.5, h: pitch * 2.0, cIdx: 0, rIdx: 0);
      final stackTier =
          vJointSlots.isNotEmpty ? i ~/ vJointSlots.length : i;
      final compactBaseX = slot.x +
          ((slot.cIdx + 0.5) - (nCols - 1) * 0.5) * innerGapCompact;
      final compactBaseY =
          slot.y + (slot.rIdx - (nRows - 1) * 0.5) * innerGapCompact;
      final expBaseX = slot.x +
          ((slot.cIdx + 0.5) - (nCols - 1) * 0.5) * innerGapExpanded;
      final expBaseY =
          slot.y + (slot.rIdx - (nRows - 1) * 0.5) * innerGapExpanded;

      final tierOffset = stackTier == 0
          ? 0.0
          : (stackTier.isOdd ? 1.0 : -1.0) * ((stackTier + 1) ~/ 2) * 28.0;

      pieces.add(BlowoutPiece(
        id: 'seam_v_${pieceSeq++}',
        title:
            'Vertical Zigzag Seam — Joint C${slot.cIdx + 1}↔C${slot.cIdx + 2}, Row ${slot.rIdx + 1}',
        shortLabel: 'V-Seam',
        orientationHint:
            'Snap into front vertical zigzag joint between columns ${slot.cIdx + 1} & ${slot.cIdx + 2}. Mirror-flip if top/bottom teeth do not drop in cleanly.',
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.vertSeam,
        side: BlowoutSide.interior,
        isRearPart: false,
        plateId: rp.plateId,
        plateName: rp.plateName,
        itemIndex: rp.itemIndex,
        componentIndex: rp.componentIndex,
        sourcePlateId: rp.sourcePlateId,
        meshKey: rp.meshKey,
        targetAnchorMm: Offset(slot.x, slot.y),
        slotRectMm: null,
        gridCol: slot.cIdx,
        gridRow: slot.rIdx,
        stripIndex: stackTier,
        stripCount: 1,
        compactCenterMm: Offset(compactBaseX + tierOffset * 0.5, compactBaseY),
        explodedCenterMm: Offset(expBaseX + tierOffset, expBaseY),
        displayWidthMm: 22.0,
        displayHeightMm: math.min(slot.h * 0.72, 72.0),
      ));
    }

    // Place horizontal seams along each (rowJoint, colSpan)
    final hJointSlots = <({double x, double y, double w, int cIdx, int rIdx})>[];
    for (var r = 0; r < rowJointYs.length; r++) {
      for (final cs in colSpans) {
        hJointSlots.add((
          x: (cs.x0 + cs.x1) * 0.5,
          y: rowJointYs[r],
          w: cs.x1 - cs.x0,
          cIdx: cs.colIdx,
          rIdx: r,
        ));
      }
    }
    for (var i = 0; i < horizSeams.length; i++) {
      final rp = horizSeams[i];
      final slot = hJointSlots.isNotEmpty
          ? hJointSlots[i % hJointSlots.length]
          : (x: panelW * 0.5, y: panelH * 0.5, w: colW * 2.0, cIdx: 0, rIdx: 0);
      final stackTier =
          hJointSlots.isNotEmpty ? i ~/ hJointSlots.length : i;
      final compactBaseX =
          slot.x + (slot.cIdx - (nCols - 1) * 0.5) * innerGapCompact;
      final compactBaseY = slot.y +
          ((slot.rIdx + 0.5) - (nRows - 1) * 0.5) * innerGapCompact;
      final expBaseX =
          slot.x + (slot.cIdx - (nCols - 1) * 0.5) * innerGapExpanded;
      final expBaseY = slot.y +
          ((slot.rIdx + 0.5) - (nRows - 1) * 0.5) * innerGapExpanded;
      final tierOffset = stackTier == 0
          ? 0.0
          : (stackTier.isOdd ? 1.0 : -1.0) * ((stackTier + 1) ~/ 2) * 28.0;

      pieces.add(BlowoutPiece(
        id: 'seam_h_${pieceSeq++}',
        title:
            'Horizontal Zigzag Seam — Joint R${slot.rIdx + 1}↔R${slot.rIdx + 2}, Col ${slot.cIdx + 1}',
        shortLabel: 'H-Seam',
        orientationHint:
            'Snap into front horizontal joint between rows ${slot.rIdx + 1} & ${slot.rIdx + 2}. Add a tiny dab of super glue underneath if desired.',
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.horizSeam,
        side: BlowoutSide.interior,
        isRearPart: false,
        plateId: rp.plateId,
        plateName: rp.plateName,
        itemIndex: rp.itemIndex,
        componentIndex: rp.componentIndex,
        sourcePlateId: rp.sourcePlateId,
        meshKey: rp.meshKey,
        targetAnchorMm: Offset(slot.x, slot.y),
        slotRectMm: null,
        gridCol: slot.cIdx,
        gridRow: slot.rIdx,
        stripIndex: stackTier,
        stripCount: 1,
        compactCenterMm: Offset(compactBaseX, compactBaseY + tierOffset * 0.5),
        explodedCenterMm: Offset(expBaseX, expBaseY + tierOffset),
        displayWidthMm: math.min(slot.w * 0.72, 74.0),
        displayHeightMm: 22.0,
      ));
    }

    // Place edge seams along left/right edge transitions
    for (var i = 0; i < edgeSeams.length; i++) {
      final rp = edgeSeams[i];
      final onLeft = i.isEven;
      final rIdx = rowJointYs.isNotEmpty ? (i ~/ 2) % rowJointYs.length : 0;
      final y = rowJointYs.isNotEmpty
          ? rowJointYs[rIdx]
          : panelH * ((i + 1) / (edgeSeams.length + 1));
      final targetX = onLeft ? 0.0 : panelW;
      final dir = onLeft ? -1.0 : 1.0;

      pieces.add(BlowoutPiece(
        id: 'seam_e_${pieceSeq++}',
        title: 'Edge Seam Cover — ${onLeft ? "Left" : "Right"} Side',
        shortLabel: 'Edge Seam',
        orientationHint:
            'Snap into the ${onLeft ? "left" : "right"} outer subpanel edge seam joint before locking final borders.',
        layer: AssemblyLayer.seamCovers,
        role: BlowoutPartRole.edgeSeam,
        side: onLeft ? BlowoutSide.left : BlowoutSide.right,
        isRearPart: false,
        plateId: rp.plateId,
        plateName: rp.plateName,
        itemIndex: rp.itemIndex,
        componentIndex: rp.componentIndex,
        sourcePlateId: rp.sourcePlateId,
        meshKey: rp.meshKey,
        targetAnchorMm: Offset(targetX, y),
        slotRectMm: null,
        gridCol: null,
        gridRow: rIdx,
        stripIndex: 0,
        stripCount: 1,
        compactCenterMm: Offset(
          targetX + dir * (innerHalfCompactX + 20.0),
          y,
        ),
        explodedCenterMm: Offset(
          targetX + dir * (innerHalfExpandX + 34.0),
          y,
        ),
        displayWidthMm: 20.0,
        displayHeightMm: 52.0,
      ));
    }

    // Place corner-bundled seam covers near their corner transition joints
    for (final entry in cornerSeams.entries) {
      final side = entry.key;
      final list = entry.value;
      for (var i = 0; i < list.length; i++) {
        final rp = list[i];
        final isLeft =
            side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
        final isTop =
            side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
        final anchorX = isLeft ? colW * 1.2 : panelW - colW * 1.2;
        final anchorY = isTop ? 0.0 : panelH;
        final yDir = isTop ? -1.0 : 1.0;
        final label = _sideCode(side);

        pieces.add(BlowoutPiece(
          id: 'seam_c_${pieceSeq++}',
          title: '$label Corner Seam Cover',
          shortLabel: '$label Seam',
          orientationHint:
              'Snaps cleanly into the $label border-to-subpanel front seam groove.',
          layer: AssemblyLayer.seamCovers,
          role: BlowoutPartRole.cornerSeam,
          side: side,
          isRearPart: false,
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          targetAnchorMm: Offset(anchorX, anchorY),
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: list.length,
          compactCenterMm: Offset(
            anchorX + (isLeft ? -1 : 1) * (innerHalfCompactX * 0.4),
            anchorY + yDir * (innerHalfCompactY + 20.0 + i * 28.0),
          ),
          explodedCenterMm: Offset(
            anchorX + (isLeft ? -1 : 1) * (innerHalfExpandX * 0.4),
            anchorY + yDir * (innerHalfExpandY + 32.0 + i * 32.0),
          ),
          displayWidthMm: 62.0,
          displayHeightMm: 22.0,
        ));
      }
    }

    // -------------------------------------------------------------------------
    // 4. Build Exploded Layout for Layer 2: OUTER FRAME
    //    Clean concentric perimeter lanes around the 4 corners & 4 edges:
    //      Lane 0: Corner Frames & Straight Structural Outer Frame Rails
    //      Lane 1: Corner Borders & Straight Outer Border Rails
    //      Lane 2: Rear Border Background Standoffs + Wall Hangers / Cleats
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

    // Perimeter lane offsets (always clear of exploded inner subpanels + seams!)
    final laneBaseCompactX = innerHalfCompactX + 42.0;
    final laneBaseCompactY = innerHalfCompactY + 42.0;
    final laneBaseExpX = innerHalfExpandX + 70.0;
    final laneBaseExpY = innerHalfExpandY + 70.0;
    const laneStepCompact = 42.0;
    const laneStepExp = 58.0;

    // 4a. Corner Frames (Lane 0) & Corner Borders (Lane 1) & Corner BBs (Lane 2)
    void placeCornerGroup(
      Map<BlowoutSide, List<_RawPhysicalPart>> grouped, {
      required int lane,
      required String roleTitle,
      required String shortPrefix,
      required String hint,
      required double boxW,
      required double boxH,
    }) {
      for (final entry in grouped.entries) {
        final side = entry.key;
        final list = entry.value;
        final isLeft =
            side == BlowoutSide.topLeft || side == BlowoutSide.bottomLeft;
        final isTop =
            side == BlowoutSide.topLeft || side == BlowoutSide.topRight;
        final sx = isLeft ? -1.0 : 1.0;
        final sy = isTop ? -1.0 : 1.0;
        final anchor = Offset(isLeft ? 0.0 : panelW, isTop ? 0.0 : panelH);
        final code = _sideCode(side);

        for (var i = 0; i < list.length; i++) {
          final rp = list[i];
          final stepY = i * (boxH + 10.0);
          final compactCenter = Offset(
            anchor.dx + sx * (laneBaseCompactX + lane * laneStepCompact),
            anchor.dy +
                sy * (laneBaseCompactY + lane * laneStepCompact + stepY * 0.85),
          );
          final expCenter = Offset(
            anchor.dx + sx * (laneBaseExpX + lane * laneStepExp),
            anchor.dy + sy * (laneBaseExpY + lane * laneStepExp + stepY),
          );
          pieces.add(BlowoutPiece(
            id: 'outer_c_${pieceSeq++}',
            title:
                '$code $roleTitle${list.length > 1 ? " (${i + 1} of ${list.length})" : ""}',
            shortLabel: '$code $shortPrefix',
            orientationHint: hint,
            layer: AssemblyLayer.outerFrame,
            role: rp.role,
            side: side,
            isRearPart: rp.isRearPart,
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            targetAnchorMm: anchor,
            slotRectMm: null,
            gridCol: null,
            gridRow: null,
            stripIndex: i,
            stripCount: list.length,
            compactCenterMm: compactCenter,
            explodedCenterMm: expCenter,
            displayWidthMm: boxW,
            displayHeightMm: boxH,
          ));
        }
      }
    }

    placeCornerGroup(
      cornerFrames,
      lane: 0,
      roleTitle: 'Corner Frame',
      shortPrefix: 'Frame',
      hint:
          'Interlocks directly onto the outer corner subpanel dovetails. Fit flush before sliding the outer border over it.',
      boxW: 66.0,
      boxH: 48.0,
    );
    placeCornerGroup(
      cornerBorders,
      lane: 1,
      roleTitle: 'Corner Border',
      shortPrefix: 'Border',
      hint:
          'L-shaped outer corner border trim. Slides around the corner frame to lock the perimeter miter cleanly.',
      boxW: 68.0,
      boxH: 42.0,
    );
    placeCornerGroup(
      cornerBbs,
      lane: 2,
      roleTitle: 'Rear Border Standoff',
      shortPrefix: 'Rear BB',
      hint:
          'Rear-side border background standoff rail (3mm). Snaps into the back perimeter channel after flipping the panel.',
      boxW: 56.0,
      boxH: 20.0,
    );

    // 4b. Straight Horizontal Rails (Top & Bottom edges, split evenly!)
    void placeHorizontalRails(
      List<_RawPhysicalPart> list, {
      required int lane,
      required String roleTitle,
      required String shortLabel,
      required String hint,
      required double barHeightMm,
    }) {
      if (list.isEmpty) return;
      final topList = <_RawPhysicalPart>[];
      final bottomList = <_RawPhysicalPart>[];
      for (var i = 0; i < list.length; i++) {
        if (i.isEven) {
          topList.add(list[i]);
        } else {
          bottomList.add(list[i]);
        }
      }

      void emitEdge(List<_RawPhysicalPart> edgeParts, bool isTop) {
        if (edgeParts.isEmpty) return;
        final sy = isTop ? -1.0 : 1.0;
        final edgeY = isTop ? 0.0 : panelH;
        final edgeName = isTop ? 'Top' : 'Bottom';
        final usableW = math.max(80.0, panelW - 90.0);
        final slotW = usableW / edgeParts.length;
        final barW = math.min(slotW * 0.82, 84.0);

        for (var i = 0; i < edgeParts.length; i++) {
          final rp = edgeParts[i];
          final cx = (panelW - usableW) * 0.5 + slotW * (i + 0.5);
          pieces.add(BlowoutPiece(
            id: 'outer_h_${pieceSeq++}',
            title:
                '$edgeName $roleTitle${edgeParts.length > 1 ? " (${i + 1} of ${edgeParts.length})" : ""}',
            shortLabel: shortLabel,
            orientationHint: hint,
            layer: AssemblyLayer.outerFrame,
            role: rp.role,
            side: isTop ? BlowoutSide.top : BlowoutSide.bottom,
            isRearPart: rp.isRearPart,
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            targetAnchorMm: Offset(cx, edgeY),
            slotRectMm: null,
            gridCol: null,
            gridRow: null,
            stripIndex: i,
            stripCount: edgeParts.length,
            compactCenterMm: Offset(
              cx,
              edgeY + sy * (laneBaseCompactY + lane * laneStepCompact),
            ),
            explodedCenterMm: Offset(
              cx,
              edgeY + sy * (laneBaseExpY + lane * laneStepExp),
            ),
            displayWidthMm: math.max(32.0, barW),
            displayHeightMm: barHeightMm,
          ));
        }
      }

      emitEdge(topList, true);
      emitEdge(bottomList, false);
    }

    placeHorizontalRails(
      horizFrames,
      lane: 0,
      roleTitle: 'Horizontal Frame Rail',
      shortLabel: 'H-Frame',
      hint:
          'Bridges the straight horizontal edge between TL & TR (or BL & BR) corner frames.',
      barHeightMm: 24.0,
    );
    placeHorizontalRails(
      horizBorders,
      lane: 1,
      roleTitle: 'Horizontal Border Bar',
      shortLabel: 'H-Border',
      hint:
          'Straight outer horizontal trim bar along the top/bottom perimeter.',
      barHeightMm: 16.0,
    );
    placeHorizontalRails(
      horizBbs,
      lane: 2,
      roleTitle: 'Rear Horizontal Border BG',
      shortLabel: 'H-BB',
      hint:
          'Rear LED channel / standoff rail (3mm) snapped into the back top/bottom edge.',
      barHeightMm: 14.0,
    );

    // 4c. Straight Vertical Rails (Left & Right edges, split evenly!)
    void placeVerticalRails(
      List<_RawPhysicalPart> list, {
      required int lane,
      required String roleTitle,
      required String shortLabel,
      required String hint,
      required double barWidthMm,
    }) {
      if (list.isEmpty) return;
      final leftList = <_RawPhysicalPart>[];
      final rightList = <_RawPhysicalPart>[];
      for (var i = 0; i < list.length; i++) {
        if (i.isEven) {
          leftList.add(list[i]);
        } else {
          rightList.add(list[i]);
        }
      }

      void emitSide(List<_RawPhysicalPart> sideParts, bool isLeft) {
        if (sideParts.isEmpty) return;
        final sx = isLeft ? -1.0 : 1.0;
        final edgeX = isLeft ? 0.0 : panelW;
        final sideName = isLeft ? 'Left' : 'Right';
        final usableH = math.max(80.0, panelH - 90.0);
        final slotH = usableH / sideParts.length;
        final barH = math.min(slotH * 0.82, 84.0);

        for (var i = 0; i < sideParts.length; i++) {
          final rp = sideParts[i];
          final cy = (panelH - usableH) * 0.5 + slotH * (i + 0.5);
          pieces.add(BlowoutPiece(
            id: 'outer_v_${pieceSeq++}',
            title:
                '$sideName $roleTitle${sideParts.length > 1 ? " (${i + 1} of ${sideParts.length})" : ""}',
            shortLabel: shortLabel,
            orientationHint: hint,
            layer: AssemblyLayer.outerFrame,
            role: rp.role,
            side: isLeft ? BlowoutSide.left : BlowoutSide.right,
            isRearPart: rp.isRearPart,
            plateId: rp.plateId,
            plateName: rp.plateName,
            itemIndex: rp.itemIndex,
            componentIndex: rp.componentIndex,
            sourcePlateId: rp.sourcePlateId,
            meshKey: rp.meshKey,
            targetAnchorMm: Offset(edgeX, cy),
            slotRectMm: null,
            gridCol: null,
            gridRow: null,
            stripIndex: i,
            stripCount: sideParts.length,
            compactCenterMm: Offset(
              edgeX + sx * (laneBaseCompactX + lane * laneStepCompact),
              cy,
            ),
            explodedCenterMm: Offset(
              edgeX + sx * (laneBaseExpX + lane * laneStepExp),
              cy,
            ),
            displayWidthMm: barWidthMm,
            displayHeightMm: math.max(32.0, barH),
          ));
        }
      }

      emitSide(leftList, true);
      emitSide(rightList, false);
    }

    placeVerticalRails(
      vertFrames,
      lane: 0,
      roleTitle: 'Vertical Frame Rail',
      shortLabel: 'V-Frame',
      hint:
          'Vertical outer lattice frame section along the left/right panel perimeter.',
      barWidthMm: 26.0,
    );
    placeVerticalRails(
      vertBorders,
      lane: 1,
      roleTitle: 'Vertical Border Bar',
      shortLabel: 'V-Border',
      hint: 'Straight outer vertical trim bar along the left/right perimeter.',
      barWidthMm: 16.0,
    );
    placeVerticalRails(
      vertBbs,
      lane: 2,
      roleTitle: 'Rear Vertical Border BG',
      shortLabel: 'V-BB',
      hint:
          'Rear LED channel / standoff rail (3mm) snapped into the back left/right edge.',
      barWidthMm: 14.0,
    );

    // 4d. Rear Wall Hangers & Wall Mounting Accessories (above top corners)
    for (final entry in hangers.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR (${calc.wallHangerVariant})';
      final anchor = Offset(isLeft ? 28.0 : panelW - 28.0, 0.0);
      for (var i = 0; i < entry.value.length; i++) {
        final rp = entry.value[i];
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
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          targetAnchorMm: anchor,
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: entry.value.length,
          compactCenterMm: Offset(
            anchor.dx + (isLeft ? -14.0 : 14.0),
            -(laneBaseCompactY + 3.0 * laneStepCompact),
          ),
          explodedCenterMm: Offset(
            anchor.dx + (isLeft ? -22.0 : 22.0),
            -(laneBaseExpY + 3.0 * laneStepExp),
          ),
          displayWidthMm: 52.0,
          displayHeightMm: 30.0,
        ));
      }
    }

    for (final entry in mountingAccessories.entries) {
      final side = entry.key;
      final isLeft = side == BlowoutSide.topLeft;
      final code = isLeft ? 'TL' : 'TR';
      final anchor = Offset(isLeft ? 28.0 : panelW - 28.0, 0.0);
      for (var i = 0; i < entry.value.length; i++) {
        final rp = entry.value[i];
        final isCleat = rp.role == BlowoutPartRole.wallCleat;
        final dxShift = isLeft
            ? -86.0 - i * 54.0
            : 86.0 + i * 54.0;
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
          plateId: rp.plateId,
          plateName: rp.plateName,
          itemIndex: rp.itemIndex,
          componentIndex: rp.componentIndex,
          sourcePlateId: rp.sourcePlateId,
          meshKey: rp.meshKey,
          targetAnchorMm: anchor,
          slotRectMm: null,
          gridCol: null,
          gridRow: null,
          stripIndex: i,
          stripCount: entry.value.length,
          compactCenterMm: Offset(
            anchor.dx + dxShift * 0.85,
            -(laneBaseCompactY + 3.0 * laneStepCompact),
          ),
          explodedCenterMm: Offset(
            anchor.dx + dxShift,
            -(laneBaseExpY + 3.0 * laneStepExp),
          ),
          displayWidthMm: 44.0,
          displayHeightMm: 26.0,
        ));
      }
    }

    return AssemblyBlowoutPlan(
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

    // Dedicated Seam Cover plates (14, 15, 16) OR any 6mm piece inside bundles!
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

    // Dedicated Border Background plates (17, 18) OR any 3mm standoff rail!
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
    // Narrow straight supplemental bars have minSpan <= 12mm;
    // L-shaped Corner Border vs triangular lattice Corner Frame are refined
    // in _refineCornerRoles by relative triangle count / bbox span.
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
    // Group 12mm corner candidates by official source plate (3, 5, 8, 10)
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
      // Find max triangle count on this corner plate; the lattice corner frame
      // has ~2.5-3.5x more triangles than the smooth L-shaped corner border.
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
