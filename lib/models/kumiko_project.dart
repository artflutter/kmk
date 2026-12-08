import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../data/kumiko_palette.dart';

enum PrinterBedPreset {
  small180('Small (180×180 mm)', 'A1 Mini', 180.0, 180.0),
  medium250('Medium (250×250 mm)', 'P1P / P1S / X1C / A1', 250.0, 250.0),
  large320('Large (320×320 mm)', 'H2D / Large Bed', 320.0, 320.0),
  custom('Custom Bed', 'Custom dimensions', 250.0, 250.0);

  final String label;
  final String subtitle;
  final double defaultWidthMm;
  final double defaultDepthMm;
  const PrinterBedPreset(
    this.label,
    this.subtitle,
    this.defaultWidthMm,
    this.defaultDepthMm,
  );
}

enum SizeInputMode { triangles, dimensions }

enum BackgroundIntegrationMode { matchingFrame, preserveColors }

class PanelConfig {
  final int widthTriangles; // W (columns of triangles horizontally)
  final int heightTriangles; // H (rows of triangles vertically)
  final double pitchMm; // Default 50 mm
  final double gridThicknessMm; // Mitsuke, default 3 mm
  final double borderThicknessMm; // Min 2 * gridThickness, default 6 mm
  final double frameDepthMm; // Default 12 mm (or 24 mm)
  final double backgroundDepthMm; // Border background standoff depth, default 12 mm
  final double insertClearanceMm; // Press-fit clearance per side, default 0.25 mm
  final bool integrateBackgroundTriangles;
  final BackgroundIntegrationMode backgroundIntegrationMode;
  final bool staggerBorderJoints;
  final double bgInsertThicknessMm; // Thin background triangle height, default 0.8 mm
  final PrinterBedPreset bedPreset;
  final double customBedSizeMm;
  final SizeInputMode sizeInputMode;
  final double? targetWidthMm;
  final double? targetHeightMm;
  final bool makeExactDimensions;
  final Color frameColor;
  final Color borderColor;
  final Color defaultBgColor;

  const PanelConfig({
    this.widthTriangles = 8,
    this.heightTriangles = 8,
    this.pitchMm = 50.0,
    this.gridThicknessMm = 3.0,
    this.borderThicknessMm = 6.0,
    this.frameDepthMm = 12.0,
    this.backgroundDepthMm = 12.0,
    this.insertClearanceMm = 0.25,
    this.bgInsertThicknessMm = 0.8,
    this.integrateBackgroundTriangles = false,
    this.backgroundIntegrationMode = BackgroundIntegrationMode.matchingFrame,
    this.staggerBorderJoints = true,
    this.bedPreset = PrinterBedPreset.medium250,
    this.customBedSizeMm = 250.0,
    this.sizeInputMode = SizeInputMode.triangles,
    this.targetWidthMm,
    this.targetHeightMm,
    this.makeExactDimensions = false,
    this.frameColor = const Color(0xFFD3B7A7), // Latte Brown
    this.borderColor = const Color(0xFF543E30), // Dark Brown
    this.defaultBgColor = const Color(0xFF1F1F21), // Charcoal Black
  });

  double get effectiveBedSizeMm => bedPreset == PrinterBedPreset.custom
      ? customBedSizeMm.clamp(120.0, 500.0)
      : bedPreset.defaultWidthMm;

  double get effectiveBorderWidthMm {
    final minBorder = gridThicknessMm * 2.0;
    final base = math.max(borderThicknessMm, minBorder);
    if (sizeInputMode == SizeInputMode.dimensions &&
        makeExactDimensions &&
        targetWidthMm != null) {
      final innerW =
          widthTriangles * pitchMm * math.sqrt(3) / 2.0 + gridThicknessMm;
      final needed = (targetWidthMm! - innerW) / 2.0;
      if (needed > base) return needed;
    }
    return base;
  }

  double get effectiveBorderHeightMm {
    final minBorder = gridThicknessMm * 2.0;
    final base = math.max(borderThicknessMm, minBorder);
    if (sizeInputMode == SizeInputMode.dimensions &&
        makeExactDimensions &&
        targetHeightMm != null) {
      final innerH = heightTriangles * pitchMm + 2.0 * gridThicknessMm;
      final needed = (targetHeightMm! - innerH) / 2.0;
      if (needed > base) return needed;
    }
    return base;
  }

  /// Exact total width in mm matching Frame Reference Generator.scad:
  /// W * pitch * sqrt(3)/2 + gridThickness + 2 * borderThickness
  double get totalWidthMm =>
      widthTriangles * pitchMm * math.sqrt(3) / 2.0 +
      gridThicknessMm +
      2.0 * effectiveBorderWidthMm;

  /// Exact total height in mm matching Frame Reference Generator.scad:
  /// H * pitch + 2 * gridThickness + 2 * borderThickness
  double get totalHeightMm =>
      heightTriangles * pitchMm +
      2.0 * gridThicknessMm +
      2.0 * effectiveBorderHeightMm;

  double get totalDepthMm => frameDepthMm + backgroundDepthMm;

  /// Even width uses "Even Width - TR Wall Hanger" and flipped halfor in kumikodesigner.com
  bool get isEvenWidth => widthTriangles % 2 == 0;

  /// Total full equilateral triangles = W * (2*H - 1)
  int get fullTriangleCount => widthTriangles * (2 * heightTriangles - 1);

  /// Total half triangles (top & bottom edges) = 2 * W
  int get halfTriangleCount => 2 * widthTriangles;

  int get totalCellCount => fullTriangleCount + halfTriangleCount;

  /// Perimeter in meters (for optional LED strip calculation)
  double get perimeterMeters => 2.0 * (totalWidthMm + totalHeightMm) / 1000.0;

  /// Fit maximum triangles inside target millimeter dimensions
  static ({int widthTriangles, int heightTriangles}) fitTrianglesForDimensions({
    required double targetWidthMm,
    required double targetHeightMm,
    required double pitchMm,
    required double gridThicknessMm,
    required double borderThicknessMm,
  }) {
    final b = math.max(borderThicknessMm, gridThicknessMm * 2.0);
    final availW = math.max(pitchMm, targetWidthMm - gridThicknessMm - 2.0 * b);
    final availH =
        math.max(pitchMm, targetHeightMm - 2.0 * gridThicknessMm - 2.0 * b);
    final colStep = pitchMm * math.sqrt(3) / 2.0;
    final w = (availW / colStep).floor().clamp(2, 60);
    final h = (availH / pitchMm).floor().clamp(2, 60);
    return (widthTriangles: w, heightTriangles: h);
  }

  PanelConfig copyWith({
    int? widthTriangles,
    int? heightTriangles,
    double? pitchMm,
    double? gridThicknessMm,
    double? borderThicknessMm,
    double? frameDepthMm,
    double? backgroundDepthMm,
    double? insertClearanceMm,
    double? bgInsertThicknessMm,
    bool? integrateBackgroundTriangles,
    BackgroundIntegrationMode? backgroundIntegrationMode,
    bool? staggerBorderJoints,
    PrinterBedPreset? bedPreset,
    double? customBedSizeMm,
    SizeInputMode? sizeInputMode,
    double? targetWidthMm,
    double? targetHeightMm,
    bool? makeExactDimensions,
    Color? frameColor,
    Color? borderColor,
    Color? defaultBgColor,
  }) {
    return PanelConfig(
      widthTriangles: widthTriangles ?? this.widthTriangles,
      heightTriangles: heightTriangles ?? this.heightTriangles,
      pitchMm: pitchMm ?? this.pitchMm,
      gridThicknessMm: gridThicknessMm ?? this.gridThicknessMm,
      borderThicknessMm: borderThicknessMm ?? this.borderThicknessMm,
      frameDepthMm: frameDepthMm ?? this.frameDepthMm,
      backgroundDepthMm: backgroundDepthMm ?? this.backgroundDepthMm,
      insertClearanceMm: insertClearanceMm ?? this.insertClearanceMm,
      bgInsertThicknessMm: bgInsertThicknessMm ?? this.bgInsertThicknessMm,
      integrateBackgroundTriangles:
          integrateBackgroundTriangles ?? this.integrateBackgroundTriangles,
      backgroundIntegrationMode: backgroundIntegrationMode ?? this.backgroundIntegrationMode,
      staggerBorderJoints: staggerBorderJoints ?? this.staggerBorderJoints,
      bedPreset: bedPreset ?? this.bedPreset,
      customBedSizeMm: customBedSizeMm ?? this.customBedSizeMm,
      sizeInputMode: sizeInputMode ?? this.sizeInputMode,
      targetWidthMm: targetWidthMm ?? this.targetWidthMm,
      targetHeightMm: targetHeightMm ?? this.targetHeightMm,
      makeExactDimensions: makeExactDimensions ?? this.makeExactDimensions,
      frameColor: frameColor ?? this.frameColor,
      borderColor: borderColor ?? this.borderColor,
      defaultBgColor: defaultBgColor ?? this.defaultBgColor,
    );
  }

  bool integratesBackgroundColor(Color color) =>
      integrateBackgroundTriangles &&
      (backgroundIntegrationMode == BackgroundIntegrationMode.preserveColors ||
          color == frameColor);

  Map<String, dynamic> toJson() => {
        'widthTriangles': widthTriangles,
        'heightTriangles': heightTriangles,
        'pitchMm': pitchMm,
        'gridThicknessMm': gridThicknessMm,
        'borderThicknessMm': borderThicknessMm,
        'frameDepthMm': frameDepthMm,
        'backgroundDepthMm': backgroundDepthMm,
        'insertClearanceMm': insertClearanceMm,
        'bgInsertThicknessMm': bgInsertThicknessMm,
        'integrateBackgroundTriangles': integrateBackgroundTriangles,
        'backgroundIntegrationMode': backgroundIntegrationMode.name,
        'staggerBorderJoints': staggerBorderJoints,
        'bedPreset': bedPreset.name,
        'customBedSizeMm': customBedSizeMm,
        'sizeInputMode': sizeInputMode.name,
        'targetWidthMm': targetWidthMm,
        'targetHeightMm': targetHeightMm,
        'makeExactDimensions': makeExactDimensions,
        'frameColor': colorToHex(frameColor),
        'borderColor': colorToHex(borderColor),
        'defaultBgColor': colorToHex(defaultBgColor),
      };

  factory PanelConfig.fromJson(Map<String, dynamic> json) {
    return PanelConfig(
      widthTriangles: (json['widthTriangles'] as num?)?.toInt() ?? 8,
      heightTriangles: (json['heightTriangles'] as num?)?.toInt() ?? 8,
      pitchMm: (json['pitchMm'] as num?)?.toDouble() ?? 50.0,
      gridThicknessMm: (json['gridThicknessMm'] as num?)?.toDouble() ?? 3.0,
      borderThicknessMm: (json['borderThicknessMm'] as num?)?.toDouble() ?? 6.0,
      frameDepthMm: (json['frameDepthMm'] as num?)?.toDouble() ?? 12.0,
      backgroundDepthMm:
          (json['backgroundDepthMm'] as num?)?.toDouble() ?? 12.0,
      insertClearanceMm:
          (json['insertClearanceMm'] as num?)?.toDouble() ?? 0.25,
      bgInsertThicknessMm:
          (json['bgInsertThicknessMm'] as num?)?.toDouble() ?? 0.8,
      integrateBackgroundTriangles:
          json['integrateBackgroundTriangles'] as bool? ?? false,
      staggerBorderJoints: json['staggerBorderJoints'] as bool? ?? true,
      backgroundIntegrationMode: BackgroundIntegrationMode.values.firstWhere(
        (m) => m.name == json['backgroundIntegrationMode'],
        orElse: () => BackgroundIntegrationMode.matchingFrame,
      ),
      bedPreset: PrinterBedPreset.values.firstWhere(
        (e) => e.name == json['bedPreset'],
        orElse: () => PrinterBedPreset.medium250,
      ),
      customBedSizeMm: (json['customBedSizeMm'] as num?)?.toDouble() ?? 250.0,
      sizeInputMode: SizeInputMode.values.firstWhere(
        (e) => e.name == json['sizeInputMode'],
        orElse: () => SizeInputMode.triangles,
      ),
      targetWidthMm: (json['targetWidthMm'] as num?)?.toDouble(),
      targetHeightMm: (json['targetHeightMm'] as num?)?.toDouble(),
      makeExactDimensions: (json['makeExactDimensions'] as bool?) ?? false,
      frameColor: colorFromHex(
        json['frameColor'] as String? ?? '#D3B7A7',
        fallback: const Color(0xFFD3B7A7),
      ),
      borderColor: colorFromHex(
        json['borderColor'] as String? ?? '#543E30',
        fallback: const Color(0xFF543E30),
      ),
      defaultBgColor: colorFromHex(
        json['defaultBgColor'] as String? ?? '#1F1F21',
        fallback: const Color(0xFF1F1F21),
      ),
    );
  }
}

/// Design state for a single triangle (full or half) cell in the panel.
class TriangleCellDesign {
  final String patternId; // e.g. 'empty', 'asanoha', 'sakura', ...
  final int rotationSteps; // 0, 1, 2 (multiples of 120 deg)
  final bool mirrored;
  final Color color; // Primary filament color of the insert
  final Color? bgColor; // Optional per-cell override for background triangle
  final Map<String, Color> pieceColors; // Optional per-piece color overrides

  const TriangleCellDesign({
    this.patternId = 'empty',
    this.rotationSteps = 0,
    this.mirrored = false,
    this.color = const Color(0xFFD3B7A7),
    this.bgColor,
    this.pieceColors = const {},
  });

  bool get isEmpty => patternId == 'empty';

  TriangleCellDesign copyWith({
    String? patternId,
    int? rotationSteps,
    bool? mirrored,
    Color? color,
    Color? bgColor,
    bool clearBgColor = false,
    Map<String, Color>? pieceColors,
  }) {
    return TriangleCellDesign(
      patternId: patternId ?? this.patternId,
      rotationSteps: ((rotationSteps ?? this.rotationSteps) % 3 + 3) % 3,
      mirrored: mirrored ?? this.mirrored,
      color: color ?? this.color,
      bgColor: clearBgColor ? null : (bgColor ?? this.bgColor),
      pieceColors: pieceColors ?? this.pieceColors,
    );
  }

  Map<String, dynamic> toJson() => {
        'p': patternId,
        if (rotationSteps != 0) 'r': rotationSteps,
        if (mirrored) 'm': true,
        'c': colorToHex(color),
        if (bgColor != null) 'bg': colorToHex(bgColor!),
        if (pieceColors.isNotEmpty)
          'pc': pieceColors.map((k, v) => MapEntry(k, colorToHex(v))),
      };

  factory TriangleCellDesign.fromJson(Map<String, dynamic> json) {
    final pcRaw = json['pc'] as Map<String, dynamic>?;
    return TriangleCellDesign(
      patternId: json['p'] as String? ?? 'empty',
      rotationSteps: (json['r'] as num?)?.toInt() ?? 0,
      mirrored: json['m'] as bool? ?? false,
      color: colorFromHex(json['c'] as String? ?? '#D3B7A7'),
      bgColor: json['bg'] != null ? colorFromHex(json['bg'] as String) : null,
      pieceColors: pcRaw == null
          ? const {}
          : pcRaw.map((k, v) => MapEntry(k, colorFromHex(v as String))),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! TriangleCellDesign) return false;
    if (patternId != other.patternId ||
        rotationSteps != other.rotationSteps ||
        mirrored != other.mirrored ||
        color != other.color ||
        bgColor != other.bgColor ||
        pieceColors.length != other.pieceColors.length) {
      return false;
    }
    for (final e in pieceColors.entries) {
      if (other.pieceColors[e.key] != e.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        patternId,
        rotationSteps,
        mirrored,
        color,
        bgColor,
        pieceColors.length,
      );
}

class KumikoProject {
  final String id;
  final String name;
  final DateTime createdAt;
  final DateTime updatedAt;
  final PanelConfig config;
  final Map<String, TriangleCellDesign> cells; // cellKey -> design
  final Set<String> completedPlates; // For assembly/print checklist tracking
  final int assemblyStepIndex;

  const KumikoProject({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.config,
    this.cells = const {},
    this.completedPlates = const {},
    this.assemblyStepIndex = 0,
  });

  KumikoProject copyWith({
    String? id,
    String? name,
    DateTime? createdAt,
    DateTime? updatedAt,
    PanelConfig? config,
    Map<String, TriangleCellDesign>? cells,
    Set<String>? completedPlates,
    int? assemblyStepIndex,
  }) {
    return KumikoProject(
      id: id ?? this.id,
      name: name ?? this.name,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      config: config ?? this.config,
      cells: cells ?? this.cells,
      completedPlates: completedPlates ?? this.completedPlates,
      assemblyStepIndex: assemblyStepIndex ?? this.assemblyStepIndex,
    );
  }

  Map<String, dynamic> toJson() => {
        'version': 1,
        'id': id,
        'name': name,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'config': config.toJson(),
        'cells': {
          for (final e in cells.entries)
            if (!e.value.isEmpty || e.value.bgColor != null)
              e.key: e.value.toJson(),
        },
        'completedPlates': completedPlates.toList(),
        'assemblyStepIndex': assemblyStepIndex,
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory KumikoProject.fromJson(Map<String, dynamic> json) {
    final cellsRaw = json['cells'] as Map<String, dynamic>? ?? const {};
    final completedRaw = json['completedPlates'] as List<dynamic>? ?? const [];
    return KumikoProject(
      id: json['id'] as String? ?? 'default',
      name: json['name'] as String? ?? 'Untitled Kumiko',
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      config: PanelConfig.fromJson(
        json['config'] as Map<String, dynamic>? ?? const {},
      ),
      cells: cellsRaw.map(
        (k, v) => MapEntry(
          k,
          TriangleCellDesign.fromJson(v as Map<String, dynamic>),
        ),
      ),
      completedPlates: completedRaw.map((e) => e.toString()).toSet(),
      assemblyStepIndex: (json['assemblyStepIndex'] as num?)?.toInt() ?? 0,
    );
  }
}
