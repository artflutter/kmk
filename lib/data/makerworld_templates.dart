import '../models/kumiko_project.dart';

/// Verified exact object-ID catalog for Paper View's official MakerWorld #1614814
/// Bambu Studio `.3mf` templates (`180by180_v1.3mf`, `250by250_v1.3mf`, `Inserts.3mf`).
///
/// Every single object ID, plate mapping, and perimeter coverage length was
/// extracted and mathematically verified directly from the official `.3mf` archives.
class MakerWorldProfileSpec {
  final String id;
  final String label;
  final String assetPath;

  /// Physical bed size from the template's `Metadata/project_settings.config`
  /// `printable_area` (180.0 for A1 Mini, 256.0 for P1P/P1S/X1C/A1).
  final double physicalBedSizeMm;

  /// Horizontal subpanel stride `A` in triangle columns (2 for 180, 4 for 250).
  final int subpanelCols;

  /// Vertical subpanel stride `B` in triangle rows (3 for 180, 4 for 250).
  final int subpanelRows;

  /// Minimum supported width in triangles (`W`) so `C >= 2` and `Q11 >= 0`.
  final int minWidthTriangles;

  /// Minimum supported height in triangles (`H`) so `R >= 2`.
  final int minHeightTriangles;

  /// Horizontal border coverage of Plate 3 (`TL Border`) in triangle columns.
  final int tlHorizCols;

  /// Horizontal border coverage of `TR[colIdx]` (1..A) in triangle columns
  /// (including any extra short horizontal bars in that TR column).
  final Map<int, int> trHorizCols;

  /// Placeholder `Disc` object IDs on Plates 4..10 and Plates 20..21 to strip.
  final Set<int> discPlaceholderIds;

  /// Off-plate selection bundles keyed by `colIdx` (1..A) or `(colIdx, rowIdx)`.
  ///
  /// Plate 4: TR subpanel + vertical seams.
  final Map<int, List<int>> trSubpanel;

  /// Plate 5: TR border + outer frame + horizontal seam + border backgrounds
  /// (+ extra short horiz bars for 250 C2).
  final Map<int, List<int>> trBorder;

  /// Plate 6: MR complete bundle (subpanel + seams + vertical BB).
  final Map<int, List<int>> mrBundle;

  /// Plate 9: BL subpanel + its seams (keyed by `rowIdx` 1..B).
  final Map<int, List<int>> blSubpanel;

  /// Plate 10: BL border + outer frame + seams + BB (+ extra vertical bar on
  /// `rowIdx == B - 1` or `B`).
  final Map<int, List<int>> blBorder;

  /// Plate 7: BR subpanel (keyed by `'$colIdx,$rowIdx'`).
  final Map<String, List<int>> brSubpanel;

  /// Plate 8: BR border + outer frame + seams + BB (keyed by `'$colIdx,$rowIdx'`).
  final Map<String, List<int>> brBorder;

  /// Official 21 plate titles (1-based index 1..21).
  static const Map<int, String> officialPlateTitles = {
    1: 'ML Subpanel',
    2: 'TL Subpanel',
    3: 'TL Border & Corner Frame',
    4: 'TR Subpanel (Selection)',
    5: 'TR Border & Corner Frame (Selection)',
    6: 'MR Subpanel & Seams (Selection)',
    7: 'BR Subpanel (Selection)',
    8: 'BR Border & Corner Frame (Selection)',
    9: 'BL Subpanel (Selection)',
    10: 'BL Border & Corner Frame (Selection)',
    11: 'Horizontal Frame / Border / Seam Assembly',
    12: 'Vertical Outer Frame',
    13: 'Vertical Border',
    14: 'Vertical Zigzag Seam',
    15: 'Horizontal Zigzag Seam',
    16: 'Edge Seam',
    17: 'Horizontal Border Background',
    18: 'Vertical ML Border Background',
    19: 'TL Wall Hanger',
    20: 'Even Width — TR Wall Hanger',
    21: 'Odd Width — TR Wall Hanger',
  };

  const MakerWorldProfileSpec({
    required this.id,
    required this.label,
    required this.assetPath,
    required this.physicalBedSizeMm,
    required this.subpanelCols,
    required this.subpanelRows,
    required this.minWidthTriangles,
    required this.minHeightTriangles,
    required this.tlHorizCols,
    required this.trHorizCols,
    required this.discPlaceholderIds,
    required this.trSubpanel,
    required this.trBorder,
    required this.mrBundle,
    required this.blSubpanel,
    required this.blBorder,
    required this.brSubpanel,
    required this.brBorder,
  });

  /// All off-plate selection object IDs defined in this profile.
  Set<int> get allSelectionObjectIds => {
        for (final list in trSubpanel.values) ...list,
        for (final list in trBorder.values) ...list,
        for (final list in mrBundle.values) ...list,
        for (final list in blSubpanel.values) ...list,
        for (final list in blBorder.values) ...list,
        for (final list in brSubpanel.values) ...list,
        for (final list in brBorder.values) ...list,
      };

  static String brKey(int colIdx, int rowIdx) => '$colIdx,$rowIdx';

  /// Pick the official MakerWorld profile matching a user's printer bed setting.
  static MakerWorldProfileSpec forConfig(PanelConfig config) {
    if (config.effectiveBedSizeMm < 240.0) {
      return small180;
    }
    return medium250;
  }

  /// Compute exact modular decomposition & all 21 official plate quantities
  /// for `(widthTriangles, heightTriangles)` on this official profile.
  MakerWorldPanelPlan planFor(int widthTriangles, int heightTriangles) {
    final a = subpanelCols;
    final b = subpanelRows;

    if (widthTriangles < minWidthTriangles ||
        heightTriangles < minHeightTriangles) {
      return MakerWorldPanelPlan(
        profile: this,
        widthTriangles: widthTriangles,
        heightTriangles: heightTriangles,
        nCols: widthTriangles < 2 ? 1 : ((widthTriangles - 2) ~/ a) + 1,
        nRows: heightTriangles < 1 ? 1 : ((heightTriangles - 1) ~/ b) + 1,
        colIdx: widthTriangles < 2 ? 1 : ((widthTriangles - 2) % a) + 1,
        rowIdx: heightTriangles < 1 ? 1 : ((heightTriangles - 1) % b) + 1,
        isSupportedByProfile: false,
        unsupportedReason:
            'Paper View\'s $label modular frame requires at least '
            '$minWidthTriangles triangles wide × $minHeightTriangles triangles tall '
            '(switch to Small 180×180 for panels down to 5×4, or increase panel size).',
        plateQuantities: const {},
      );
    }

    final nCols = ((widthTriangles - 2) ~/ a) + 1;
    final colIdx = ((widthTriangles - 2) % a) + 1; // 1..A
    final nRows = ((heightTriangles - 1) ~/ b) + 1;
    final rowIdx = ((heightTriangles - 1) % b) + 1; // 1..B

    final trCov = trHorizCols[colIdx]!;
    final remHoriz = widthTriangles - tlHorizCols - trCov;
    assert(remHoriz >= 0 && remHoriz % a == 0);
    final q11 = remHoriz ~/ a;

    // Proven exact vertical counts (verified to 0.00 mm across all r=1..B, c=1..A):
    final q12 = rowIdx == b ? (2 * nRows - 3) : (2 * nRows - 4);
    final q13 = rowIdx == b
        ? (2 * nRows - 2)
        : (rowIdx == b - 1 ? (2 * nRows - 3) : (2 * nRows - 4));

    final isEvenWidth = widthTriangles % 2 == 0;

    final quantities = <int, int>{
      1: (nRows - 2) * (nCols - 1),
      2: nCols - 1,
      3: 1,
      4: 1,
      5: 1,
      6: nRows - 2,
      7: 1,
      8: 1,
      9: nCols - 1,
      10: 1,
      11: q11,
      12: q12,
      13: q13,
      14: (nRows - 1) * (nCols - 1),
      15: (nRows - 1) * (nCols - 2),
      16: nRows - 2,
      17: nCols - 2,
      18: nRows - 2,
      19: 1,
      20: isEvenWidth ? 1 : 0,
      21: isEvenWidth ? 0 : 1,
    };

    return MakerWorldPanelPlan(
      profile: this,
      widthTriangles: widthTriangles,
      heightTriangles: heightTriangles,
      nCols: nCols,
      nRows: nRows,
      colIdx: colIdx,
      rowIdx: rowIdx,
      isSupportedByProfile: true,
      plateQuantities: quantities,
    );
  }

  /// Official Small Printer Profile (`180by180_v1.3mf` — Bambu A1 Mini, 180×180 mm).
  /// Stride: 2 triangle cols × 3 triangle rows. 91 off-plate selection objects.
  static const MakerWorldProfileSpec small180 = MakerWorldProfileSpec(
    id: 'small_180',
    label: 'Small Printer (180×180 mm)',
    assetPath: 'assets/makerworld/180by180_v1.3mf',
    physicalBedSizeMm: 180.0,
    subpanelCols: 2,
    subpanelRows: 3,
    minWidthTriangles: 5,
    minHeightTriangles: 4,
    tlHorizCols: 3,
    trHorizCols: {1: 3, 2: 2},
    discPlaceholderIds: {43, 44, 45, 46, 47, 48, 49, 246, 247},
    trSubpanel: {
      1: [144, 142, 140, 70],
      2: [98, 216, 218],
    },
    trBorder: {
      1: [84, 80, 76, 228, 230],
      2: [102, 106, 92, 224, 226],
    },
    mrBundle: {
      1: [150, 148, 146, 68, 74, 232],
      2: [96, 220, 222, 90, 234],
    },
    blSubpanel: {
      1: [62, 66],
      2: [112, 116, 118, 120],
      3: [160, 164, 166, 168],
    },
    blBorder: {
      1: [58, 60, 64, 198],
      2: [108, 110, 56, 114, 196, 200],
      3: [156, 158, 54, 162, 194, 202],
    },
    brSubpanel: {
      '1,1': [86],
      '2,1': [94],
      '1,2': [154, 152],
      '2,2': [134],
      '1,3': [182, 180, 178],
      '2,3': [188],
    },
    brBorder: {
      '1,1': [82, 78, 72, 204],
      '2,1': [100, 104, 88, 206],
      '1,2': [128, 126, 124, 122, 208],
      '2,2': [136, 138, 132, 130, 210],
      '1,3': [176, 174, 170, 172, 212],
      '2,3': [190, 192, 186, 184, 214],
    },
  );

  /// Official Medium Printer Profile (`250by250_v1.3mf` — P1P/P1S/X1C/A1, 256×256 mm).
  /// Stride: 4 triangle cols × 4 triangle rows. 205 off-plate selection objects.
  static const MakerWorldProfileSpec medium250 = MakerWorldProfileSpec(
    id: 'medium_250',
    label: 'Medium Printer (256×256 mm)',
    assetPath: 'assets/makerworld/250by250_v1.3mf',
    physicalBedSizeMm: 256.0,
    subpanelCols: 4,
    subpanelRows: 4,
    minWidthTriangles: 8,
    minHeightTriangles: 5,
    tlHorizCols: 5,
    trHorizCols: {1: 5, 2: 6, 3: 3, 4: 4},
    discPlaceholderIds: {22, 23, 24, 25, 26, 59, 60, 73, 75},
    trSubpanel: {
      1: [243, 241, 245, 247, 317],
      2: [313, 419, 417],
      3: [97, 421, 347],
      4: [123, 423, 485],
    },
    trBorder: {
      1: [259, 265, 177, 413, 415],
      2: [131, 133, 363, 365, 373, 375, 473, 409, 411],
      3: [91, 101, 477, 405, 407],
      4: [303, 307, 483, 401, 403],
    },
    mrBundle: {
      1: [231, 233, 235, 237, 169, 297, 433],
      2: [311, 381, 379, 171, 429],
      3: [95, 353, 345, 195, 435],
      4: [117, 377, 383, 113, 427],
    },
    blSubpanel: {
      1: [315, 273],
      2: [279, 197, 349],
      3: [293, 199, 351],
      4: [251, 201, 319],
    },
    blBorder: {
      1: [269, 267, 271, 431],
      2: [281, 277, 207, 321, 449, 357],
      3: [83, 291, 361, 205, 323, 295, 359],
      4: [253, 249, 355, 203, 325, 255, 387],
    },
    brSubpanel: {
      '1,1': [135],
      '2,1': [167],
      '3,1': [129],
      '4,1': [159],
      '1,2': [227, 229],
      '2,2': [81],
      '3,2': [125],
      '4,2': [127],
      '1,3': [225, 221, 223],
      '2,3': [87],
      '3,3': [109],
      '4,3': [121],
      '1,4': [219, 217, 213, 215],
      '2,4': [309],
      '3,4': [93],
      '4,4': [115],
    },
    brBorder: {
      '1,1': [275, 263, 175, 385],
      '2,1': [165, 163, 173, 367],
      '3,1': [103, 99, 185, 397],
      '4,1': [161, 157, 119, 395],
      '1,2': [285, 289, 287, 179, 455, 437],
      '2,2': [77, 79, 331, 191, 283, 369],
      '3,2': [105, 107, 481, 337, 457, 439],
      '4,2': [137, 139, 343, 193, 459, 399],
      '1,3': [257, 299, 239, 209, 469, 441],
      '2,3': [301, 85, 329, 451, 187, 371],
      '3,3': [89, 111, 479, 335, 461, 443],
      '4,3': [145, 147, 341, 189, 463, 389],
      '1,4': [155, 153, 261, 211, 471, 445],
      '2,4': [151, 149, 327, 453, 181, 391],
      '3,4': [143, 141, 465, 475, 333, 447],
      '4,4': [425, 305, 467, 339, 183, 393],
    },
  );
}

class MakerWorldPanelPlan {
  final MakerWorldProfileSpec profile;
  final int widthTriangles;
  final int heightTriangles;
  final int nCols;
  final int nRows;

  /// Selection column index in the official off-plate TR/MR/BR array (`1..A`).
  final int colIdx;

  /// Selection row index in the official off-plate BL/BR array (`1..B`).
  final int rowIdx;

  final bool isSupportedByProfile;
  final String? unsupportedReason;

  /// Exact copy count `Q` for each of the 21 official MakerWorld plates (`1..21`).
  final Map<int, int> plateQuantities;

  const MakerWorldPanelPlan({
    required this.profile,
    required this.widthTriangles,
    required this.heightTriangles,
    required this.nCols,
    required this.nRows,
    required this.colIdx,
    required this.rowIdx,
    required this.isSupportedByProfile,
    this.unsupportedReason,
    required this.plateQuantities,
  });

  /// Physical width of the rightmost subpanel (`colIdx + 1` triangle columns,
  /// including the 1-column zigzag interlock).
  int get rightSubpanelWidthCols => colIdx + 1;

  /// Physical height of the bottom subpanel (`rowIdx` triangle rows).
  int get bottomSubpanelHeightRows => rowIdx;

  /// Total frame plates to print across all 21 official plate types.
  int get totalFramePlatesToPrint =>
      plateQuantities.values.fold(0, (sum, q) => sum + q);

  List<int> get selectedTrSubpanelIds => profile.trSubpanel[colIdx]!;
  List<int> get selectedTrBorderIds => profile.trBorder[colIdx]!;
  List<int> get selectedMrBundleIds => profile.mrBundle[colIdx]!;
  List<int> get selectedBlSubpanelIds => profile.blSubpanel[rowIdx]!;
  List<int> get selectedBlBorderIds => profile.blBorder[rowIdx]!;
  List<int> get selectedBrSubpanelIds =>
      profile.brSubpanel[MakerWorldProfileSpec.brKey(colIdx, rowIdx)]!;
  List<int> get selectedBrBorderIds =>
      profile.brBorder[MakerWorldProfileSpec.brKey(colIdx, rowIdx)]!;

  /// Seam covers the official `180by180_v1.3mf` selections under-supply
  /// (exact-cover + miter-junction verified for Small 5×4..10×10).
  Map<int, ({int sourcePlateId, int qty})> get seamSupplements {
    if (!isSupportedByProfile || profile.id != 'small_180') return const {};
    final out = <int, ({int sourcePlateId, int qty})>{};
    // Bottom row has nCols + 1 vertical joints; Plate 9 (Q = nCols - 1)
    // ships 2 vertical covers per copy -> one short when nCols == 2.
    if (nCols == 2 && (rowIdx == 2 || rowIdx == 3)) {
      out[rowIdx == 2 ? 118 : 164] = (sourcePlateId: 9, qty: 1);
    }
    // Narrow (colIdx == 1) right column: needs nRows - 1 row seams, MR ships
    // nRows - 2; the interior top-border segment has no top-handed stub seam.
    if (colIdx == 1 && rowIdx >= 2) {
      out[74] = (sourcePlateId: 6, qty: 1); // 88.08 × 28.46 row seam
      out[92] = (sourcePlateId: 5, qty: 1); // 89.58 × 29.73 top-handed stub seam
    }
    return out;
  }
}

/// Verified exact object-ID catalog for Paper View's official `Inserts.3mf`.
class MakerWorldInsertsSpec {
  static const String assetPath = 'assets/makerworld/Inserts.3mf';

  /// Official Full Background Triangle (`38.80 × 44.80 × 0.60 mm`).
  static const int bgTriangleObjectId = 84;

  /// Exact nominal CAD equilateral triangle centroid X coordinate (mm) in
  /// `Inserts.3mf` once each root object's `Metadata/model_settings.config`
  /// `source_offset_x/y` is restored (`50 * sqrt(3) / 12`).
  static const double cadTriangleCentroidXMm = 7.216878364870322;

  /// Official `Inserts.3mf` directional (`D1`) patterns whose symmetry axis in
  /// the restored CAD frame sits at `-60°` (pointing toward corner `E1`) instead
  /// of `180°` (corner `E2`, canonical `(125, 216.5)`). Rotating by `+240°`
  /// (`-120°`) around the triangle centroid aligns them to canonical `rot = 0`.
  static const Set<int> phase240PatternNumbers = {14, 16, 17, 18, 19, 20, 21};

  /// Official `Inserts.3mf` chiral (`C3`, 3-fold rotational, non-mirror)
  /// pattern numbers (`#32` Ryūsō). All other patterns outside
  /// [phase240PatternNumbers] have exact `D3` symmetry (`< 0.05 mm`).
  static const Set<int> chiralPatternNumbers = {32};

  /// Base phase rotation (degrees CCW in CAD XY) to align raw CAD pattern
  /// [makerWorldNumber] to the canonical `rotationSteps == 0` frame where the
  /// canonical apex `(125, 216.5)` sits at `E2` (`180°`, `-X`).
  static double basePhaseDegFor(int makerWorldNumber) =>
      phase240PatternNumbers.contains(makerWorldNumber) ? 240.0 : 0.0;

  /// Normalizes `(rotationSteps, mirrored)` to the minimal equivalent pair for
  /// [makerWorldNumber]'s verified symmetry group (`D3`, `D1`, or `C3`) so
  /// physically identical half-cut meshes share one sub-model and pack together.
  static ({int rotationSteps, bool mirrored}) canonicalizeHalfTransform(
    int makerWorldNumber, {
    required int rotationSteps,
    required bool mirrored,
  }) {
    final normRot = ((rotationSteps % 3) + 3) % 3;
    if (phase240PatternNumbers.contains(makerWorldNumber)) {
      // D1 symmetric across canonical u = 125: mirroring before rotation is a no-op.
      return (rotationSteps: normRot, mirrored: false);
    }
    if (chiralPatternNumbers.contains(makerWorldNumber)) {
      // C3 rotationally invariant under 120°, but mirror changes chirality.
      return (rotationSteps: 0, mirrored: mirrored);
    }
    // D3 symmetric: all 6 dihedral transforms produce the exact same full motif.
    return (rotationSteps: 0, mirrored: false);
  }

  /// Official MakerWorld pattern number (`1..40`) -> root `objectId` in `Inserts.3mf`.
  static const Map<int, int> patternObjectIds = {
    1: 4,
    2: 2,
    3: 6,
    4: 8,
    5: 12,
    6: 82,
    7: 80,
    8: 78,
    9: 76,
    10: 74,
    11: 72,
    12: 70,
    13: 68,
    14: 66,
    15: 64,
    16: 62,
    17: 60,
    18: 58,
    19: 56,
    20: 54,
    21: 52,
    22: 50,
    23: 48,
    24: 46,
    25: 44,
    26: 42,
    27: 40,
    28: 38,
    29: 36,
    30: 34,
    31: 32,
    32: 30,
    33: 28,
    34: 26,
    35: 24,
    36: 22,
    37: 20,
    38: 18,
    39: 16,
    40: 14,
  };
}
