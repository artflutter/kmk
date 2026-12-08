import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'mesh_builder.dart';
import 'panel_calculator.dart';

class ThreeMfPrintSettings {
  final double layerHeight;
  final double initialLayerHeight;
  final int wallLoops;
  final String infillDensity;
  final String infillPattern;
  final String wallGenerator;
  final int topShellLayers;
  final int bottomShellLayers;

  const ThreeMfPrintSettings({
    this.layerHeight = 0.2,
    this.initialLayerHeight = 0.2,
    this.wallLoops = 1,
    this.infillDensity = '30%',
    this.infillPattern = 'lightning',
    this.wallGenerator = 'arachne',
    this.topShellLayers = 5,
    this.bottomShellLayers = 3,
  });

  static const subpanel = ThreeMfPrintSettings(
    layerHeight: 0.2,
    initialLayerHeight: 0.2,
    wallLoops: 1,
    infillDensity: '30%',
    infillPattern: 'lightning',
    wallGenerator: 'arachne',
    topShellLayers: 5,
    bottomShellLayers: 3,
  );

  static const border = ThreeMfPrintSettings(
    layerHeight: 0.2,
    initialLayerHeight: 0.2,
    wallLoops: 1,
    infillDensity: '10%',
    infillPattern: 'gyroid',
    wallGenerator: 'arachne',
    topShellLayers: 5,
    bottomShellLayers: 3,
  );

  static const hanger = ThreeMfPrintSettings(
    layerHeight: 0.2,
    initialLayerHeight: 0.2,
    wallLoops: 5,
    infillDensity: '15%',
    infillPattern: 'gyroid',
    wallGenerator: 'arachne',
    topShellLayers: 5,
    bottomShellLayers: 3,
  );

  static const bgInsert = ThreeMfPrintSettings(
    layerHeight: 0.1,
    initialLayerHeight: 0.1,
    wallLoops: 1,
    infillDensity: '30%',
    infillPattern: 'lightning',
    wallGenerator: 'arachne',
    topShellLayers: 5,
    bottomShellLayers: 3,
  );

  static const patternInsert = ThreeMfPrintSettings(
    layerHeight: 0.2,
    initialLayerHeight: 0.2,
    wallLoops: 1,
    infillDensity: '30%',
    infillPattern: 'lightning',
    wallGenerator: 'arachne',
    topShellLayers: 5,
    bottomShellLayers: 3,
  );
}

class PlacedPlateItem {
  final String meshKey;
  final String displayName;
  final double xMm; // Center X on plate
  final double yMm; // Center Y on plate
  final double rotZDeg; // 0 or 180 for nested triangle packing
  final int extruderIndex; // 1-based filament index
  final ThreeMfPrintSettings settings;
  final int? sourcePlateId; // Official MakerWorld source plate (1..21)
  final int? sourceObjectId; // Official MakerWorld root object ID
  final String? sourceTag; // Short role tag (e.g. 'TL', 'Vert Seam', 'TL Border')
  final int? copyIndex; // 0-based copy index for identical repeated pieces

  const PlacedPlateItem({
    required this.meshKey,
    required this.displayName,
    required this.xMm,
    required this.yMm,
    this.rotZDeg = 0.0,
    required this.extruderIndex,
    required this.settings,
    this.sourcePlateId,
    this.sourceObjectId,
    this.sourceTag,
    this.copyIndex,
  });
}

class BuildPlatePlan {
  final int plateId; // 1-based
  final String name;
  final String category;
  final Color filamentColor;
  final String filamentName;
  final ThreeMfPrintSettings settings;
  final List<PlacedPlateItem> items;

  /// How many times this exact plate must be printed. Identical plates are
  /// merged into one `.3mf` plate; every plate name starts with `"Nx "`; [ThreeMfExportResult.plates]
  /// still lists one entry per printed copy (same [plateId]) so per-part
  /// consumers see every physical part.
  final int copies;
  final int copyIndex; // 1-based

  const BuildPlatePlan({
    required this.plateId,
    required this.name,
    required this.category,
    required this.filamentColor,
    required this.filamentName,
    required this.settings,
    required this.items,
    this.copies = 1,
    this.copyIndex = 1,
  });

  BuildPlatePlan copyWith({int? plateId, int? copyIndex}) => BuildPlatePlan(
        plateId: plateId ?? this.plateId,
        name: name,
        category: category,
        filamentColor: filamentColor,
        filamentName: filamentName,
        settings: settings,
        items: items,
        copies: copies,
        copyIndex: copyIndex ?? this.copyIndex,
      );
}

class ThreeMfExportOptions {
  final bool includeFrameSubpanels;
  /// Perimeter frames and seam covers. Also supplies the legacy default for
  /// [includeOuterBorders] when that independent selection is omitted.
  final bool includeBordersAndSeams;
  /// Outer trim only; independent of the perimeter frames and joint seams.
  final bool includeOuterBorders;
  final bool includeLedRails; // 3 mm border-background (LED cavity) rails
  final bool includeWallHangers;
  final bool includeBackgroundTriangles;
  final bool includePatternInserts;
  final bool integrateBackgroundTriangles;
  final BackgroundIntegrationMode backgroundIntegrationMode;
  /// Re-segment borders to span frame joints, or use the original stock parts.
  final bool staggerBorderJoints;
  final double edgeMarginMm; // Keep away from plate edges (Step 4.6)
  final double partSpacingMm;

  const ThreeMfExportOptions({
    this.includeFrameSubpanels = true,
    this.includeBordersAndSeams = true,
    bool? includeOuterBorders,
    this.includeLedRails = true,
    this.includeWallHangers = true,
    this.includeBackgroundTriangles = true,
    this.includePatternInserts = true,
    this.integrateBackgroundTriangles = false,
    this.backgroundIntegrationMode = BackgroundIntegrationMode.matchingFrame,
    this.staggerBorderJoints = true,
    this.edgeMarginMm = 12.0,
    this.partSpacingMm = 4.0,
  }) : includeOuterBorders = includeOuterBorders ?? includeBordersAndSeams;
}

/// Bambu Studio refuses to create more than 36 plates per project
/// (`PartPlateList::create_plate` returns -1 past index 35) and then crashes
/// with a segfault inside `PartPlateList::load_from_3mf_structure` when a
/// `.3mf` holds more. Larger exports must be split into several files.
const int kBambuMaxPlatesPerFile = 36;

/// One importable `.3mf` file of a (possibly split) export.
class ThreeMfFilePart {
  final int partIndex; // 1-based
  final int partCount;
  final Uint8List bytes;
  final int firstPlateId; // global 1-based plate id of this file's plate 1
  final int lastPlateId;

  const ThreeMfFilePart({
    required this.partIndex,
    required this.partCount,
    required this.bytes,
    required this.firstPlateId,
    required this.lastPlateId,
  });

  int get plateCount => lastPlateId - firstPlateId + 1;
}

class ThreeMfExportResult {
  /// The packaged `.3mf`. For split exports this is the first part only;
  /// use [files] to get every importable file.
  final Uint8List bytes;
  final List<BuildPlatePlan> plates;
  final Map<String, Mesh3D> meshes;
  final List<String> filamentHexes;
  final int totalObjectInstances;
  final int uniqueMeshCount;
  final double bedSizeMm;
  final int integratedBackgroundCount;

  /// Set when the plates did not fit into one Bambu Studio project
  /// ([kBambuMaxPlatesPerFile]); empty for single-file exports.
  final List<ThreeMfFilePart> parts;

  const ThreeMfExportResult({
    required this.bytes,
    required this.plates,
    required this.meshes,
    required this.filamentHexes,
    required this.totalObjectInstances,
    required this.uniqueMeshCount,
    this.bedSizeMm = 256.0,
    this.integratedBackgroundCount = 0,
    this.parts = const [],
  });

  bool get isSplit => parts.length > 1;

  /// One entry per plate in the `.3mf` file(s) (copies collapsed).
  List<BuildPlatePlan> get filePlates =>
      [for (final p in plates) if (p.copyIndex == 1) p];

  /// Every importable `.3mf` file of this export (one unless split).
  List<ThreeMfFilePart> get files => parts.isNotEmpty
      ? parts
      : [
          ThreeMfFilePart(
            partIndex: 1,
            partCount: 1,
            bytes: bytes,
            firstPlateId: 1,
            lastPlateId: filePlates.length,
          ),
        ];

  int get totalBytes => files.fold(0, (sum, f) => sum + f.bytes.length);
}

class MakerWorldProfileInspection {
  final String fileName;
  final int plateCount;
  final List<String> plateNames;
  final int objectCount;

  const MakerWorldProfileInspection({
    required this.fileName,
    required this.plateCount,
    required this.plateNames,
    required this.objectCount,
  });
}

/// Generates complete multi-plate Bambu Studio `.3mf` files with:
/// - Modular subpanels (TL, ML, BL, TR, MR, BR)
/// - Outer borders, seams, border backgrounds, and Even/Odd wall hangers
/// - All background triangles (full + half) on 0.1mm layer-height plate(s)
/// - All designed Kumiko pattern inserts (full + auto-clipped half cuts)
///   grouped by filament color onto single-material plates with edge keepout!
class BambuThreeMfExporter {
  static ThreeMfExportResult exportProject({
    required KumikoProject project,
    ThreeMfExportOptions options = const ThreeMfExportOptions(),
  }) {
    if (options.integrateBackgroundTriangles) {
      throw UnsupportedError('Integrated backgrounds require the official MakerWorld compiler.');
    }
    final config = project.config;
    final calc = PanelCalculator.calculate(config, project.cells);
    final grid = KumikoGrid.fromConfig(config);
    final bedSize = config.effectiveBedSizeMm;

    // Registry of unique meshes (meshKey -> Mesh3D)
    final meshes = <String, Mesh3D>{};
    // Registry of filament colors (hex -> 1-based extruder index)
    final filamentHexes = <String>[];
    int extruderFor(Color c) {
      final hex = colorToHex(c);
      final idx = filamentHexes.indexOf(hex);
      if (idx >= 0) return idx + 1;
      filamentHexes.add(hex);
      return filamentHexes.length;
    }

    final plates = <BuildPlatePlan>[];

    // Helper: centers a batch of placed items symmetrically on the build plate
    List<PlacedPlateItem> centerOnBed(List<PlacedPlateItem> items) {
      if (items.isEmpty) return items;
      var minX = double.infinity;
      var maxX = -double.infinity;
      var minY = double.infinity;
      var maxY = -double.infinity;
      for (final it in items) {
        final m = meshes[it.meshKey]!;
        final rot90 = (it.rotZDeg.round() % 180).abs() == 90;
        final hw = (rot90 ? m.depthMm : m.widthMm) * 0.5;
        final hd = (rot90 ? m.widthMm : m.depthMm) * 0.5;
        if (it.xMm - hw < minX) minX = it.xMm - hw;
        if (it.xMm + hw > maxX) maxX = it.xMm + hw;
        if (it.yMm - hd < minY) minY = it.yMm - hd;
        if (it.yMm + hd > maxY) maxY = it.yMm + hd;
      }
      final dx = (bedSize * 0.5) - ((minX + maxX) * 0.5);
      final dy = (bedSize * 0.5) - ((minY + maxY) * 0.5);
      return [
        for (final it in items)
          PlacedPlateItem(
            meshKey: it.meshKey,
            displayName: it.displayName,
            xMm: (it.xMm + dx).clamp(options.edgeMarginMm, bedSize - options.edgeMarginMm),
            yMm: (it.yMm + dy).clamp(options.edgeMarginMm, bedSize - options.edgeMarginMm),
            rotZDeg: it.rotZDeg,
            extruderIndex: it.extruderIndex,
            settings: it.settings,
          ),
      ];
    }

    // Helper: interleaved 0°/180° triangle nesting for equilateral triangles!
    // Doubles plate density compared to naive bounding-box packing!
    void packTrianglesInterleaved({
      required String baseName,
      required String category,
      required Color filamentColor,
      required ThreeMfPrintSettings settings,
      required List<({String meshKey, String displayName, bool isFullTriangle})>
          itemsToPlace,
    }) {
      if (itemsToPlace.isEmpty) return;
      final extIdx = extruderFor(filamentColor);
      final usableMin = options.edgeMarginMm;
      final usableMax = bedSize - options.edgeMarginMm;
      final gap = options.partSpacingMm;

      final fulls = itemsToPlace.where((e) => e.isFullTriangle).toList();
      final halves = itemsToPlace.where((e) => !e.isFullTriangle).toList();
      final ordered = [...fulls, ...halves];

      var currentPlaced = <PlacedPlateItem>[];
      var cursorX = usableMin;
      var cursorY = usableMin;
      var rowHeight = 0.0;
      var rowParity = 0;
      var prevWasFull = false;
      var pageNum = 1;

      void flushPlate() {
        if (currentPlaced.isEmpty) return;
        final suffix = pageNum > 1 ? ' (Plate $pageNum)' : '';
        plates.add(BuildPlatePlan(
          plateId: plates.length + 1,
          name: '$baseName$suffix',
          category: category,
          filamentColor: filamentColor,
          filamentName: nearestFilamentName(filamentColor),
          settings: settings,
          items: List.unmodifiable(centerOnBed(currentPlaced)),
        ));
        currentPlaced = <PlacedPlateItem>[];
        cursorX = usableMin;
        cursorY = usableMin;
        rowHeight = 0.0;
        rowParity = 0;
        prevWasFull = false;
        pageNum++;
      }

      for (final item in ordered) {
        final mesh = meshes[item.meshKey]!;
        final w = mesh.widthMm;
        final d = mesh.depthMm;

        if (item.isFullTriangle) {
          // Alternating 0° / 180° nesting: step horizontally by w*0.5 + gap!
          final stepX = w * 0.54 + gap;
          final placeX = prevWasFull ? cursorX + stepX : cursorX + w * 0.5;
          final rightEdge = placeX + w * 0.5;

          if (rightEdge > usableMax && currentPlaced.isNotEmpty) {
            cursorX = usableMin;
            cursorY += rowHeight + gap;
            rowHeight = 0.0;
            rowParity = 0;
            prevWasFull = false;
          }
          if (cursorY + d > usableMax && currentPlaced.isNotEmpty) {
            flushPlate();
          }

          final actualX = prevWasFull ? cursorX + stepX : cursorX + w * 0.5;
          final rot = (rowParity % 2 == 1) ? 180.0 : 0.0;
          currentPlaced.add(PlacedPlateItem(
            meshKey: item.meshKey,
            displayName: item.displayName,
            xMm: actualX,
            yMm: cursorY + d * 0.5,
            rotZDeg: rot,
            extruderIndex: extIdx,
            settings: settings,
          ));
          cursorX = actualX;
          if (d > rowHeight) rowHeight = d;
          rowParity++;
          prevWasFull = true;
        } else {
          // Half triangles: transition cleanly onto shelf spacing
          if (prevWasFull) {
            cursorX += w + gap;
            prevWasFull = false;
          }
          if (cursorX + w > usableMax && currentPlaced.isNotEmpty) {
            cursorX = usableMin;
            cursorY += rowHeight + gap;
            rowHeight = 0.0;
          }
          if (cursorY + d > usableMax && currentPlaced.isNotEmpty) {
            flushPlate();
          }
          currentPlaced.add(PlacedPlateItem(
            meshKey: item.meshKey,
            displayName: item.displayName,
            xMm: cursorX + w * 0.5,
            yMm: cursorY + d * 0.5,
            rotZDeg: 0.0,
            extruderIndex: extIdx,
            settings: settings,
          ));
          cursorX += w + gap;
          if (d > rowHeight) rowHeight = d;
        }
      }
      flushPlate();
      if (pageNum > 2) {
        final firstIdx = plates.length - (pageNum - 1);
        final first = plates[firstIdx];
        plates[firstIdx] = BuildPlatePlan(
          plateId: first.plateId,
          name: '$baseName (Plate 1)',
          category: first.category,
          filamentColor: first.filamentColor,
          filamentName: first.filamentName,
          settings: first.settings,
          items: first.items,
        );
      }
    }

    // Helper: pack general frame items onto plates with 90° fit optimization & centering
    void packIntoPlates({
      required String baseName,
      required String category,
      required Color filamentColor,
      required ThreeMfPrintSettings settings,
      required List<({String meshKey, String displayName})> itemsToPlace,
    }) {
      if (itemsToPlace.isEmpty) return;
      final extIdx = extruderFor(filamentColor);
      final usableMin = options.edgeMarginMm;
      final usableMax = bedSize - options.edgeMarginMm;
      final gap = options.partSpacingMm;

      // Sort largest-footprint first
      final sorted = List.of(itemsToPlace)
        ..sort((a, b) {
          final ma = meshes[a.meshKey]!;
          final mb = meshes[b.meshKey]!;
          return (mb.widthMm * mb.depthMm).compareTo(ma.widthMm * ma.depthMm);
        });

      var currentPlaced = <PlacedPlateItem>[];
      var cursorX = usableMin;
      var cursorY = usableMin;
      var shelfHeight = 0.0;
      var pageNum = 1;

      void flushPlate() {
        if (currentPlaced.isEmpty) return;
        final suffix = pageNum > 1 ? ' (Plate $pageNum)' : '';
        plates.add(BuildPlatePlan(
          plateId: plates.length + 1,
          name: '$baseName$suffix',
          category: category,
          filamentColor: filamentColor,
          filamentName: nearestFilamentName(filamentColor),
          settings: settings,
          items: List.unmodifiable(centerOnBed(currentPlaced)),
        ));
        currentPlaced = <PlacedPlateItem>[];
        cursorX = usableMin;
        cursorY = usableMin;
        shelfHeight = 0.0;
        pageNum++;
      }

      for (final item in sorted) {
        final mesh = meshes[item.meshKey]!;
        var w = mesh.widthMm;
        var d = mesh.depthMm;
        var rotZ = 0.0;

        // If rotating 90° lets the piece fit on the current shelf, rotate it!
        if (cursorX + w > usableMax &&
            cursorX + d <= usableMax &&
            cursorY + w <= usableMax) {
          final tmp = w;
          w = d;
          d = tmp;
          rotZ = 90.0;
        }

        if (cursorX + w > usableMax && currentPlaced.isNotEmpty) {
          cursorX = usableMin;
          cursorY += shelfHeight + gap;
          shelfHeight = 0.0;
        }
        if (cursorY + d > usableMax && currentPlaced.isNotEmpty) {
          flushPlate();
        }
        currentPlaced.add(PlacedPlateItem(
          meshKey: item.meshKey,
          displayName: item.displayName,
          xMm: cursorX + w * 0.5,
          yMm: cursorY + d * 0.5,
          rotZDeg: rotZ,
          extruderIndex: extIdx,
          settings: settings,
        ));
        cursorX += w + gap;
        if (d > shelfHeight) shelfHeight = d;
      }
      flushPlate();
      if (pageNum > 2) {
        final firstIdx = plates.length - (pageNum - 1);
        final first = plates[firstIdx];
        plates[firstIdx] = BuildPlatePlan(
          plateId: first.plateId,
          name: '$baseName (Plate 1)',
          category: first.category,
          filamentColor: first.filamentColor,
          filamentName: first.filamentName,
          settings: first.settings,
          items: first.items,
        );
      }
    }

    // -------------------------------------------------------------------------
    // 1. MODULAR FRAME SUBPANELS (TL, ML, BL, TR, MR, BR)
    // -------------------------------------------------------------------------
    if (options.includeFrameSubpanels) {
      final subpanelGroups = <String, List<SubpanelSlot>>{};
      for (final slot in calc.subpanels) {
        final key = 'sub_${slot.type.code}_${slot.triCols}x${slot.triRows}';
        subpanelGroups.putIfAbsent(key, () => []).add(slot);
      }
      for (final entry in subpanelGroups.entries) {
        final sample = entry.value.first;
        meshes.putIfAbsent(
          entry.key,
          () => KumikoMeshBuilder.buildSubpanel(
            config: config,
            type: sample.type,
            triCols: sample.triCols,
            triRows: sample.triRows,
          ),
        );
        final count = entry.value.length;
        packIntoPlates(
          baseName:
              'Frame ${sample.type.code} Subpanel (${sample.triCols}×${sample.triRows}) ×$count',
          category: 'Frame Subpanels',
          filamentColor: config.frameColor,
          settings: ThreeMfPrintSettings.subpanel,
          itemsToPlace: [
            for (var i = 0; i < count; i++)
              (
                meshKey: entry.key,
                displayName: '${sample.type.code}_Subpanel_${i + 1}',
              ),
          ],
        );
      }
    }

    // -------------------------------------------------------------------------
    // 2. OUTER BORDERS, SEAMS & BORDER BACKGROUND RAILS
    // -------------------------------------------------------------------------
    if (options.includeOuterBorders) {
      final colStep = config.pitchMm * math.sqrt(3) / 2.0;
      final cornerW = math.min(
        bedSize - 30.0,
        calc.maxSubpanelCols * colStep + config.effectiveBorderWidthMm,
      );
      final cornerH = math.min(
        bedSize - 30.0,
        calc.maxSubpanelRows * config.pitchMm * 0.5 +
            config.effectiveBorderHeightMm,
      );
      final borderItems = <({String meshKey, String displayName})>[];

      for (final code in const ['TL', 'TR', 'BL', 'BR']) {
        final key = 'border_$code';
        meshes[key] = KumikoMeshBuilder.buildCornerBorder(
          config: config,
          cornerCode: code,
          armWidthMm: math.min(cornerW, bedSize - 30.0),
          armHeightMm: math.min(cornerH, bedSize - 30.0),
        );
        borderItems.add((meshKey: key, displayName: 'Border_$code'));
      }

      final qHorizMid = math.max(0, calc.nCols - 2);
      if (qHorizMid > 0) {
        const key = 'border_horiz_mid';
        final len = math.min(bedSize - 30.0, calc.maxSubpanelCols * colStep);
        meshes[key] = KumikoMeshBuilder.buildStraightBorder(
          config: config,
          name: key,
          lengthMm: len,
          thicknessMm: config.effectiveBorderHeightMm,
        );
        for (var i = 0; i < qHorizMid * 2; i++) {
          borderItems.add((meshKey: key, displayName: 'Border_Horiz_${i + 1}'));
        }
      }

      final qVertMid = math.max(0, calc.nRows - 2);
      if (qVertMid > 0) {
        const key = 'border_vert_mid';
        final len =
            math.min(bedSize - 30.0, calc.maxSubpanelRows * config.pitchMm);
        meshes[key] = KumikoMeshBuilder.buildStraightBorder(
          config: config,
          name: key,
          lengthMm: len,
          thicknessMm: config.effectiveBorderWidthMm,
        );
        for (var i = 0; i < qVertMid * 2; i++) {
          borderItems.add((meshKey: key, displayName: 'Border_Vert_${i + 1}'));
        }
      }

      // Nest the 4 L-shaped Corner Borders in 2 tight 180°-rotated pairs (instead of 4 separate plates!)
      final extBorder = extruderFor(config.borderColor);
      final pairOffset = math.max(config.effectiveBorderWidthMm, config.effectiveBorderHeightMm) + 6.0;
      for (final pair in const [
        ('TL', 'BR'),
        ('TR', 'BL'),
      ]) {
        final k1 = 'border_${pair.$1}';
        final k2 = 'border_${pair.$2}';
        final m1 = meshes[k1]!;
        // Nesting two L-borders rotated 180° forms a clean compact rectangle!
        final nested = centerOnBed([
          PlacedPlateItem(
            meshKey: k1,
            displayName: 'Border_${pair.$1}',
            xMm: bedSize * 0.5 - pairOffset * 0.5,
            yMm: bedSize * 0.5 - pairOffset * 0.5,
            rotZDeg: 0.0,
            extruderIndex: extBorder,
            settings: ThreeMfPrintSettings.border,
          ),
          PlacedPlateItem(
            meshKey: k2,
            displayName: 'Border_${pair.$2}',
            xMm: bedSize * 0.5 + pairOffset * 0.5,
            yMm: bedSize * 0.5 + pairOffset * 0.5,
            rotZDeg: 180.0,
            extruderIndex: extBorder,
            settings: ThreeMfPrintSettings.border,
          ),
        ]);
        if (m1.widthMm + pairOffset <= bedSize - options.edgeMarginMm * 2 &&
            m1.depthMm + pairOffset <= bedSize - options.edgeMarginMm * 2) {
          plates.add(BuildPlatePlan(
            plateId: plates.length + 1,
            name: 'Corner Borders (${pair.$1} + ${pair.$2})',
            category: 'Borders',
            filamentColor: config.borderColor,
            filamentName: nearestFilamentName(config.borderColor),
            settings: ThreeMfPrintSettings.border,
            items: List.unmodifiable(nested),
          ));
        } else {
          packIntoPlates(
            baseName: 'Corner Borders (${pair.$1}, ${pair.$2})',
            category: 'Borders',
            filamentColor: config.borderColor,
            settings: ThreeMfPrintSettings.border,
            itemsToPlace: [
              (meshKey: k1, displayName: 'Border_${pair.$1}'),
              (meshKey: k2, displayName: 'Border_${pair.$2}'),
            ],
          );
        }
      }
      // Pack remaining straight borders if any
      final straightBorders = borderItems.skip(4).toList();
      packIntoPlates(
        baseName: 'Straight Borders (${straightBorders.length} pcs)',
        category: 'Borders',
        filamentColor: config.borderColor,
        settings: ThreeMfPrintSettings.border,
        itemsToPlace: straightBorders,
      );

    }

    if (options.includeBordersAndSeams) {
      // Internal Seams
      final seamItems = <({String meshKey, String displayName})>[];
      final horizSeamsCount = math.max(0, calc.nRows - 1) * calc.nCols;
      if (horizSeamsCount > 0) {
        const key = 'seam_horiz';
        meshes[key] = KumikoMeshBuilder.buildSeamStrip(
          config: config,
          name: key,
          segments: math.min(calc.maxSubpanelCols, 4),
          isHorizontal: true,
        );
        for (var i = 0; i < horizSeamsCount; i++) {
          seamItems.add((meshKey: key, displayName: 'Seam_H_${i + 1}'));
        }
      }
      final vertSeamsCount = math.max(0, calc.nCols - 1) * calc.nRows;
      if (vertSeamsCount > 0) {
        const key = 'seam_vert';
        meshes[key] = KumikoMeshBuilder.buildSeamStrip(
          config: config,
          name: key,
          segments: math.min(calc.maxSubpanelRows, 4),
          isHorizontal: false,
        );
        for (var i = 0; i < vertSeamsCount; i++) {
          seamItems.add((meshKey: key, displayName: 'Seam_V_${i + 1}'));
        }
      }
      packIntoPlates(
        baseName: 'Joint Seams (${seamItems.length} pcs)',
        category: 'Seams',
        filamentColor: config.frameColor,
        settings: ThreeMfPrintSettings.subpanel,
        itemsToPlace: seamItems,
      );

    }

    if (options.includeLedRails) {
      // Border Background LED Standoff Rails
      const bbKey = 'border_bg_rail';
      final railLen = math.min(bedSize - 32.0, 150.0);
      meshes[bbKey] = KumikoMeshBuilder.buildBorderBackgroundRail(
        config: config,
        name: bbKey,
        lengthMm: railLen,
      );
      final totalPerimeter = 2.0 * (config.totalWidthMm + config.totalHeightMm);
      final railCount = (totalPerimeter / railLen).ceil().clamp(4, 48);
      packIntoPlates(
        baseName: 'Border Background LED Rails ($railCount pcs)',
        category: 'Border Background',
        filamentColor: config.borderColor,
        settings: ThreeMfPrintSettings.border,
        itemsToPlace: [
          for (var i = 0; i < railCount; i++)
            (meshKey: bbKey, displayName: 'Border_BG_Rail_${i + 1}'),
        ],
      );
    }

    // -------------------------------------------------------------------------
    // 3. WALL HANGERS (TL + AUTO-SELECTED EVEN/ODD TR)
    // -------------------------------------------------------------------------
    if (options.includeWallHangers) {
      const tlKey = 'hanger_tl';
      final trVariant = config.isEvenWidth ? 'TR_EvenWidth' : 'TR_OddWidth';
      final trKey = 'hanger_$trVariant';
      meshes[tlKey] = KumikoMeshBuilder.buildWallHangerSet(
        config: config,
        variantName: 'TL',
      );
      meshes[trKey] = KumikoMeshBuilder.buildWallHangerSet(
        config: config,
        variantName: trVariant,
      );
      packIntoPlates(
        baseName: 'Wall Hangers (TL + ${calc.wallHangerVariant} TR)',
        category: 'Wall Hangers',
        filamentColor: config.borderColor,
        settings: ThreeMfPrintSettings.hanger,
        itemsToPlace: [
          const (meshKey: tlKey, displayName: 'Wall_Hanger_TL_Set'),
          (meshKey: trKey, displayName: 'Wall_Hanger_${trVariant}_Set'),
        ],
      );
    }

    // -------------------------------------------------------------------------
    // 4. BACKGROUND (BG) TRIANGLES — 0.10mm LAYER HEIGHT, GROUPED BY COLOR!
    // -------------------------------------------------------------------------
    if (options.includeBackgroundTriangles) {
      const bgFullKey = 'bg_tri_full';
      const bgHalfKey = 'bg_tri_half';
      meshes[bgFullKey] = KumikoMeshBuilder.buildBackgroundTriangle(
        config: config,
        halfKind: CellHalfKind.full,
      );
      meshes[bgHalfKey] = KumikoMeshBuilder.buildBackgroundTriangle(
        config: config,
        halfKind: CellHalfKind.leftHalf,
      );

      for (final entry in calc.bgColorCounts.entries) {
        final bgInfo = entry.value;
        final items =
            <({String meshKey, String displayName, bool isFullTriangle})>[
          for (var i = 0; i < bgInfo.fullCount; i++)
            (
              meshKey: bgFullKey,
              displayName: 'BG_Full_${i + 1}',
              isFullTriangle: true,
            ),
          for (var i = 0; i < bgInfo.halfCount; i++)
            (
              meshKey: bgHalfKey,
              displayName: 'BG_Half_${i + 1}',
              isFullTriangle: false,
            ),
        ];
        final colName = nearestFilamentName(bgInfo.color);
        packTrianglesInterleaved(
          baseName:
              'BG Triangles — $colName (${bgInfo.fullCount} Full, ${bgInfo.halfCount} Half)',
          category: 'BG Triangles (0.1mm)',
          filamentColor: bgInfo.color,
          settings: ThreeMfPrintSettings.bgInsert,
          itemsToPlace: items,
        );
      }
    }

    // -------------------------------------------------------------------------
    // 5. DESIGNED PATTERN INSERTS — GROUPED BY FILAMENT COLOR (SINGLE MATERIAL!)
    // -------------------------------------------------------------------------
    if (options.includePatternInserts) {
      // Group by filament color hex -> list of (meshKey, displayName, isFullTriangle)
      final byColor = <String, ({
        Color color,
        List<({String meshKey, String displayName, bool isFullTriangle})> items,
      })>{};

      for (final cell in grid.cells) {
        final design = project.cells[cell.key];
        if (design == null || design.isEmpty) continue;
        final pat = kKumikoPatternById[design.patternId];
        if (pat == null || pat.isEmpty) continue;

        final effectiveRot = cell.isHalf ? design.rotationSteps : 0;
        final effectiveMir = cell.isHalf ? design.mirrored : false;
        final meshKey =
            'pat_${pat.id}_${cell.halfKind.name}_r${effectiveRot}_m${effectiveMir ? 1 : 0}';

        meshes.putIfAbsent(
          meshKey,
          () => KumikoMeshBuilder.buildPatternInsert(
            pattern: pat,
            config: config,
            rotationSteps: effectiveRot,
            mirrored: effectiveMir,
            halfKind: cell.halfKind,
          ),
        );

        final mesh = meshes[meshKey]!;
        if (mesh.isEmpty) continue;

        final hex = colorToHex(design.color);
        final group = byColor.putIfAbsent(
          hex,
          () => (color: design.color, items: []),
        );
        final halfTag = cell.isHalf ? '_half' : '';
        group.items.add((
          meshKey: meshKey,
          displayName:
              'Insert_${pat.makerWorldNumber}_${pat.id}${halfTag}_${cell.key}',
          isFullTriangle: !cell.isHalf,
        ));
      }

      for (final entry in byColor.entries) {
        final colName = nearestFilamentName(entry.value.color);
        packTrianglesInterleaved(
          baseName:
              'Pattern Inserts — $colName (${entry.value.items.length} pcs)',
          category: 'Pattern Inserts',
          filamentColor: entry.value.color,
          settings: ThreeMfPrintSettings.patternInsert,
          itemsToPlace: entry.value.items,
        );
      }
    }

    // Ensure at least one filament exists even on an empty export
    if (filamentHexes.isEmpty) {
      filamentHexes.add(colorToHex(config.frameColor));
    }

    // -------------------------------------------------------------------------
    // 6. ASSEMBLE BAMBU STUDIO .3MF ZIP ARCHIVE
    // -------------------------------------------------------------------------
    final archive = Archive();

    // [Content_Types].xml
    _addUtf8File(archive, '[Content_Types].xml', _buildContentTypesXml());

    // _rels/.rels
    _addUtf8File(archive, '_rels/.rels', _buildRootRelsXml());

    // 3D/_rels/3dmodel.model.rels (links to 3D/Objects/*.model)
    // CRITICAL (Bambu Studio bbs_3mf.cpp _generate_volumes_new):
    // Each unique mesh MUST have a package-wide unique numeric object id (1..M),
    // because Bambu's shared-mesh cache keys by numeric subobject ID alone!
    final meshKeyToObjPath = <String, String>{};
    final meshKeyToObjId = <String, int>{};
    final usedMeshKeys = <String>{
      for (final plate in plates)
        for (final item in plate.items) item.meshKey,
    };

    var meshId = 1;
    final modelRelsSb = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      );
    for (final meshKey in usedMeshKeys) {
      final mesh = meshes[meshKey]!;
      final relPath = '/3D/Objects/object_$meshId.model';
      meshKeyToObjPath[meshKey] = relPath;
      meshKeyToObjId[meshKey] = meshId;
      _addUtf8File(
        archive,
        '3D/Objects/object_$meshId.model',
        _buildObjectModelXml(mesh, objectId: meshId),
      );
      modelRelsSb.writeln(
        '  <Relationship Target="$relPath" Id="rel-$meshId" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>',
      );
      meshId++;
    }
    modelRelsSb.writeln('</Relationships>');
    _addUtf8File(archive, '3D/_rels/3dmodel.model.rels', modelRelsSb.toString());

    // Start wrapper object IDs strictly after all mesh IDs (M + 1)
    final modelRes = _buildMainModelAndConfig(
      project: project,
      plates: plates,
      meshKeyToObjPath: meshKeyToObjPath,
      meshKeyToObjId: meshKeyToObjId,
      firstWrapperObjId: meshId,
      bedSize: bedSize,
    );

    _addUtf8File(archive, '3D/3dmodel.model', modelRes.mainModelXml);
    _addUtf8File(
      archive,
      'Metadata/model_settings.config',
      modelRes.modelSettingsXml,
    );
    _addUtf8File(
      archive,
      'Metadata/project_settings.config',
      _buildProjectSettingsJson(
        config: config,
        filamentHexes: filamentHexes,
      ),
    );
    _addUtf8File(
      archive,
      'Metadata/kumiko_bom.json',
      const JsonEncoder.withIndent('  ').convert({
        'projectName': project.name,
        'widthTriangles': config.widthTriangles,
        'heightTriangles': config.heightTriangles,
        'widthMm': double.parse(config.totalWidthMm.toStringAsFixed(2)),
        'heightMm': double.parse(config.totalHeightMm.toStringAsFixed(2)),
        'pitchMm': config.pitchMm,
        'gridThicknessMm': config.gridThicknessMm,
        'borderThicknessMm': config.borderThicknessMm,
        'bedSizeMm': bedSize,
        'nCols': calc.nCols,
        'nRows': calc.nRows,
        'wallHangerVariant': calc.wallHangerVariant,
        'bgTrianglesFull': config.fullTriangleCount,
        'bgTrianglesHalf': config.halfTriangleCount,
        'plates': [
          for (final p in plates)
            {
              'plateId': p.plateId,
              'name': p.name,
              'category': p.category,
              'filament': p.filamentName,
              'filamentHex': colorToHex(p.filamentColor),
              'itemCount': p.items.length,
              'layerHeight': p.settings.layerHeight,
              'wallGenerator': p.settings.wallGenerator,
              'infillPattern': p.settings.infillPattern,
              'infillDensity': p.settings.infillDensity,
            },
        ],
      }),
    );

    final encoded = ZipEncoder().encode(archive);
    final totalInstances =
        plates.fold<int>(0, (sum, p) => sum + p.items.length);

    return ThreeMfExportResult(
      bytes: Uint8List.fromList(encoded),
      plates: plates,
      meshes: Map<String, Mesh3D>.unmodifiable(meshes),
      filamentHexes: filamentHexes,
      totalObjectInstances: totalInstances,
      uniqueMeshCount: usedMeshKeys.length,
    );
  }

  /// Inspects an optional user-imported MakerWorld `.3mf` profile so the app can
  /// confirm its plates and merge it with our custom inserts & BG triangles.
  static MakerWorldProfileInspection inspectMakerWorldThreeMf(
    Uint8List bytes,
    String fileName,
  ) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final plateNames = <String>[];
    var objectCount = 0;

    final configEntry = archive.findFile('Metadata/model_settings.config');
    if (configEntry != null) {
      final xmlStr = utf8.decode(configEntry.content as List<int>);
      final doc = XmlDocument.parse(xmlStr);
      objectCount = doc.findAllElements('object').length;
      for (final plate in doc.findAllElements('plate')) {
        String? name;
        for (final meta in plate.findElements('metadata')) {
          if (meta.getAttribute('key') == 'plater_name') {
            name = meta.getAttribute('value');
          }
        }
        plateNames.add(name ?? 'Plate ${plateNames.length + 1}');
      }
    }

    return MakerWorldProfileInspection(
      fileName: fileName,
      plateCount: plateNames.length,
      plateNames: plateNames,
      objectCount: objectCount,
    );
  }

  /// Merges our generated Pattern Inserts + BG Triangles plates into an existing
  /// MakerWorld Frame `.3mf` archive, preserving the original MakerWorld frame
  /// meshes and appending our custom insert & BG plates at the end!
  static ThreeMfExportResult mergeInsertsIntoMakerWorldThreeMf({
    required Uint8List makerWorldBytes,
    required KumikoProject project,
  }) {
    // Generate our inserts + BG triangles .3mf first
    final insertsRes = exportProject(
      project: project,
      options: const ThreeMfExportOptions(
        includeFrameSubpanels: false,
        includeBordersAndSeams: false,
        includeLedRails: false,
        includeWallHangers: false,
        includeBackgroundTriangles: true,
        includePatternInserts: true,
      ),
    );

    final baseArchive = ZipDecoder().decodeBytes(makerWorldBytes);
    final insArchive = ZipDecoder().decodeBytes(insertsRes.bytes);

    // Find max existing object id in base 3dmodel.model
    final baseModelFile = baseArchive.findFile('3D/3dmodel.model');
    final baseConfigFile = baseArchive.findFile('Metadata/model_settings.config');
    if (baseModelFile == null || baseConfigFile == null) {
      // Fallback: return standalone full export if uploaded file isn't Bambu 3MF
      return exportProject(project: project);
    }

    final baseModelDoc =
        XmlDocument.parse(utf8.decode(baseModelFile.content as List<int>));
    final baseConfigDoc =
        XmlDocument.parse(utf8.decode(baseConfigFile.content as List<int>));

    // Scan ALL .model files (root + 3D/Objects/*.model) for max existing object ID,
    // and scan model_settings.config for max plater_id and identify_id.
    var maxObjId = 100;
    for (final f in baseArchive.files) {
      if (f.name.endsWith('.model')) {
        try {
          final doc = XmlDocument.parse(utf8.decode(f.content as List<int>));
          for (final el in doc.findAllElements('object')) {
            final id = int.tryParse(el.getAttribute('id') ?? '') ?? 0;
            if (id > maxObjId) maxObjId = id;
          }
        } catch (_) {}
      }
    }
    var maxPlateId = 0;
    var maxIdentifyId = 100;
    final baseObjToPlate = <int, int>{};
    for (final plate in baseConfigDoc.findAllElements('plate')) {
      var pid = 0;
      for (final meta in plate.findElements('metadata')) {
        if (meta.getAttribute('key') == 'plater_id') {
          pid = int.tryParse(meta.getAttribute('value') ?? '') ?? 0;
          if (pid > maxPlateId) maxPlateId = pid;
        }
      }
      for (final inst in plate.findElements('model_instance')) {
        int? oid;
        for (final meta in inst.findElements('metadata')) {
          if (meta.getAttribute('key') == 'object_id') {
            oid = int.tryParse(meta.getAttribute('value') ?? '');
          } else if (meta.getAttribute('key') == 'identify_id') {
            final iid = int.tryParse(meta.getAttribute('value') ?? '') ?? 0;
            if (iid > maxIdentifyId) maxIdentifyId = iid;
          }
        }
        if (oid != null && pid > 0) baseObjToPlate[oid] = pid;
      }
    }

    final idOffset = maxObjId + 50;
    final identifyOffset = maxIdentifyId + 50;

    // Determine physical bed size from base project_settings.config (fallback to project config)
    var mergeBedSize = project.config.effectiveBedSizeMm.roundToDouble();
    var extruderOffset = 0;
    Map<String, dynamic>? mergedProjectSettings;
    final baseProjFile = baseArchive.findFile('Metadata/project_settings.config');
    final insProjFile = insArchive.findFile('Metadata/project_settings.config');
    if (baseProjFile != null) {
      try {
        final baseMap = jsonDecode(
          utf8.decode(baseProjFile.content as List<int>),
        ) as Map<String, dynamic>;
        final area = baseMap['printable_area'] as List<dynamic>?;
        if (area != null && area.length >= 3) {
          final parts = area[2].toString().split('x');
          final bx = double.tryParse(parts.first);
          if (bx != null && bx > 50) mergeBedSize = bx;
        }
        final baseColors =
            List<dynamic>.from(baseMap['filament_colour'] as List? ?? const []);
        extruderOffset = baseColors.length;
        if (insProjFile != null) {
          final insMap = jsonDecode(
            utf8.decode(insProjFile.content as List<int>),
          ) as Map<String, dynamic>;
          for (final key in const [
            'filament_colour',
            'filament_type',
            'filament_vendor',
            'filament_settings_id',
          ]) {
            final bList = List<dynamic>.from(baseMap[key] as List? ?? const []);
            final iList = List<dynamic>.from(insMap[key] as List? ?? const []);
            if (iList.isNotEmpty) {
              baseMap[key] = [...bList, ...iList];
            }
          }
        }
        mergedProjectSettings = baseMap;
      } catch (_) {}
    }

    final insPlateCount = insertsRes.plates.length;
    final totalCombinedPlates = maxPlateId + insPlateCount;

    // Shift existing base build items if the grid column count changed!
    for (final item in baseModelDoc.findAllElements('item')) {
      final oid = int.tryParse(item.getAttribute('objectid') ?? '');
      final pid = oid != null ? baseObjToPlate[oid] : null;
      if (pid != null && maxPlateId > 0) {
        final oldO = plateOriginMm(
          plateIndex0: pid - 1,
          totalPlates: maxPlateId,
          bedSizeMm: mergeBedSize,
        );
        final newO = plateOriginMm(
          plateIndex0: pid - 1,
          totalPlates: totalCombinedPlates,
          bedSizeMm: mergeBedSize,
        );
        final dx = newO.x - oldO.x;
        final dy = newO.y - oldO.y;
        if (dx.abs() > 1e-4 || dy.abs() > 1e-4) {
          final tr = item.getAttribute('transform');
          if (tr != null) {
            item.setAttribute('transform', _shiftTransform(tr, dx, dy));
          }
        }
      }
    }

    // Copy base archive files (except ones we rewrite cleanly)
    final mergedArchive = Archive();
    for (final f in baseArchive.files) {
      if (f.name == '3D/3dmodel.model' ||
          f.name == '3D/_rels/3dmodel.model.rels' ||
          f.name == 'Metadata/model_settings.config' ||
          (f.name == 'Metadata/project_settings.config' &&
              mergedProjectSettings != null)) {
        continue;
      }
      mergedArchive.addFile(f);
    }

    // Copy insert sub-model files with remapped unique object IDs inside each file
    final addedRelTargets = <String>[];
    for (final f in insArchive.files) {
      if (f.name.startsWith('3D/Objects/') && f.name.endsWith('.model')) {
        final newName = f.name.replaceFirst('3D/Objects/', '3D/Objects/kmk_');
        final doc = XmlDocument.parse(utf8.decode(f.content as List<int>));
        for (final obj in doc.findAllElements('object')) {
          final oldId = int.parse(obj.getAttribute('id')!);
          obj.setAttribute('id', '${oldId + idOffset}');
        }
        _addUtf8File(mergedArchive, newName, doc.toXmlString(pretty: false));
        addedRelTargets.add('/$newName');
      } else if (f.name == 'Metadata/kumiko_bom.json') {
        mergedArchive.addFile(f);
      }
    }

    // Merge 3D/_rels/3dmodel.model.rels so Bambu Studio discovers all kmk_*.model submodels!
    final baseRelsFile = baseArchive.findFile('3D/_rels/3dmodel.model.rels');
    final relsDoc = baseRelsFile != null
        ? XmlDocument.parse(utf8.decode(baseRelsFile.content as List<int>))
        : XmlDocument.parse(
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>',
          );
    var relCounter = relsDoc.rootElement.findElements('Relationship').length + 1;
    for (final target in addedRelTargets) {
      relsDoc.rootElement.children.add(
        XmlElement(XmlName.parts('Relationship'), [
          XmlAttribute(XmlName.parts('Target'), target),
          XmlAttribute(XmlName.parts('Id'), 'rel-kmk-${relCounter++}'),
          XmlAttribute(
            XmlName.parts('Type'),
            'http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel',
          ),
        ]),
      );
    }
    _addUtf8File(
      mergedArchive,
      '3D/_rels/3dmodel.model.rels',
      relsDoc.toXmlString(pretty: true),
    );

    // Map each insert wrapper object ID to its original 1-based plate index so we can
    // translate it from the insert-only plate grid to the combined plate grid!
    final insConfigFile = insArchive.findFile('Metadata/model_settings.config')!;
    final insConfigDoc =
        XmlDocument.parse(utf8.decode(insConfigFile.content as List<int>));
    final insObjToOldPlate = <int, int>{};
    for (final plate in insConfigDoc.rootElement.findElements('plate')) {
      var pid = 0;
      for (final meta in plate.findElements('metadata')) {
        if (meta.getAttribute('key') == 'plater_id') {
          pid = int.tryParse(meta.getAttribute('value') ?? '') ?? 0;
        }
      }
      for (final inst in plate.findElements('model_instance')) {
        for (final meta in inst.findElements('metadata')) {
          if (meta.getAttribute('key') == 'object_id') {
            final oid = int.tryParse(meta.getAttribute('value') ?? '');
            if (oid != null && pid > 0) insObjToOldPlate[oid] = pid;
          }
        }
      }
    }

    // Append insert wrapper objects & build items into base 3dmodel.model
    final insModelFile = insArchive.findFile('3D/3dmodel.model')!;
    final insModelDoc =
        XmlDocument.parse(utf8.decode(insModelFile.content as List<int>));
    final baseResources = baseModelDoc.findAllElements('resources').first;
    final baseBuild = baseModelDoc.findAllElements('build').first;
    final insBedSize = project.config.effectiveBedSizeMm.roundToDouble();

    for (final obj in insModelDoc.findAllElements('object')) {
      final copy = obj.copy();
      final oldId = int.parse(copy.getAttribute('id')!);
      copy.setAttribute('id', '${oldId + idOffset}');
      for (final comp in copy.findAllElements('component')) {
        final p = comp.getAttribute('p:path');
        if (p != null && p.startsWith('/3D/Objects/')) {
          comp.setAttribute(
            'p:path',
            p.replaceFirst('/3D/Objects/', '/3D/Objects/kmk_'),
          );
        }
        final cid = int.tryParse(comp.getAttribute('objectid') ?? '');
        if (cid != null) {
          comp.setAttribute('objectid', '${cid + idOffset}');
        }
      }
      baseResources.children.add(copy);
    }
    for (final item in insModelDoc.findAllElements('item')) {
      final copy = item.copy();
      final oldId = int.parse(copy.getAttribute('objectid')!);
      copy.setAttribute('objectid', '${oldId + idOffset}');
      final oldPid = insObjToOldPlate[oldId] ?? 1;
      final oldO = plateOriginMm(
        plateIndex0: oldPid - 1,
        totalPlates: insPlateCount,
        bedSizeMm: insBedSize,
      );
      final newO = plateOriginMm(
        plateIndex0: (maxPlateId + oldPid) - 1,
        totalPlates: totalCombinedPlates,
        bedSizeMm: mergeBedSize,
      );
      final tr = copy.getAttribute('transform');
      if (tr != null) {
        copy.setAttribute(
          'transform',
          _shiftTransform(tr, newO.x - oldO.x, newO.y - oldO.y),
        );
      }
      baseBuild.children.add(copy);
    }

    // Append insert config objects, plates & assemble items into base model_settings.config
    final configRoot = baseConfigDoc.rootElement;
    final baseAssemble = configRoot.findElements('assemble').firstOrNull;

    for (final obj in insConfigDoc.rootElement.findElements('object')) {
      final copy = obj.copy();
      final oldId = int.parse(copy.getAttribute('id')!);
      copy.setAttribute('id', '${oldId + idOffset}');
      for (final meta in copy.findElements('metadata')) {
        if (meta.getAttribute('key') == 'extruder' && extruderOffset > 0) {
          final ex = int.tryParse(meta.getAttribute('value') ?? '') ?? 1;
          meta.setAttribute('value', '${ex + extruderOffset}');
        }
      }
      for (final part in copy.findElements('part')) {
        final pid = int.tryParse(part.getAttribute('id') ?? '');
        if (pid != null) part.setAttribute('id', '${pid + idOffset}');
      }
      configRoot.children.add(copy);
    }
    for (final plate in insConfigDoc.rootElement.findElements('plate')) {
      final copy = plate.copy();
      for (final meta in copy.findElements('metadata')) {
        if (meta.getAttribute('key') == 'plater_id') {
          final oldPid = int.parse(meta.getAttribute('value')!);
          meta.setAttribute('value', '${oldPid + maxPlateId}');
        }
      }
      for (final inst in copy.findElements('model_instance')) {
        for (final meta in inst.findElements('metadata')) {
          if (meta.getAttribute('key') == 'object_id') {
            final oldId = int.parse(meta.getAttribute('value')!);
            meta.setAttribute('value', '${oldId + idOffset}');
          } else if (meta.getAttribute('key') == 'identify_id') {
            final oldIid = int.parse(meta.getAttribute('value')!);
            meta.setAttribute('value', '${oldIid + identifyOffset}');
          }
        }
      }
      configRoot.children.add(copy);
    }
    final insAssemble =
        insConfigDoc.rootElement.findElements('assemble').firstOrNull;
    if (baseAssemble != null && insAssemble != null) {
      for (final ai in insAssemble.findElements('assemble_item')) {
        final copy = ai.copy();
        final oldId = int.parse(copy.getAttribute('object_id')!);
        copy.setAttribute('object_id', '${oldId + idOffset}');
        final oldPid = insObjToOldPlate[oldId] ?? 1;
        final oldO = plateOriginMm(
          plateIndex0: oldPid - 1,
          totalPlates: insPlateCount,
          bedSizeMm: insBedSize,
        );
        final newO = plateOriginMm(
          plateIndex0: (maxPlateId + oldPid) - 1,
          totalPlates: totalCombinedPlates,
          bedSizeMm: mergeBedSize,
        );
        final tr = copy.getAttribute('transform');
        if (tr != null) {
          copy.setAttribute(
            'transform',
            _shiftTransform(tr, newO.x - oldO.x, newO.y - oldO.y),
          );
        }
        baseAssemble.children.add(copy);
      }
    }

    _addUtf8File(
      mergedArchive,
      '3D/3dmodel.model',
      baseModelDoc.toXmlString(pretty: false),
    );
    _addUtf8File(
      mergedArchive,
      'Metadata/model_settings.config',
      baseConfigDoc.toXmlString(pretty: true),
    );
    if (mergedProjectSettings != null) {
      _addUtf8File(
        mergedArchive,
        'Metadata/project_settings.config',
        const JsonEncoder.withIndent('  ').convert(mergedProjectSettings),
      );
    }

    final encoded = ZipEncoder().encode(mergedArchive);
    return ThreeMfExportResult(
      bytes: Uint8List.fromList(encoded),
      plates: insertsRes.plates,
      meshes: insertsRes.meshes,
      filamentHexes: insertsRes.filamentHexes,
      totalObjectInstances: insertsRes.totalObjectInstances,
      uniqueMeshCount: insertsRes.uniqueMeshCount,
    );
  }

  static void _addUtf8File(Archive archive, String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  static String _buildContentTypesXml() => '''<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
  <Default Extension="config" ContentType="text/plain"/>
  <Default Extension="json" ContentType="application/json"/>
  <Default Extension="png" ContentType="image/png"/>
</Types>''';

  static String _buildRootRelsXml() => '''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>''';

  /// Exact Bambu Studio multi-plate world origin formula (PartPlate.cpp / PartPlate.hpp):
  /// - `cols = ceil(sqrt(totalPlates))`
  /// - `stride = bedSizeMm * 1.2` (20% gap between plates)
  /// - `originX = (plateIndex0 % cols) * stride`
  /// - `originY = -(plateIndex0 ~/ cols) * stride`
  static ({double x, double y}) plateOriginMm({
    required int plateIndex0,
    required int totalPlates,
    required double bedSizeMm,
  }) {
    final cols = math.max(1, math.sqrt(math.max(1, totalPlates)).ceil());
    final stride = bedSizeMm * 1.2;
    return (
      x: (plateIndex0 % cols) * stride,
      y: -(plateIndex0 ~/ cols) * stride,
    );
  }

  static String _shiftTransform(String transform, double dx, double dy) {
    final parts = transform.trim().split(RegExp(r'\s+'));
    if (parts.length != 12) return transform;
    final tx = (double.tryParse(parts[9]) ?? 0.0) + dx;
    final ty = (double.tryParse(parts[10]) ?? 0.0) + dy;
    parts[9] = tx.toStringAsFixed(3);
    parts[10] = ty.toStringAsFixed(3);
    return parts.join(' ');
  }

  static String _buildObjectModelXml(Mesh3D mesh, {required int objectId}) {
    final sb = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">',
      )
      ..writeln('  <resources>')
      ..writeln('    <object id="$objectId" type="model">')
      ..writeln('      <mesh>')
      ..writeln('        <vertices>');
    for (final v in mesh.vertices) {
      sb.writeln(
        '          <vertex x="${v.x.toStringAsFixed(4)}" y="${v.y.toStringAsFixed(4)}" z="${v.z.toStringAsFixed(4)}"/>',
      );
    }
    sb
      ..writeln('        </vertices>')
      ..writeln('        <triangles>');
    for (final t in mesh.triangles) {
      sb.writeln(
        '          <triangle v1="${t.v1}" v2="${t.v2}" v3="${t.v3}"/>',
      );
    }
    sb
      ..writeln('        </triangles>')
      ..writeln('      </mesh>')
      ..writeln('    </object>')
      ..writeln('  </resources>')
      ..writeln('</model>');
    return sb.toString();
  }

  static ({String mainModelXml, String modelSettingsXml})
      _buildMainModelAndConfig({
    required KumikoProject project,
    required List<BuildPlatePlan> plates,
    required Map<String, String> meshKeyToObjPath,
    required Map<String, int> meshKeyToObjId,
    required int firstWrapperObjId,
    required double bedSize,
  }) {
    final modelSb = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06" xmlns:BambuStudio="http://schemas.bambulab.com/package/2021">',
      )
      ..writeln('  <metadata name="Application">BambuStudio-01.10.01.50</metadata>')
      ..writeln('  <metadata name="BambuStudio:3mfVersion">1</metadata>')
      ..writeln('  <metadata name="Title">${_xmlEsc(project.name)}</metadata>')
      ..writeln('  <metadata name="Designer">Kumiko Designer Flutter (artflutter/kmk)</metadata>')
      ..writeln('  <resources>');

    final buildSb = StringBuffer()..writeln('  <build>');

    final cfgSb = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<config>');

    final platesSb = StringBuffer();
    final assembleSb = StringBuffer()..writeln('  <assemble>');

    final bedRounded = bedSize.roundToDouble();
    var nextObjId = firstWrapperObjId;
    var nextIdentifyId = 100;

    for (final plate in plates) {
      final origin = plateOriginMm(
        plateIndex0: plate.plateId - 1,
        totalPlates: plates.length,
        bedSizeMm: bedRounded,
      );

      platesSb
        ..writeln('  <plate>')
        ..writeln('    <metadata key="plater_id" value="${plate.plateId}"/>')
        ..writeln(
          '    <metadata key="plater_name" value="${_xmlEsc(plate.name)}"/>',
        )
        ..writeln('    <metadata key="locked" value="false"/>');

      for (final item in plate.items) {
        final objId = nextObjId++;
        final identifyId = nextIdentifyId++;
        final objPath = meshKeyToObjPath[item.meshKey]!;
        final meshObjId = meshKeyToObjId[item.meshKey]!;
        final s = item.settings;

        final rad = item.rotZDeg * math.pi / 180.0;
        final c = math.cos(rad);
        final sn = math.sin(rad);
        final tx = origin.x + item.xMm;
        final ty = origin.y + item.yMm;
        final transform =
            '${c.toStringAsFixed(4)} ${sn.toStringAsFixed(4)} 0 ${(-sn).toStringAsFixed(4)} ${c.toStringAsFixed(4)} 0 0 0 1 ${tx.toStringAsFixed(3)} ${ty.toStringAsFixed(3)} 0';

        // 3D/3dmodel.model component wrapper + build item
        modelSb
          ..writeln('    <object id="$objId" type="model">')
          ..writeln('      <components>')
          ..writeln(
            '        <component p:path="$objPath" objectid="$meshObjId" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>',
          )
          ..writeln('      </components>')
          ..writeln('    </object>');

        buildSb.writeln(
          '    <item objectid="$objId" transform="$transform" printable="1"/>',
        );

        // Metadata/model_settings.config object entry with exact print overrides
        cfgSb
          ..writeln('  <object id="$objId">')
          ..writeln(
            '    <metadata key="name" value="${_xmlEsc(item.displayName)}"/>',
          )
          ..writeln('    <metadata key="extruder" value="${item.extruderIndex}"/>')
          ..writeln('    <metadata key="wall_generator" value="${s.wallGenerator}"/>')
          ..writeln('    <metadata key="wall_loops" value="${s.wallLoops}"/>')
          ..writeln(
            '    <metadata key="sparse_infill_density" value="${s.infillDensity}"/>',
          )
          ..writeln(
            '    <metadata key="sparse_infill_pattern" value="${s.infillPattern}"/>',
          )
          ..writeln('    <metadata key="top_shell_layers" value="${s.topShellLayers}"/>')
          ..writeln(
            '    <metadata key="bottom_shell_layers" value="${s.bottomShellLayers}"/>',
          )
          ..writeln('    <metadata key="layer_height" value="${s.layerHeight}"/>')
          ..writeln('    <part id="$meshObjId" subtype="normal_part">')
          ..writeln(
            '      <metadata key="name" value="${_xmlEsc(item.displayName)}"/>',
          )
          ..writeln(
            '      <metadata key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/>',
          )
          ..writeln('    </part>')
          ..writeln('  </object>');

        platesSb
          ..writeln('    <model_instance>')
          ..writeln('      <metadata key="object_id" value="$objId"/>')
          ..writeln('      <metadata key="instance_id" value="0"/>')
          ..writeln('      <metadata key="identify_id" value="$identifyId"/>')
          ..writeln('    </model_instance>');

        assembleSb.writeln(
          '    <assemble_item object_id="$objId" instance_id="0" transform="$transform" offset="0 0 0"/>',
        );
      }

      platesSb.writeln('  </plate>');
    }

    modelSb
      ..writeln('  </resources>')
      ..write(buildSb.toString())
      ..writeln('  </build>')
      ..writeln('</model>');

    assembleSb.writeln('  </assemble>');
    cfgSb
      ..write(platesSb.toString())
      ..write(assembleSb.toString())
      ..writeln('</config>');

    return (
      mainModelXml: modelSb.toString(),
      modelSettingsXml: cfgSb.toString(),
    );
  }

  static String _buildProjectSettingsJson({
    required PanelConfig config,
    required List<String> filamentHexes,
  }) {
    final bed = config.effectiveBedSizeMm.round();
    final n = filamentHexes.length;
    final map = <String, dynamic>{
      'from': 'User',
      'name': '0.20mm Standard @Kumiko Designer',
      'layer_height': '0.2',
      'initial_layer_print_height': '0.2',
      'wall_generator': 'arachne',
      'wall_loops': '1',
      'sparse_infill_density': '30%',
      'sparse_infill_pattern': 'lightning',
      'top_shell_layers': '5',
      'bottom_shell_layers': '3',
      'curr_bed_type': 'High Temp Plate',
      'nozzle_diameter': ['0.4'],
      'printable_area': ['0x0', '${bed}x0', '${bed}x$bed', '0x$bed'],
      'filament_colour': filamentHexes,
      'filament_type': List<String>.filled(n, 'PLA'),
      'filament_vendor': List<String>.filled(n, 'Bambu'),
      'filament_settings_id':
          List<String>.filled(n, 'Bambu PLA Matte @BBL X1C'),
    };
    return const JsonEncoder.withIndent('  ').convert(map);
  }

  static String _xmlEsc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
