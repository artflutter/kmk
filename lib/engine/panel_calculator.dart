import 'dart:math' as math;
import 'dart:ui';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../data/makerworld_templates.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';

enum SubpanelType { tl, ml, bl, tr, mr, br }

extension SubpanelTypeInfo on SubpanelType {
  String get code => name.toUpperCase();
  String get label => switch (this) {
        SubpanelType.tl => 'Top-Left / Top Subpanel',
        SubpanelType.ml => 'Middle-Left / Center Subpanel',
        SubpanelType.bl => 'Bottom-Left / Bottom Subpanel',
        SubpanelType.tr => 'Top-Right Subpanel',
        SubpanelType.mr => 'Middle-Right Subpanel',
        SubpanelType.br => 'Bottom-Right Subpanel',
      };
  String get dovetailHint => switch (this) {
        SubpanelType.tl || SubpanelType.tr => 'Large dovetails point UP ↑',
        SubpanelType.bl || SubpanelType.br => 'Large dovetails point DOWN ↓',
        SubpanelType.ml || SubpanelType.mr => 'Interlocks between top & bottom rows',
      };
  Color get previewColor => switch (this) {
        SubpanelType.tl => const Color(0xFFD97736),
        SubpanelType.ml => const Color(0xFF2A9D8F),
        SubpanelType.bl => const Color(0xFF3A7CA5),
        SubpanelType.tr => const Color(0xFFC84B31),
        SubpanelType.mr => const Color(0xFFB58900),
        SubpanelType.br => const Color(0xFF6A994E),
      };
}

class SubpanelSlot {
  final int colIdx; // 0 .. nCols - 1
  final int rowIdx; // 0 .. nRows - 1
  final SubpanelType type;
  final int startTriCol; // 0 .. W - 1
  final int triCols; // width in triangle columns
  final int startTriRow; // 0 .. H - 1
  final int triRows; // height in triangle rows

  const SubpanelSlot({
    required this.colIdx,
    required this.rowIdx,
    required this.type,
    required this.startTriCol,
    required this.triCols,
    required this.startTriRow,
    required this.triRows,
  });

  String get id => '${type.code}_r${rowIdx}_c$colIdx';
}

class FramePlateRequirement {
  final String plateId;
  final String title;
  final String category; // Subpanels, Outer Frame, Border, Seams, Border BG, Hangers
  final String formulaText;
  final int quantity;
  final String selectionNote;
  final String printProfileNote;

  const FramePlateRequirement({
    required this.plateId,
    required this.title,
    required this.category,
    required this.formulaText,
    required this.quantity,
    this.selectionNote = '',
    required this.printProfileNote,
  });
}

/// Exact geometric variant of a half-cut pattern insert cell so 3D export
/// slices along the exact rotated/mirrored 30-60-90 altitude matching the
/// 2D designer canvas.
class InsertHalfVariant {
  final CellHalfKind halfKind;
  final int rotationSteps;
  final bool mirrored;

  const InsertHalfVariant({
    required this.halfKind,
    required this.rotationSteps,
    this.mirrored = false,
  });

  @override
  bool operator ==(Object other) =>
      other is InsertHalfVariant &&
      other.halfKind == halfKind &&
      other.rotationSteps == rotationSteps &&
      other.mirrored == mirrored;

  @override
  int get hashCode => Object.hash(halfKind, rotationSteps, mirrored);
}

class InsertGroupSummary {
  final String patternId;
  final String patternName;
  final String makerWorldLabel;
  final bool needsGlueWarning;
  final Color color;
  final String colorHex;
  final int fullCount;
  final int mirroredFullCount;
  final int leftHalfCount;
  final int rightHalfCount;
  final Map<InsertHalfVariant, int> halfVariants;

  const InsertGroupSummary({
    required this.patternId,
    required this.patternName,
    required this.makerWorldLabel,
    required this.needsGlueWarning,
    required this.color,
    required this.colorHex,
    required this.fullCount,
    this.mirroredFullCount = 0,
    required this.leftHalfCount,
    required this.rightHalfCount,
    this.halfVariants = const {},
  });

  int get totalCount => fullCount + leftHalfCount + rightHalfCount;
  int get halfCount => leftHalfCount + rightHalfCount;
}

class FilamentEstimate {
  final Color color;
  final String colorHex;
  final String name;
  final double grams;
  final List<String> usedFor;

  const FilamentEstimate({
    required this.color,
    required this.colorHex,
    required this.name,
    required this.grams,
    required this.usedFor,
  });

  int get spoolsNeeded => (grams / 950.0).ceil().clamp(1, 99);
}

/// Complete automatic calculation matching all formulas from the Kumiko guide.
class PanelCalculationResult {
  final PanelConfig config;
  final int maxSubpanelCols;
  final int maxSubpanelRows;
  final int nCols;
  final int nRows;
  final int lastColWidth;
  final int lastRowHeight;
  final List<SubpanelSlot> subpanels;
  final bool hasUnsupportedBrCorner;
  final bool needsSuperGlueForSize;
  final bool needsLongLedStrip;
  final String wallHangerVariant; // 'Even Width' or 'Odd Width'
  final List<FramePlateRequirement> framePlates;
  final List<InsertGroupSummary> insertGroups;
  final Map<
      String,
      ({
        Color color,
        int fullCount,
        int halfCount,
        int leftHalfCount,
        int rightHalfCount,
      })> bgColorCounts;
  final List<FilamentEstimate> filamentEstimates;
  final MakerWorldPanelPlan makerWorldPlan;
  final int totalDesignedInserts;
  final int totalEmptyCells;
  final double totalEstimatedGrams;

  const PanelCalculationResult({
    required this.config,
    required this.maxSubpanelCols,
    required this.maxSubpanelRows,
    required this.nCols,
    required this.nRows,
    required this.lastColWidth,
    required this.lastRowHeight,
    required this.subpanels,
    required this.hasUnsupportedBrCorner,
    required this.needsSuperGlueForSize,
    required this.needsLongLedStrip,
    required this.wallHangerVariant,
    required this.framePlates,
    required this.insertGroups,
    required this.bgColorCounts,
    required this.filamentEstimates,
    required this.makerWorldPlan,
    required this.totalDesignedInserts,
    required this.totalEmptyCells,
    required this.totalEstimatedGrams,
  });

  double get designCompletionRatio => config.totalCellCount == 0
      ? 0.0
      : totalDesignedInserts / config.totalCellCount;
}

class PanelCalculator {
  static const String subpanelSettingsNote =
      '0.20mm layer, 1 wall, 30% Lightning infill, Arachne walls, >=5 top / >=3 bottom layers';
  static const String borderSettingsNote =
      '0.20mm layer, 1 wall, 10% Gyroid infill, Arachne walls, >=5 top / >=3 bottom layers';
  static const String hangerSettingsNote =
      '0.20mm layer, 5 walls, 15% Gyroid infill, Arachne walls';
  static const String bgInsertSettingsNote =
      '0.10mm layer & initial layer, 1 wall, 30% Lightning, Arachne walls';
  static const String patternInsertSettingsNote =
      '0.20mm layer & initial layer, 1 wall, 30% Lightning, Arachne walls';

  static PanelCalculationResult calculate(
    PanelConfig config,
    Map<String, TriangleCellDesign> cells,
  ) {
    final profile = MakerWorldProfileSpec.forConfig(config);
    final w = config.widthTriangles;
    final h = config.heightTriangles;
    final mwPlan = profile.planFor(w, h);

    final maxSubCols = profile.subpanelCols;
    final maxSubRows = profile.subpanelRows;
    final nCols = mwPlan.nCols;
    final nRows = mwPlan.nRows;
    final colIdx = mwPlan.colIdx;
    final rowIdx = mwPlan.rowIdx;

    // Build exact modular subpanel slot map matching Paper View's official grid:
    // Left (nCols - 1) columns have stride A; rightmost TR/MR/BR column has
    // net width (W - (nCols - 1) * A) = colIdx + 1 (including 1-col zigzag interlock).
    final slots = <SubpanelSlot>[];
    for (var r = 0; r < nRows; r++) {
      final isTop = r == 0;
      final isBottom = r == nRows - 1;
      final startRow = r * maxSubRows;
      final rowH = isBottom ? math.max(1, h - startRow) : maxSubRows;

      for (var c = 0; c < nCols; c++) {
        final isRight = c == nCols - 1;
        final startCol = c * maxSubCols;
        final colW = isRight ? math.max(1, w - startCol) : maxSubCols;

        SubpanelType type;
        if (isTop && isRight) {
          type = SubpanelType.tr;
        } else if (isTop) {
          type = SubpanelType.tl;
        } else if (isBottom && isRight) {
          type = SubpanelType.br;
        } else if (isBottom) {
          type = SubpanelType.bl;
        } else if (isRight) {
          type = SubpanelType.mr;
        } else {
          type = SubpanelType.ml;
        }

        slots.add(SubpanelSlot(
          colIdx: c,
          rowIdx: r,
          type: type,
          startTriCol: startCol,
          triCols: colW,
          startTriRow: startRow,
          triRows: rowH,
        ));
      }
    }

    final wallHangerVariant = config.isEvenWidth ? 'Even Width' : 'Odd Width';
    final pq = mwPlan.plateQuantities;

    // Exact 21-plate official MakerWorld #1614814 bill of materials
    final framePlates = <FramePlateRequirement>[];
    if (mwPlan.isSupportedByProfile) {
      void addPlate(
        int pid,
        String category,
        String formula,
        String profileNote, {
        String selectionNote = '',
      }) {
        final q = pq[pid] ?? 0;
        if (q <= 0) return;
        framePlates.add(FramePlateRequirement(
          plateId: 'mw_plate_$pid',
          title: 'Plate $pid — ${MakerWorldProfileSpec.officialPlateTitles[pid]}',
          category: category,
          formulaText: '$formula = $q',
          quantity: q,
          selectionNote: selectionNote,
          printProfileNote: profileNote,
        ));
      }

      addPlate(1, 'Subpanels', 'Q = (N_rows - 2) × (N_cols - 1)', subpanelSettingsNote);
      addPlate(2, 'Subpanels', 'Q = N_cols - 1', subpanelSettingsNote);
      addPlate(3, 'Border & Outer Frame', 'Print Once', borderSettingsNote);
      addPlate(
        4,
        'Subpanels',
        'Print Once',
        subpanelSettingsNote,
        selectionNote: 'Official TR Col $colIdx (${mwPlan.selectedTrSubpanelIds.length} parts)',
      );
      addPlate(
        5,
        'Border & Outer Frame',
        'Print Once',
        borderSettingsNote,
        selectionNote: 'Official TR Col $colIdx (${mwPlan.selectedTrBorderIds.length} parts)',
      );
      addPlate(
        6,
        'Subpanels',
        'Q = N_rows - 2',
        subpanelSettingsNote,
        selectionNote: 'Official MR Col $colIdx (${mwPlan.selectedMrBundleIds.length} parts)',
      );
      addPlate(
        7,
        'Subpanels',
        'Print Once',
        subpanelSettingsNote,
        selectionNote:
            'Official BR Col $colIdx × Row $rowIdx (${mwPlan.selectedBrSubpanelIds.length} parts)',
      );
      addPlate(
        8,
        'Border & Outer Frame',
        'Print Once',
        borderSettingsNote,
        selectionNote:
            'Official BR Col $colIdx × Row $rowIdx (${mwPlan.selectedBrBorderIds.length} parts)',
      );
      addPlate(
        9,
        'Subpanels',
        'Q = N_cols - 1',
        subpanelSettingsNote,
        selectionNote: 'Official BL Row $rowIdx (${mwPlan.selectedBlSubpanelIds.length} parts)',
      );
      addPlate(
        10,
        'Border & Outer Frame',
        'Print Once',
        borderSettingsNote,
        selectionNote: 'Official BL Row $rowIdx (${mwPlan.selectedBlBorderIds.length} parts)',
      );
      addPlate(
        11,
        'Border & Outer Frame',
        'Full-length Horiz Frame+Border+Seam pairs',
        borderSettingsNote,
      );
      addPlate(12, 'Border & Outer Frame', 'Full-length Vert Outer Frame', borderSettingsNote);
      addPlate(13, 'Border & Outer Frame', 'Full-length Vert Border', borderSettingsNote);
      addPlate(14, 'Seams', 'Q = (N_rows - 1) × (N_cols - 1)', subpanelSettingsNote);
      addPlate(15, 'Seams', 'Q = (N_rows - 1) × (N_cols - 2)', subpanelSettingsNote);
      addPlate(16, 'Seams', 'Q = N_rows - 2', subpanelSettingsNote);
      addPlate(17, 'Border Background', 'Q = N_cols - 2 (Top+Bottom pair)', borderSettingsNote);
      addPlate(18, 'Border Background', 'Q = N_rows - 2 (ML vertical)', borderSettingsNote);
      addPlate(19, 'Hangers', 'Print Once (TL Hanger + Cleat + Template)', hangerSettingsNote);
      addPlate(
        20,
        'Hangers',
        'Auto-unsuppressed (Even W=$w)',
        hangerSettingsNote,
        selectionNote: 'Even Width TR Wall Hanger set printable="1"',
      );
      addPlate(
        21,
        'Hangers',
        'Auto-unsuppressed (Odd W=$w)',
        hangerSettingsNote,
        selectionNote: 'Odd Width TR Wall Hanger set printable="1"',
      );
    }

    // Tally BG triangles & Pattern Inserts from the actual grid!
    final grid = KumikoGrid.fromConfig(config);
    final bgMap = <
        String,
        ({
          Color color,
          int fullCount,
          int halfCount,
          int leftHalfCount,
          int rightHalfCount,
        })>{};
    final insertBuckets = <String, _InsertBucket>{};
    var designedCount = 0;
    var emptyCount = 0;

    for (final cell in grid.cells) {
      final design = cells[cell.key];
      final bgCol = design?.bgColor ?? config.defaultBgColor;
      final bgHex = colorToHex(bgCol);
      final prevBg = bgMap[bgHex];
      bgMap[bgHex] = (
        color: bgCol,
        fullCount: (prevBg?.fullCount ?? 0) + (cell.isHalf ? 0 : 1),
        halfCount: (prevBg?.halfCount ?? 0) + (cell.isHalf ? 1 : 0),
        leftHalfCount: (prevBg?.leftHalfCount ?? 0) +
            (cell.halfKind == CellHalfKind.leftHalf ? 1 : 0),
        rightHalfCount: (prevBg?.rightHalfCount ?? 0) +
            (cell.halfKind == CellHalfKind.rightHalf ? 1 : 0),
      );

      if (design == null || design.isEmpty) {
        emptyCount++;
        continue;
      }
      final pat = kKumikoPatternById[design.patternId];
      if (pat == null || pat.isEmpty) {
        emptyCount++;
        continue;
      }

      designedCount++;
      final colHex = colorToHex(design.color);
      final key = '${pat.id}|$colHex';
      final bucket = insertBuckets.putIfAbsent(
        key,
        () => _InsertBucket(pat: pat, color: design.color, colorHex: colHex),
      );
      final normRot = ((design.rotationSteps % 3) + 3) % 3;
      switch (cell.halfKind) {
        case CellHalfKind.full:
          bucket.full++;
          if (design.mirrored) bucket.mirroredFull++;
        case CellHalfKind.leftHalf:
          bucket.leftHalf++;
          final v = InsertHalfVariant(
            halfKind: CellHalfKind.leftHalf,
            rotationSteps: normRot,
            mirrored: design.mirrored,
          );
          bucket.halfVariants[v] = (bucket.halfVariants[v] ?? 0) + 1;
        case CellHalfKind.rightHalf:
          bucket.rightHalf++;
          final v = InsertHalfVariant(
            halfKind: CellHalfKind.rightHalf,
            rotationSteps: normRot,
            mirrored: design.mirrored,
          );
          bucket.halfVariants[v] = (bucket.halfVariants[v] ?? 0) + 1;
      }
    }

    final insertGroups = insertBuckets.values
        .map(
          (b) => InsertGroupSummary(
            patternId: b.pat.id,
            patternName: b.pat.name,
            makerWorldLabel: b.pat.makerWorldLabel,
            needsGlueWarning: b.pat.needsGlueWarning,
            color: b.color,
            colorHex: b.colorHex,
            fullCount: b.full,
            mirroredFullCount: b.mirroredFull,
            leftHalfCount: b.leftHalf,
            rightHalfCount: b.rightHalf,
            halfVariants: Map.unmodifiable(b.halfVariants),
          ),
        )
        .toList()
      ..sort((a, b) => b.totalCount.compareTo(a.totalCount));

    // Estimate filament grams per color
    final filamentMap = <String, _FilamentAccum>{};
    void addFilament(Color c, double grams, String label) {
      final hex = colorToHex(c);
      final acc = filamentMap.putIfAbsent(hex, () => _FilamentAccum(c, hex));
      acc.grams += grams;
      acc.uses.add(label);
    }

    // Scale factor relative to standard 50mm pitch, 12mm depth
    final scaleFactor =
        (config.pitchMm / 50.0) * (config.frameDepthMm / 12.0);
    // ~2.8g per triangle cell for modular subpanel + seams
    final frameGrams = config.fullTriangleCount * 2.6 * scaleFactor;
    addFilament(config.frameColor, frameGrams, 'Frame Subpanels & Seams');

    // Outer border + border background + hangers (~0.09 g per mm of perimeter)
    final borderGrams =
        2.0 * (config.totalWidthMm + config.totalHeightMm) * 0.11 *
        ((config.frameDepthMm + config.backgroundDepthMm) / 24.0);
    addFilament(config.borderColor, borderGrams, 'Outer Borders & Hangers');

    for (final entry in bgMap.entries) {
      if (config.integratesBackgroundColor(entry.value.color)) {
        // Added solid volume: membrane plus raised seat. The original ridge
        // material is already included in the frame estimate.
        final fullMm3 = 765.019 * 0.4 + 104.202 * config.bgInsertThicknessMm;
        final halfMm3 = 353.943 * 0.4 + 80.668 * config.bgInsertThicknessMm;
        addFilament(
          entry.value.color,
          (entry.value.fullCount * fullMm3 +
                  entry.value.halfCount * halfMm3) * 0.00124,
          'Integrated Backgrounds',
        );
      } else {
        // Background triangles: ~1.0g per full 50mm triangle @ 0.8mm thickness.
        final bgScale = (config.pitchMm / 50.0) * (config.pitchMm / 50.0) *
            (config.bgInsertThicknessMm / 0.8);
        final g = (entry.value.fullCount * 1.0 + entry.value.halfCount * 0.5) *
            bgScale;
        addFilament(
          entry.value.color,
          g,
          'BG Triangles (${entry.value.fullCount} full, ${entry.value.halfCount} half)',
        );
      }
    }

    // Pattern inserts: ~1.8g per full 50mm insert @ 12mm depth
    for (final grp in insertGroups) {
      final g = (grp.fullCount * 1.8 + grp.halfCount * 0.9) * scaleFactor;
      addFilament(
        grp.color,
        g,
        '${grp.makerWorldLabel} ${grp.patternName} (${grp.totalCount})',
      );
    }

    final filamentEstimates = filamentMap.values
        .map(
          (a) => FilamentEstimate(
            color: a.color,
            colorHex: a.hex,
            name: nearestFilamentName(a.color),
            grams: a.grams,
            usedFor: a.uses.toList(),
          ),
        )
        .toList()
      ..sort((a, b) => b.grams.compareTo(a.grams));

    final totalGrams =
        filamentEstimates.fold<double>(0.0, (sum, e) => sum + e.grams);

    return PanelCalculationResult(
      config: config,
      maxSubpanelCols: maxSubCols,
      maxSubpanelRows: maxSubRows,
      nCols: nCols,
      nRows: nRows,
      lastColWidth: colIdx,
      lastRowHeight: rowIdx,
      subpanels: slots,
      hasUnsupportedBrCorner: (colIdx == 1 && nCols > 1) ||
          (rowIdx == 1 && nRows > 1),
      needsSuperGlueForSize: config.totalWidthMm > 914.0, // > 3 ft
      needsLongLedStrip: config.perimeterMeters > 5.0,
      wallHangerVariant: wallHangerVariant,
      framePlates: framePlates,
      insertGroups: insertGroups,
      bgColorCounts: bgMap,
      filamentEstimates: filamentEstimates,
      makerWorldPlan: mwPlan,
      totalDesignedInserts: designedCount,
      totalEmptyCells: emptyCount,
      totalEstimatedGrams: totalGrams,
    );
  }
}

class _InsertBucket {
  final KumikoPatternDef pat;
  final Color color;
  final String colorHex;
  int full = 0;
  int mirroredFull = 0;
  int leftHalf = 0;
  int rightHalf = 0;
  final Map<InsertHalfVariant, int> halfVariants = {};
  _InsertBucket({
    required this.pat,
    required this.color,
    required this.colorHex,
  });
}

class _FilamentAccum {
  final Color color;
  final String hex;
  double grams = 0.0;
  final Set<String> uses = {};
  _FilamentAccum(this.color, this.hex);
}
