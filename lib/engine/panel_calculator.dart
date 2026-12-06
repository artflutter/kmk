import 'dart:math' as math;
import 'dart:ui';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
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

class InsertGroupSummary {
  final String patternId;
  final String patternName;
  final String makerWorldLabel;
  final bool needsGlueWarning;
  final Color color;
  final String colorHex;
  final int fullCount;
  final int leftHalfCount;
  final int rightHalfCount;

  const InsertGroupSummary({
    required this.patternId,
    required this.patternName,
    required this.makerWorldLabel,
    required this.needsGlueWarning,
    required this.color,
    required this.colorHex,
    required this.fullCount,
    required this.leftHalfCount,
    required this.rightHalfCount,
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
  final Map<String, ({Color color, int fullCount, int halfCount})> bgColorCounts;
  final List<FilamentEstimate> filamentEstimates;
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
    final bed = config.effectiveBedSizeMm;
    final pitch = config.pitchMm;
    final colStep = pitch * math.sqrt(3) / 2.0;

    // Matches Paper View's subpanel tiling sizes:
    // 180mm bed @ 50mm pitch -> 3x3
    // 250mm bed @ 50mm pitch -> 4x4
    // 320mm bed @ 50mm pitch -> 6x5
    final maxSubCols = ((bed - 40.0) / colStep).floor().clamp(1, 12);
    final maxSubRows =
        (((bed - config.gridThicknessMm - 2.0) / pitch) - 0.5).floor().clamp(1, 12);

    final w = config.widthTriangles;
    final h = config.heightTriangles;

    final nCols = (w / maxSubCols).ceil().clamp(1, 99);
    final nRows = (h / maxSubRows).ceil().clamp(1, 99);

    final lastColW = w - (nCols - 1) * maxSubCols;
    final lastRowH = h - (nRows - 1) * maxSubRows;

    // Build exact subpanel slot map
    final slots = <SubpanelSlot>[];
    for (var r = 0; r < nRows; r++) {
      final isTop = r == 0;
      final isBottom = r == nRows - 1;
      final startRow = r * maxSubRows;
      final rowH = isBottom ? lastRowH : maxSubRows;

      for (var c = 0; c < nCols; c++) {
        final isRight = c == nCols - 1;
        final startCol = c * maxSubCols;
        final colW = isRight ? lastColW : maxSubCols;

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

    // Count subpanels by type
    int countType(SubpanelType t) => slots.where((s) => s.type == t).length;
    final qML = countType(SubpanelType.ml);
    final qTL = countType(SubpanelType.tl);
    final qBL = countType(SubpanelType.bl);
    final qTR = countType(SubpanelType.tr);
    final qMR = countType(SubpanelType.mr);
    final qBR = countType(SubpanelType.br);

    final qHorizMid = math.max<int>(0, nCols - 2);
    final qVertMid = math.max<int>(0, nRows - 2);
    final qHorizSeams =
        math.max<int>(0, nRows - 1) * math.max<int>(0, nCols - 1);
    final qVertSeams =
        math.max<int>(0, nRows - 1) * math.max<int>(0, nCols - 2);

    final wallHangerVariant = config.isEvenWidth ? 'Even Width' : 'Odd Width';

    final framePlates = <FramePlateRequirement>[
      if (qML > 0)
        FramePlateRequirement(
          plateId: 'frame_ml',
          title: 'ML Subpanels ($maxSubCols×$maxSubRows)',
          category: 'Subpanels',
          formulaText: 'Q = (N_rows - 2) × (N_cols - 1) = $qML',
          quantity: qML,
          printProfileNote: subpanelSettingsNote,
        ),
      if (qTL > 0)
        FramePlateRequirement(
          plateId: 'frame_tl',
          title: 'TL Subpanels ($maxSubCols×$maxSubRows)',
          category: 'Subpanels',
          formulaText: 'Q = N_cols - 1 = $qTL',
          quantity: qTL,
          printProfileNote: subpanelSettingsNote,
        ),
      if (qTR > 0)
        FramePlateRequirement(
          plateId: 'frame_tr',
          title: 'TR Subpanel ($lastColW×${nRows == 1 ? lastRowH : maxSubRows})',
          category: 'Subpanels',
          formulaText: 'Print Once (Q = 1)',
          quantity: qTR,
          selectionNote: 'MakerWorld Selection: TR column $lastColW',
          printProfileNote: subpanelSettingsNote,
        ),
      if (qMR > 0)
        FramePlateRequirement(
          plateId: 'frame_mr',
          title: 'MR Subpanels ($lastColW×$maxSubRows)',
          category: 'Subpanels',
          formulaText: 'Q = N_rows - 2 = $qMR',
          quantity: qMR,
          selectionNote: 'MakerWorld Selection: MR column $lastColW',
          printProfileNote: subpanelSettingsNote,
        ),
      if (qBL > 0)
        FramePlateRequirement(
          plateId: 'frame_bl',
          title: 'BL Subpanels ($maxSubCols×$lastRowH)',
          category: 'Subpanels',
          formulaText: 'Q = N_cols - 1 = $qBL',
          quantity: qBL,
          selectionNote: 'MakerWorld Selection: BL row $lastRowH',
          printProfileNote: subpanelSettingsNote,
        ),
      if (qBR > 0)
        FramePlateRequirement(
          plateId: 'frame_br',
          title: 'BR Subpanel ($lastColW×$lastRowH)',
          category: 'Subpanels',
          formulaText: 'Print Once (Q = 1)',
          quantity: qBR,
          selectionNote:
              'MakerWorld Selection: BR grid col $lastColW, row $lastRowH',
          printProfileNote: subpanelSettingsNote,
        ),
      // Corner Borders + Outer Frames
      const FramePlateRequirement(
        plateId: 'border_corners',
        title: 'Corner Borders & Outer Frames (TL, TR, BL, BR)',
        category: 'Border & Outer Frame',
        formulaText: 'Print Once (4 corners)',
        quantity: 4,
        printProfileNote: borderSettingsNote,
      ),
      if (qHorizMid > 0)
        FramePlateRequirement(
          plateId: 'border_horiz_mid',
          title: 'Horizontal Middle Frame, Border & Seam Sets',
          category: 'Border & Outer Frame',
          formulaText: 'Top ($qHorizMid) + Bottom ($qHorizMid) = ${qHorizMid * 2}',
          quantity: qHorizMid * 2,
          printProfileNote: borderSettingsNote,
        ),
      if (qVertMid > 0)
        FramePlateRequirement(
          plateId: 'border_vert_mid',
          title: 'Vertical Middle Outer Frame & Border Rails',
          category: 'Border & Outer Frame',
          formulaText: 'Left ($qVertMid) + Right ($qVertMid) = ${qVertMid * 2}',
          quantity: qVertMid * 2,
          printProfileNote: borderSettingsNote,
        ),
      if (qHorizSeams + qVertSeams > 0)
        FramePlateRequirement(
          plateId: 'seams_internal',
          title: 'Internal Joint Seams (Horizontal & Vertical)',
          category: 'Seams',
          formulaText:
              'Horiz: $qHorizSeams + Vert: $qVertSeams + Edge: ${math.max(0, nRows - 1)}',
          quantity: qHorizSeams + qVertSeams + math.max<int>(0, nRows - 1),
          printProfileNote: subpanelSettingsNote,
        ),
      FramePlateRequirement(
        plateId: 'border_bg',
        title: 'Border Background Rails (LED Standoff Frame)',
        category: 'Border Background',
        formulaText:
            'Corners (4) + Horiz (${qHorizMid * 2}) + Vert (${qVertMid * 2})',
        quantity: 4 + qHorizMid * 2 + qVertMid * 2,
        printProfileNote: borderSettingsNote,
      ),
      FramePlateRequirement(
        plateId: 'wall_hangers',
        title: 'Wall Hangers & Templates (TL + $wallHangerVariant TR)',
        category: 'Hangers',
        formulaText: 'Print Once — $wallHangerVariant TR auto-selected (W=$w)',
        quantity: 2,
        selectionNote:
            'Auto-unsuppressed "$wallHangerVariant - TR Wall Hanger" because width $w is ${config.isEvenWidth ? "even" : "odd"}.',
        printProfileNote: hangerSettingsNote,
      ),
    ];

    // Tally BG triangles & Pattern Inserts from the actual grid!
    final grid = KumikoGrid.fromConfig(config);
    final bgMap = <String, ({Color color, int fullCount, int halfCount})>{};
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
      switch (cell.halfKind) {
        case CellHalfKind.full:
          bucket.full++;
        case CellHalfKind.leftHalf:
          bucket.leftHalf++;
        case CellHalfKind.rightHalf:
          bucket.rightHalf++;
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
            leftHalfCount: b.leftHalf,
            rightHalfCount: b.rightHalf,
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

    // Background triangles: ~1.0g per full 50mm triangle @ 0.8mm thickness
    final bgScale = (config.pitchMm / 50.0) * (config.pitchMm / 50.0) *
        (config.bgInsertThicknessMm / 0.8);
    for (final entry in bgMap.entries) {
      final g = (entry.value.fullCount * 1.0 + entry.value.halfCount * 0.5) *
          bgScale;
      addFilament(
        entry.value.color,
        g,
        'BG Triangles (${entry.value.fullCount} full, ${entry.value.halfCount} half)',
      );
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
      lastColWidth: lastColW,
      lastRowHeight: lastRowH,
      subpanels: slots,
      hasUnsupportedBrCorner: (lastColW == 1 && nCols > 1) ||
          (lastRowH == 1 && nRows > 1),
      needsSuperGlueForSize: config.totalWidthMm > 914.0, // > 3 ft
      needsLongLedStrip: config.perimeterMeters > 5.0,
      wallHangerVariant: wallHangerVariant,
      framePlates: framePlates,
      insertGroups: insertGroups,
      bgColorCounts: bgMap,
      filamentEstimates: filamentEstimates,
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
  int leftHalf = 0;
  int rightHalf = 0;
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
