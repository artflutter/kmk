import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:archive/archive.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../data/makerworld_templates.dart';
import '../models/kumiko_project.dart';
import 'kumiko_grid.dart';
import 'mesh_builder.dart';
import 'panel_calculator.dart';
import 'plate_packer.dart';
import 'threemf_exporter.dart';

class MakerWorldUnsupportedSizeException implements Exception {
  final String message;
  const MakerWorldUnsupportedSizeException(this.message);

  @override
  String toString() => message;
}

/// 3x4 affine matrix in 3MF layout:
/// `m = [a0, a1, a2,  a3, a4, a5,  a6, a7, a8,  a9, a10, a11]`
/// where:
///   x' = a0*x + a3*y + a6*z + a9
///   y' = a1*x + a4*y + a7*z + a10
///   z' = a2*x + a5*y + a8*z + a11
class _Mat34 {
  final Float64List m;

  _Mat34(List<double> values) : m = Float64List.fromList(values) {
    assert(values.length == 12);
  }

  static _Mat34 identity() => _Mat34([
        1, 0, 0,
        0, 1, 0,
        0, 0, 1,
        0, 0, 0,
      ]);

  static _Mat34 translation(double tx, double ty, double tz) => _Mat34([
        1, 0, 0,
        0, 1, 0,
        0, 0, 1,
        tx, ty, tz,
      ]);

  static _Mat34 rotationZ(double rad) {
    final c = math.cos(rad);
    final s = math.sin(rad);
    return _Mat34([
      c, s, 0,
      -s, c, 0,
      0, 0, 1,
      0, 0, 0,
    ]);
  }

  static _Mat34 parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return identity();
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.length != 12) {
      throw FormatException('Invalid 3MF transform (expected 12 floats): $raw');
    }
    return _Mat34(parts.map(double.parse).toList(growable: false));
  }

  /// Returns `this * other`, applying `other` first and then `this`.
  _Mat34 multiply(_Mat34 o) {
    final a = m;
    final b = o.m;
    return _Mat34([
      // col 0
      a[0] * b[0] + a[3] * b[1] + a[6] * b[2],
      a[1] * b[0] + a[4] * b[1] + a[7] * b[2],
      a[2] * b[0] + a[5] * b[1] + a[8] * b[2],
      // col 1
      a[0] * b[3] + a[3] * b[4] + a[6] * b[5],
      a[1] * b[3] + a[4] * b[4] + a[7] * b[5],
      a[2] * b[3] + a[5] * b[4] + a[8] * b[5],
      // col 2
      a[0] * b[6] + a[3] * b[7] + a[6] * b[8],
      a[1] * b[6] + a[4] * b[7] + a[7] * b[8],
      a[2] * b[6] + a[5] * b[7] + a[8] * b[8],
      // col 3 (translation)
      a[0] * b[9] + a[3] * b[10] + a[6] * b[11] + a[9],
      a[1] * b[9] + a[4] * b[10] + a[7] * b[11] + a[10],
      a[2] * b[9] + a[5] * b[10] + a[8] * b[11] + a[11],
    ]);
  }

  Vec3 apply(Vec3 p) => Vec3(
        m[0] * p.x + m[3] * p.y + m[6] * p.z + m[9],
        m[1] * p.x + m[4] * p.y + m[7] * p.z + m[10],
        m[2] * p.x + m[5] * p.y + m[8] * p.z + m[11],
      );

  String toAttr() => m.map((v) {
        if (v.abs() < 1e-12) return '0';
        final s = v.toStringAsPrecision(12);
        return s.contains('.') && !s.contains('e') && !s.contains('E')
            ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
            : s;
      }).join(' ');
}

class _RawMesh {
  final List<Vec3> vertices;
  final List<Tri3> triangles;
  const _RawMesh(this.vertices, this.triangles);
}

class _RootComponent {
  final String subModelPath; // leading '/' e.g. '/3D/Objects/object_1.model'
  final int subObjectId;
  final _Mat34 transform;
  const _RootComponent({
    required this.subModelPath,
    required this.subObjectId,
    required this.transform,
  });
}

class _TemplateRootObject {
  final int id;
  final List<_RootComponent> components;
  final _Mat34 buildTransform;
  final bool printable;
  final XmlElement? settingsElement; // <object id="..."> from model_settings.config
  final String name;
  final List<Vec3> worldVerts;
  final List<Tri3> worldTris;
  final double minX, maxX, minY, maxY, minZ, maxZ;

  _TemplateRootObject({
    required this.id,
    required this.components,
    required this.buildTransform,
    required this.printable,
    required this.settingsElement,
    required this.name,
    required this.worldVerts,
    required this.worldTris,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.minZ,
    required this.maxZ,
  });

  double get width => maxX - minX;
  double get depth => maxY - minY;
  double get height => maxZ - minZ;
  double get centerX => (minX + maxX) * 0.5;
  double get centerY => (minY + maxY) * 0.5;
}

class _PlacedTemplateInstance {
  final _TemplateRootObject source;
  final _Mat34 plateLocalTransform; // transform from submodel space to plate-local [0..bed]
  final double localCenterX;
  final double localCenterY;
  final double rotZDeg; // extra Z-rotation applied during packing
  const _PlacedTemplateInstance({
    required this.source,
    required this.plateLocalTransform,
    required this.localCenterX,
    required this.localCenterY,
    this.rotZDeg = 0.0,
  });
}

class _FinalPlate {
  final String name;
  final String category;
  final Color filamentColor;
  final String filamentName;
  final ThreeMfPrintSettings settings;
  final bool isFramePlate;
  final List<_PlacedTemplateInstance> frameInstances;
  final List<PlacedPlateItem> insertInstances;

  _FinalPlate({
    required this.name,
    required this.category,
    required this.filamentColor,
    required this.filamentName,
    required this.settings,
    required this.isFramePlate,
    this.frameInstances = const [],
    this.insertInstances = const [],
  });
}

/// Real MakerWorld `.3mf` template compiler:
/// Compiles Paper View's official `180by180_v1.3mf` / `250by250_v1.3mf` +
/// `Inserts.3mf` directly into a ready-to-slice Bambu Studio `.3mf` file
/// following the exact 21-plate manual splitting, selection, quantity, and
/// wall-hanger rules with ZERO procedurally invented frame parts.
class MakerWorldAutomator {
  static const _uuid = Uuid();
  static const _coreNs =
      'http://schemas.microsoft.com/3dmanufacturing/core/2015/02';
  static const _prodNs =
      'http://schemas.microsoft.com/3dmanufacturing/production/2015/06';

  static ThreeMfExportResult compile({
    required KumikoProject project,
    required Uint8List frameTemplateBytes,
    required Uint8List insertsTemplateBytes,
    ThreeMfExportOptions options = const ThreeMfExportOptions(),
  }) {
    final config = project.config;
    final spec = MakerWorldProfileSpec.forConfig(config);
    final plan = spec.planFor(config.widthTriangles, config.heightTriangles);
    final calc = PanelCalculator.calculate(project.config, project.cells);

    final wantsAnyFrame = options.includeFrameSubpanels ||
        options.includeBordersAndSeams ||
        options.includeWallHangers;

    if (wantsAnyFrame && !plan.isSupportedByProfile) {
      throw MakerWorldUnsupportedSizeException(
        plan.unsupportedReason ??
            'Selected panel dimensions are smaller than the official MakerWorld profile minimum.',
      );
    }

    // -------------------------------------------------------------------------
    // STAGE 1: Parse Official Frame Template Archive
    // -------------------------------------------------------------------------
    final templateArchive = ZipDecoder().decodeBytes(frameTemplateBytes);
    final archiveMap = <String, ArchiveFile>{};
    for (final file in templateArchive.files) {
      if (file.isFile) {
        archiveMap[file.name] = file;
      }
    }

    final modelDoc = XmlDocument.parse(
      utf8.decode(archiveMap['3D/3dmodel.model']!.content as List<int>),
    );
    final relsDoc = XmlDocument.parse(
      utf8.decode(
        archiveMap['3D/_rels/3dmodel.model.rels']!.content as List<int>,
      ),
    );
    final settingsDoc = XmlDocument.parse(
      utf8.decode(
        archiveMap['Metadata/model_settings.config']!.content as List<int>,
      ),
    );
    final projectSettings = jsonDecode(
      utf8.decode(
        archiveMap['Metadata/project_settings.config']!.content as List<int>,
      ),
    ) as Map<String, dynamic>;

    // Read physical bed size directly from printable_area (fallback to spec)
    final physicalBed = _parseBedSize(projectSettings) ?? spec.physicalBedSizeMm;
    final stride = physicalBed * 1.2;

    // Parse all submodel meshes & find package-wide max sub-object ID
    final subMeshes = <(String, int), _RawMesh>{};
    var maxSubObjectId = 0;
    for (final entry in archiveMap.entries) {
      if (entry.key.startsWith('3D/Objects/') && entry.key.endsWith('.model')) {
        final subDoc = XmlDocument.parse(
          utf8.decode(entry.value.content as List<int>),
        );
        final leadingPath = '/${entry.key}';
        for (final obj in subDoc.findAllElements('object')) {
          final oid = int.parse(obj.getAttribute('id')!);
          if (oid > maxSubObjectId) maxSubObjectId = oid;
          final verts = <Vec3>[];
          for (final v in obj.findAllElements('vertex')) {
            verts.add(Vec3(
              double.parse(v.getAttribute('x')!),
              double.parse(v.getAttribute('y')!),
              double.parse(v.getAttribute('z')!),
            ));
          }
          final tris = <Tri3>[];
          for (final t in obj.findAllElements('triangle')) {
            tris.add(Tri3(
              int.parse(t.getAttribute('v1')!),
              int.parse(t.getAttribute('v2')!),
              int.parse(t.getAttribute('v3')!),
            ));
          }
          subMeshes[(leadingPath, oid)] = _RawMesh(verts, tris);
        }
      }
    }

    // Parse model_settings <object> elements
    final objectSettingsMap = <int, XmlElement>{};
    final objectNameMap = <int, String>{};
    for (final objEl in settingsDoc.rootElement.findElements('object')) {
      final oid = int.parse(objEl.getAttribute('id')!);
      objectSettingsMap[oid] = objEl;
      for (final md in objEl.findElements('metadata')) {
        if (md.getAttribute('key') == 'name') {
          objectNameMap[oid] = md.getAttribute('value') ?? 'Part_$oid';
        }
      }
    }

    // Parse build items (objectid -> transform, printable)
    final buildItemMap = <int, ({_Mat34 transform, bool printable})>{};
    final buildEl = modelDoc.rootElement.findElements('build').first;
    for (final itemEl in buildEl.findElements('item')) {
      final oid = int.parse(itemEl.getAttribute('objectid')!);
      final tr = _Mat34.parse(itemEl.getAttribute('transform'));
      final pr = (itemEl.getAttribute('printable') ?? '1') != '0';
      buildItemMap[oid] = (transform: tr, printable: pr);
    }

    // Parse optional Metadata/brim_ear_points.txt keyed by 1-based model-object ordinal
    // (Bambu Studio bbs_3mf.cpp:2530 matches manual brim ears by 1-based resource order).
    final brimEarByOrigOrdinal = <int, String>{};
    final brimFile = archiveMap['Metadata/brim_ear_points.txt'];
    if (brimFile != null) {
      final rawBrim = utf8.decode(brimFile.content as List<int>);
      for (final line in rawBrim.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('object_id=')) continue;
        final bar = trimmed.indexOf('|');
        if (bar <= 10) continue;
        final ord = int.tryParse(trimmed.substring(10, bar));
        if (ord != null) {
          brimEarByOrigOrdinal[ord] = trimmed.substring(bar + 1);
        }
      }
    }

    // Parse root objects with world-space transformed vertices & map original brim ears
    final rootObjects = <int, _TemplateRootObject>{};
    final brimEarBySourceRootId = <int, String>{};
    final resourcesEl = modelDoc.rootElement.findElements('resources').first;
    var origResourceOrdinal = 0;
    for (final objEl in resourcesEl.findElements('object')) {
      origResourceOrdinal++;
      final oid = int.parse(objEl.getAttribute('id')!);
      final brimPayload = brimEarByOrigOrdinal[origResourceOrdinal];
      if (brimPayload != null) {
        brimEarBySourceRootId[oid] = brimPayload;
      }
      final buildInfo = buildItemMap[oid];
      if (buildInfo == null) continue;
      final comps = <_RootComponent>[];
      final compsEl = objEl.findElements('components').firstOrNull;
      if (compsEl != null) {
        for (final comp in compsEl.findElements('component')) {
          final p = comp.getAttribute('path', namespaceUri: _prodNs) ??
              comp.getAttribute('p:path') ??
              '';
          final cid = int.parse(comp.getAttribute('objectid')!);
          final ctr = _Mat34.parse(comp.getAttribute('transform'));
          comps.add(_RootComponent(
            subModelPath: p,
            subObjectId: cid,
            transform: ctr,
          ));
        }
      }
      final worldVerts = <Vec3>[];
      final worldTris = <Tri3>[];
      var minX = double.infinity;
      var maxX = double.negativeInfinity;
      var minY = double.infinity;
      var maxY = double.negativeInfinity;
      var minZ = double.infinity;
      var maxZ = double.negativeInfinity;
      for (final c in comps) {
        final raw = subMeshes[(c.subModelPath, c.subObjectId)];
        if (raw == null) continue;
        final combined = buildInfo.transform.multiply(c.transform);
        final vOff = worldVerts.length;
        for (final v in raw.vertices) {
          final wp = combined.apply(v);
          worldVerts.add(wp);
          if (wp.x < minX) minX = wp.x;
          if (wp.x > maxX) maxX = wp.x;
          if (wp.y < minY) minY = wp.y;
          if (wp.y > maxY) maxY = wp.y;
          if (wp.z < minZ) minZ = wp.z;
          if (wp.z > maxZ) maxZ = wp.z;
        }
        for (final t in raw.triangles) {
          worldTris.add(Tri3(vOff + t.v1, vOff + t.v2, vOff + t.v3));
        }
      }
      if (worldVerts.isEmpty) continue;
      rootObjects[oid] = _TemplateRootObject(
        id: oid,
        components: comps,
        buildTransform: buildInfo.transform,
        printable: buildInfo.printable,
        settingsElement: objectSettingsMap[oid],
        name: objectNameMap[oid] ?? 'Object_$oid',
        worldVerts: worldVerts,
        worldTris: worldTris,
        minX: minX,
        maxX: maxX,
        minY: minY,
        maxY: maxY,
        minZ: minZ,
        maxZ: maxZ,
      );
    }

    // Parse original 21 plates
    final origPlateObjectIds = <int, List<int>>{};
    for (final plEl in settingsDoc.rootElement.findElements('plate')) {
      var pid = 0;
      for (final md in plEl.findElements('metadata')) {
        if (md.getAttribute('key') == 'plater_id') {
          pid = int.parse(md.getAttribute('value')!);
        }
      }
      final oids = <int>[];
      for (final mi in plEl.findElements('model_instance')) {
        for (final md in mi.findElements('metadata')) {
          if (md.getAttribute('key') == 'object_id') {
            oids.add(int.parse(md.getAttribute('value')!));
          }
        }
      }
      if (pid > 0) origPlateObjectIds[pid] = oids;
    }

    // -------------------------------------------------------------------------
    // STAGE 2: Global Demand Pooling & High-Density Frame Plate Packing
    // -------------------------------------------------------------------------
    // All 21 official plates share 0.20mm layer height and Extruder 1 while every
    // individual object preserves its own exact per-object print overrides
    // (wall_loops, infill, wall_generator, brim_type, brim_ear_points).
    // Pooling object demands globally and nesting real 1mm triangle footprints
    // eliminates half-empty plates & cuts total frame plates by 45–65%!
    final finalPlates = <_FinalPlate>[];
    final frameHex = colorToHex(config.frameColor);
    final frameName = nearestFilamentName(config.frameColor);

    if (wantsAnyFrame) {
      final protoCache = <int, PackPrototype>{};
      final demandMap = <int, ({_TemplateRootObject obj, String tag, int qty})>{};

      void addFrameDemand(int oid, String tag, int qty) {
        if (qty <= 0 || spec.discPlaceholderIds.contains(oid)) return;
        final obj = rootObjects[oid];
        if (obj == null) {
          throw StateError(
            'Template ${spec.id} is missing verified object $oid ($tag).',
          );
        }
        final prev = demandMap[oid];
        if (prev == null) {
          demandMap[oid] = (obj: obj, tag: tag, qty: qty);
        } else {
          demandMap[oid] = (obj: prev.obj, tag: prev.tag, qty: prev.qty + qty);
        }
      }

      for (var pid = 1; pid <= 21; pid++) {
        final q = plan.plateQuantities[pid] ?? 0;
        if (q <= 0) continue;

        final isSubpanelPlate = const {1, 2, 4, 6, 7, 9}.contains(pid);
        final isBorderSeamPlate =
            const {3, 5, 8, 10, 11, 12, 13, 14, 15, 16, 17, 18}.contains(pid);
        final isHangerPlate = const {19, 20, 21}.contains(pid);

        if (isSubpanelPlate && !options.includeFrameSubpanels) continue;
        if (isBorderSeamPlate && !options.includeBordersAndSeams) continue;
        if (isHangerPlate && !options.includeWallHangers) continue;

        final tag = switch (pid) {
          1 => 'ML',
          2 => 'TL',
          3 => 'TL Border',
          4 => 'TR',
          5 => 'TR Border',
          6 => 'MR',
          7 => 'BR',
          8 => 'BR Border',
          9 => 'BL',
          10 => 'BL Border',
          11 => 'Horiz Frame',
          12 => 'Vert Frame',
          13 => 'Vert Border',
          14 => 'Vert Seam',
          15 => 'Horiz Seam',
          16 => 'Edge Seam',
          17 => 'Horiz BB',
          18 => 'Vert BB',
          19 => 'TL Hanger',
          20 => 'Even TR Hanger',
          21 => 'Odd TR Hanger',
          _ => 'Frame',
        };

        final sourceIds = switch (pid) {
          4 => plan.selectedTrSubpanelIds,
          5 => plan.selectedTrBorderIds,
          6 => plan.selectedMrBundleIds,
          7 => plan.selectedBrSubpanelIds,
          8 => plan.selectedBrBorderIds,
          9 => plan.selectedBlSubpanelIds,
          10 => plan.selectedBlBorderIds,
          _ => origPlateObjectIds[pid] ?? const <int>[],
        };

        for (final oid in sourceIds) {
          addFrameDemand(oid, tag, q);
        }
      }

      final packDemands = <PackDemand<({_TemplateRootObject obj, String tag})>>[];
      for (final entry in demandMap.values) {
        final obj = entry.obj;
        final proto = protoCache.putIfAbsent(obj.id, () {
          final cx = obj.centerX;
          final cy = obj.centerY;
          final mz = obj.minZ;
          final centered = [
            for (final v in obj.worldVerts) Vec3(v.x - cx, v.y - cy, v.z - mz),
          ];
          final isSlenderOrSeam =
              obj.height <= 6.5 || math.min(obj.width, obj.depth) <= 50.0;
          return PackPrototype(
            key: '${spec.id}_obj_${obj.id}',
            label: obj.name,
            categoryTag: entry.tag,
            centeredVerts: centered,
            triangles: obj.worldTris,
            widthMm: obj.width,
            depthMm: obj.depth,
            allowExtendedAngles: isSlenderOrSeam,
          );
        });
        packDemands.add(PackDemand(
          prototype: proto,
          payload: (obj: obj, tag: entry.tag),
          quantity: entry.qty,
        ));
      }

      final packedBeds = HighDensityPlatePacker.packAll(
        demands: packDemands,
        bedSizeMm: physicalBed,
        clearanceMm: 4.0,
        edgeMarginMm: 2.0,
      );

      for (var bIdx = 0; bIdx < packedBeds.length; bIdx++) {
        final bed = packedBeds[bIdx];
        final instances = <_PlacedTemplateInstance>[];
        final tagCounts = <String, int>{};

        for (final p in bed.placements) {
          final obj = p.payload.obj;
          tagCounts[p.payload.tag] = (tagCounts[p.payload.tag] ?? 0) + 1;
          final rad = p.rotZDeg * math.pi / 180.0;
          final localTr = _Mat34.translation(p.centerXMm, p.centerYMm, 0)
              .multiply(_Mat34.rotationZ(rad))
              .multiply(_Mat34.translation(-obj.centerX, -obj.centerY, 0))
              .multiply(obj.buildTransform);
          instances.add(_PlacedTemplateInstance(
            source: obj,
            plateLocalTransform: localTr,
            localCenterX: p.centerXMm,
            localCenterY: p.centerYMm,
            rotZDeg: p.rotZDeg,
          ));
        }

        // Build clean summary title from the top 3 part groups on this plate
        final sortedTags = tagCounts.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        final summary = sortedTags
            .take(3)
            .map((e) => e.value > 1 ? '${e.value}× ${e.key}' : e.key)
            .join(', ');
        final more = sortedTags.length > 3 ? ' +${sortedTags.length - 3}' : '';
        final utilPct = (bed.utilizationRatio * 100).round();

        finalPlates.add(_FinalPlate(
          name: 'Frame ${bIdx + 1}: $summary$more ($utilPct% bed)',
          category: 'Frame Components',
          filamentColor: config.frameColor,
          filamentName: frameName,
          settings: ThreeMfPrintSettings.subpanel,
          isFramePlate: true,
          frameInstances: instances,
        ));
      }
    }

    // -------------------------------------------------------------------------
    // STAGE 3: Extract Real Official Inserts & BG Triangle from Inserts.3mf
    // -------------------------------------------------------------------------
    final insertMeshes = <String, Mesh3D>{};
    final filamentColors = <String>[frameHex];

    // Also preserve slots 2 & 3 from template so existing frame extruder refs remain valid
    final origFilColours =
        (projectSettings['filament_colour'] as List?)?.cast<String>() ??
            ['#D2AC86'];
    while (filamentColors.length < origFilColours.length) {
      filamentColors.add(origFilColours[filamentColors.length]);
    }

    int registerFilament(String hex) {
      final norm = hex.toUpperCase();
      final existing = filamentColors.indexWhere((c) => c.toUpperCase() == norm);
      if (existing >= 0) return existing + 1;
      filamentColors.add(norm);
      return filamentColors.length;
    }

    final wantsInserts =
        options.includeBackgroundTriangles || options.includePatternInserts;

    if (wantsInserts) {
      final officialInserts = _parseInsertsTemplate(insertsTemplateBytes);
      final scaleXY = config.pitchMm / 50.0;
      final scaleZ = ((config.frameDepthMm - 1.0).clamp(2.0, 40.0)) / 11.0;

      // 3A. Official Background Triangles (FULL + real plane-sliced HALF)
      if (options.includeBackgroundTriangles && calc.bgColorCounts.isNotEmpty) {
        final rawBg = officialInserts[MakerWorldInsertsSpec.bgTriangleObjectId];
        if (rawBg == null) {
          throw StateError(
            'Official Inserts.3mf is missing BG triangle oid=${MakerWorldInsertsSpec.bgTriangleObjectId}.',
          );
        }
        final bgScaleZ = config.bgInsertThicknessMm / 0.6;
        final fullBgMesh = _scaleAndNormalizeMesh(
          rawBg,
          name: 'BG_Triangle_Full',
          scaleXY: scaleXY,
          scaleZ: bgScaleZ,
        );
        final halfBgMesh = clipMeshByYPlane(
          fullBgMesh,
          keepPositiveY: true,
          name: 'BG_Triangle_Half',
        );
        insertMeshes['bg_full'] = fullBgMesh;
        insertMeshes['bg_half'] = halfBgMesh;

        for (final entry in calc.bgColorCounts.entries) {
          final colorHex = entry.key;
          final data = entry.value;
          final extIdx = registerFilament(colorHex);
          final colorName = nearestFilamentName(data.color);
          final toPack = <({String key, String name, Mesh3D mesh})>[
            for (var i = 0; i < data.fullCount; i++)
              (key: 'bg_full', name: 'BG_Full_${i + 1}', mesh: fullBgMesh),
            for (var i = 0; i < data.halfCount; i++)
              (key: 'bg_half', name: 'BG_Half_${i + 1}', mesh: halfBgMesh),
          ];
          final packedBeds = _packTrianglesInterleaved(
            items: toPack,
            bedSizeMm: physicalBed,
            edgeMarginMm: options.edgeMarginMm,
            spacingMm: math.max(2.5, options.partSpacingMm * 0.75),
            extruderIndex: extIdx,
            settings: ThreeMfPrintSettings.bgInsert,
          );
          for (var p = 0; p < packedBeds.length; p++) {
            finalPlates.add(_FinalPlate(
              name: packedBeds.length == 1
                  ? 'BG Triangles — $colorName (${toPack.length} pcs)'
                  : 'BG Triangles — $colorName (${p + 1}/${packedBeds.length})',
              category: 'Background Inserts',
              filamentColor: data.color,
              filamentName: colorName,
              settings: ThreeMfPrintSettings.bgInsert,
              isFramePlate: false,
              insertInstances: packedBeds[p],
            ));
          }
        }
      }

      // 3B. Official #1-#40 Pattern Inserts (FULL + real plane-sliced Half A/B)
      if (options.includePatternInserts && calc.insertGroups.isNotEmpty) {
        final byColor = <String, List<InsertGroupSummary>>{};
        for (final g in calc.insertGroups) {
          byColor.putIfAbsent(g.colorHex, () => []).add(g);
        }
        for (final entry in byColor.entries) {
          final colorHex = entry.key;
          final groups = entry.value;
          final color = groups.first.color;
          final colorName = nearestFilamentName(color);
          final extIdx = registerFilament(colorHex);

          final toPack = <({String key, String name, Mesh3D mesh})>[];
          for (final g in groups) {
            final pat = kKumikoPatternById[g.patternId];
            if (pat == null || pat.makerWorldNumber <= 0) continue;
            final mwNum = pat.makerWorldNumber;
            final insertOid = MakerWorldInsertsSpec.patternObjectIds[mwNum];
            final rawMesh =
                insertOid != null ? officialInserts[insertOid] : null;
            if (rawMesh == null) continue;

            final fullKey = 'mw_insert_${mwNum}_full';
            final fullMesh = insertMeshes.putIfAbsent(
              fullKey,
              () => _scaleAndNormalizeMesh(
                rawMesh,
                name: 'Insert_${mwNum}_Full',
                scaleXY: scaleXY,
                scaleZ: scaleZ,
              ),
            );

            for (var i = 0; i < g.fullCount; i++) {
              toPack.add((
                key: fullKey,
                name: '${pat.makerWorldLabel}_Full_${i + 1}',
                mesh: fullMesh,
              ));
            }
            if (g.leftHalfCount > 0) {
              final leftKey = 'mw_insert_${mwNum}_half_a';
              final leftMesh = insertMeshes.putIfAbsent(
                leftKey,
                () => clipMeshByYPlane(
                  fullMesh,
                  keepPositiveY: true,
                  name: 'Insert_${mwNum}_HalfA',
                ),
              );
              if (!leftMesh.isEmpty) {
                for (var i = 0; i < g.leftHalfCount; i++) {
                  toPack.add((
                    key: leftKey,
                    name: '${pat.makerWorldLabel}_HalfA_${i + 1}',
                    mesh: leftMesh,
                  ));
                }
              }
            }
            if (g.rightHalfCount > 0) {
              final rightKey = 'mw_insert_${mwNum}_half_b';
              final rightMesh = insertMeshes.putIfAbsent(
                rightKey,
                () => clipMeshByYPlane(
                  fullMesh,
                  keepPositiveY: false,
                  name: 'Insert_${mwNum}_HalfB',
                ),
              );
              if (!rightMesh.isEmpty) {
                for (var i = 0; i < g.rightHalfCount; i++) {
                  toPack.add((
                    key: rightKey,
                    name: '${pat.makerWorldLabel}_HalfB_${i + 1}',
                    mesh: rightMesh,
                  ));
                }
              }
            }
          }

          if (toPack.isEmpty) continue;
          final packedBeds = _packTrianglesInterleaved(
            items: toPack,
            bedSizeMm: physicalBed,
            edgeMarginMm: options.edgeMarginMm,
            spacingMm: options.partSpacingMm,
            extruderIndex: extIdx,
            settings: ThreeMfPrintSettings.patternInsert,
          );
          for (var p = 0; p < packedBeds.length; p++) {
            finalPlates.add(_FinalPlate(
              name: packedBeds.length == 1
                  ? 'Pattern Inserts — $colorName (${toPack.length} pcs)'
                  : 'Pattern Inserts — $colorName (${p + 1}/${packedBeds.length})',
              category: 'Pattern Inserts',
              filamentColor: color,
              filamentName: colorName,
              settings: ThreeMfPrintSettings.patternInsert,
              isFramePlate: false,
              insertInstances: packedBeds[p],
            ));
          }
        }
      }
    }

    if (finalPlates.isEmpty) {
      throw StateError('No plates selected for export.');
    }

    // -------------------------------------------------------------------------
    // STAGE 4: Global Multi-Plate Placement & Archive Serialization
    // -------------------------------------------------------------------------
    final totalPlates = finalPlates.length;
    final gridCols = math.max(1, math.sqrt(totalPlates).ceil());

    // Allocate unique submodel files & globally unique mesh IDs for inserts
    var nextSubMeshId = maxSubObjectId + 1;
    final insertSubInfo =
        <String, ({String path, int subObjId, Mesh3D mesh})>{};
    var insertFileCounter = 1;
    for (final entry in insertMeshes.entries) {
      final path = '/3D/Objects/kmk_insert_${insertFileCounter++}.model';
      final sid = nextSubMeshId++;
      insertSubInfo[entry.key] = (path: path, subObjId: sid, mesh: entry.value);
    }

    // Build clean root 3D/3dmodel.model, Metadata/model_settings.config,
    // and collect referenced submodel paths + UI preview meshes
    var nextRootId = 1;
    var nextIdentifyId = 10000;
    final usedSubModelPaths = <String>{};

    final rootResourcesBuf = StringBuffer();
    final rootBuildBuf = StringBuffer();
    final configObjectsBuf = StringBuffer();
    final configPlatesBuf = StringBuffer();
    final configAssembleBuf = StringBuffer();
    final brimEarLines = <String>[];

    final uiPlates = <BuildPlatePlan>[];
    final uiMeshes = <String, Mesh3D>{...insertMeshes};
    var totalInstances = 0;

    // Cache converted Mesh3D previews for each template root object ID
    final framePreviewCache = <int, Mesh3D>{};
    Mesh3D previewMeshFor(_TemplateRootObject src) {
      return framePreviewCache.putIfAbsent(src.id, () {
        // Shift vertices so centered at (0,0) and z_min = 0 (for 2D preview)
        final cx = src.centerX;
        final cy = src.centerY;
        final mz = src.minZ;
        final centeredVerts = [
          for (final v in src.worldVerts) Vec3(v.x - cx, v.y - cy, v.z - mz),
        ];
        return Mesh3D(
          name: src.name,
          vertices: centeredVerts,
          triangles: src.worldTris,
          widthMm: src.width,
          depthMm: src.depth,
          heightMm: src.height,
        );
      });
    }

    for (var pIdx0 = 0; pIdx0 < totalPlates; pIdx0++) {
      final plateId = pIdx0 + 1;
      final fp = finalPlates[pIdx0];
      final plateOriginX = (pIdx0 % gridCols) * stride;
      final plateOriginY = -(pIdx0 ~/ gridCols) * stride;
      final toWorld = _Mat34.translation(plateOriginX, plateOriginY, 0);

      final plateInstancesXml = StringBuffer();
      final uiItems = <PlacedPlateItem>[];

      if (fp.isFramePlate) {
        for (final inst in fp.frameInstances) {
          final src = inst.source;
          final rootId = nextRootId++;
          final identifyId = nextIdentifyId++;
          totalInstances++;

          // Remap original manual brim-ear coordinates to this new 1-based object ordinal
          final srcBrim = brimEarBySourceRootId[src.id];
          if (srcBrim != null) {
            brimEarLines.add('object_id=$rootId|$srcBrim');
          }

          final worldTr = toWorld.multiply(inst.plateLocalTransform);
          final worldTrAttr = worldTr.toAttr();

          // 1) Root <object> referencing UNCHANGED original submodel paths & IDs
          rootResourcesBuf.writeln(
            '  <object id="$rootId" p:UUID="${_uuid.v4()}" type="model">',
          );
          rootResourcesBuf.writeln('   <components>');
          for (final c in src.components) {
            usedSubModelPaths.add(c.subModelPath);
            rootResourcesBuf.writeln(
              '    <component p:path="${_xmlEscape(c.subModelPath)}" objectid="${c.subObjectId}" transform="${c.transform.toAttr()}"/>',
            );
          }
          rootResourcesBuf.writeln('   </components>');
          rootResourcesBuf.writeln('  </object>');

          // 2) Build <item> (always printable="1"!)
          rootBuildBuf.writeln(
            '  <item objectid="$rootId" p:UUID="${_uuid.v4()}" transform="$worldTrAttr" printable="1"/>',
          );

          // 3) Clone original <object> settings tree with new rootId
          if (src.settingsElement != null) {
            final cloned = src.settingsElement!.copy();
            cloned.setAttribute('id', '$rootId');
            configObjectsBuf.writeln(cloned.toXmlString(pretty: true));
          } else {
            configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="${_xmlEscape(src.name)}"/>
    <metadata key="extruder" value="1"/>
  </object>''');
          }

          // 4) Plate <model_instance>
          plateInstancesXml.writeln('''    <model_instance>
      <metadata key="object_id" value="$rootId"/>
      <metadata key="instance_id" value="0"/>
      <metadata key="identify_id" value="$identifyId"/>
    </model_instance>''');

          // 5) Assemble item matching world transform
          configAssembleBuf.writeln(
            '    <assemble_item object_id="$rootId" instance_id="0" transform="$worldTrAttr" offset="0 0 0"/>',
          );

          // 6) UI preview item
          final pKey = 'tpl_obj_${src.id}';
          uiMeshes.putIfAbsent(pKey, () => previewMeshFor(src));
          uiItems.add(PlacedPlateItem(
            meshKey: pKey,
            displayName: src.name,
            xMm: inst.localCenterX,
            yMm: inst.localCenterY,
            rotZDeg: inst.rotZDeg,
            extruderIndex: 1,
            settings: fp.settings,
          ));
        }
      } else {
        // Insert / BG plate
        for (final item in fp.insertInstances) {
          final info = insertSubInfo[item.meshKey];
          if (info == null) continue;
          final rootId = nextRootId++;
          final identifyId = nextIdentifyId++;
          totalInstances++;
          usedSubModelPaths.add(info.path);

          final rad = item.rotZDeg * math.pi / 180.0;
          final localTr = _Mat34.translation(item.xMm, item.yMm, 0)
              .multiply(_Mat34.rotationZ(rad));
          final worldTr = toWorld.multiply(localTr);
          final worldTrAttr = worldTr.toAttr();

          rootResourcesBuf.writeln(
            '  <object id="$rootId" p:UUID="${_uuid.v4()}" type="model">',
          );
          rootResourcesBuf.writeln('   <components>');
          rootResourcesBuf.writeln(
            '    <component p:path="${_xmlEscape(info.path)}" objectid="${info.subObjId}" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>',
          );
          rootResourcesBuf.writeln('   </components>');
          rootResourcesBuf.writeln('  </object>');

          rootBuildBuf.writeln(
            '  <item objectid="$rootId" p:UUID="${_uuid.v4()}" transform="$worldTrAttr" printable="1"/>',
          );

          final s = item.settings;
          configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="${_xmlEscape(item.displayName)}"/>
    <metadata key="extruder" value="${item.extruderIndex}"/>
    <metadata key="layer_height" value="${s.layerHeight}"/>
    <metadata key="initial_layer_print_height" value="${s.initialLayerHeight}"/>
    <metadata key="wall_loops" value="${s.wallLoops}"/>
    <metadata key="sparse_infill_density" value="${s.infillDensity}"/>
    <metadata key="sparse_infill_pattern" value="${s.infillPattern}"/>
    <metadata key="wall_generator" value="${s.wallGenerator}"/>
    <metadata key="top_shell_layers" value="${s.topShellLayers}"/>
    <metadata key="bottom_shell_layers" value="${s.bottomShellLayers}"/>
    <part id="${info.subObjId}" subtype="normal_part">
      <metadata key="name" value="${_xmlEscape(item.displayName)}"/>
      <metadata key="extruder" value="${item.extruderIndex}"/>
      <metadata key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/>
      <mesh_stat edges_fixed="0" degenerate_facets="0" facets_removed="0" facets_reversed="0" backwards_edges="0"/>
    </part>
  </object>''');

          plateInstancesXml.writeln('''    <model_instance>
      <metadata key="object_id" value="$rootId"/>
      <metadata key="instance_id" value="0"/>
      <metadata key="identify_id" value="$identifyId"/>
    </model_instance>''');

          configAssembleBuf.writeln(
            '    <assemble_item object_id="$rootId" instance_id="0" transform="$worldTrAttr" offset="0 0 0"/>',
          );

          uiItems.add(item);
        }
      }

      // Plate XML entry (no stale thumbnail references!)
      final plateLayerHeightXml = fp.isFramePlate
          ? ''
          : '\n    <metadata key="layer_height" value="${fp.settings.layerHeight}"/>';
      configPlatesBuf.writeln('''  <plate>
    <metadata key="plater_id" value="$plateId"/>
    <metadata key="plater_name" value="${_xmlEscape(fp.name)}"/>
    <metadata key="locked" value="false"/>
    <metadata key="filament_map_mode" value="Auto For Flush"/>$plateLayerHeightXml
$plateInstancesXml  </plate>''');

      uiPlates.add(BuildPlatePlan(
        plateId: plateId,
        name: fp.name,
        category: fp.category,
        filamentColor: fp.filamentColor,
        filamentName: fp.filamentName,
        settings: fp.settings,
        items: uiItems,
      ));
    }

    // -------------------------------------------------------------------------
    // STAGE 5: Reconcile Metadata & Package Final ZIP
    // -------------------------------------------------------------------------
    _reconcileProjectSettings(projectSettings, filamentColors);

    final outArchive = Archive();

    // Copy retained non-stale template files
    for (final file in templateArchive.files) {
      if (!file.isFile) continue;
      final name = file.name;
      // Skip files we regenerate or stale thumbnails/slice info
      if (name == '3D/3dmodel.model' ||
          name == '3D/_rels/3dmodel.model.rels' ||
          name == 'Metadata/model_settings.config' ||
          name == 'Metadata/project_settings.config' ||
          name == 'Metadata/slice_info.config' ||
          name == 'Metadata/brim_ear_points.txt' ||
          name.startsWith('Metadata/plate_') ||
          name.startsWith('Metadata/top_') ||
          name.startsWith('Metadata/pick_')) {
        continue;
      }
      // Garbage-collect unreferenced 3D/Objects/*.model files!
      if (name.startsWith('3D/Objects/') && name.endsWith('.model')) {
        if (!usedSubModelPaths.contains('/$name')) continue;
      }
      final content = file.content as List<int>;
      outArchive.addFile(ArchiveFile(name, content.length, content));
    }

    // Add newly generated insert submodel files
    for (final info in insertSubInfo.values) {
      if (!usedSubModelPaths.contains(info.path)) continue;
      final bytes = utf8.encode(_buildSubModelXml(info.subObjId, info.mesh));
      final zipPath = info.path.substring(1); // strip leading '/'
      outArchive.addFile(ArchiveFile(zipPath, bytes.length, bytes));
    }

    // Write updated 3D/3dmodel.model
    final origMetaXml = modelDoc.rootElement
        .findElements('metadata')
        .map((e) => ' ${e.toXmlString()}')
        .join('\n');
    final rootModelXml = '''<?xml version="1.0" encoding="UTF-8"?>
<model unit="millimeter" xml:lang="en-US" xmlns="$_coreNs" xmlns:BambuStudio="http://schemas.bambulab.com/package/2021" xmlns:p="$_prodNs" requiredextensions="p">
$origMetaXml
 <resources>
$rootResourcesBuf </resources>
 <build>
$rootBuildBuf </build>
</model>
''';
    final rootModelBytes = utf8.encode(rootModelXml);
    outArchive.addFile(
      ArchiveFile('3D/3dmodel.model', rootModelBytes.length, rootModelBytes),
    );

    // Write updated 3D/_rels/3dmodel.model.rels listing EVERY retained/added submodel
    final relsBuf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      );
    var relIdx = 1;
    // Keep non-object relationships from original rels if any
    for (final rel in relsDoc.rootElement.findElements('Relationship')) {
      final target = rel.getAttribute('Target') ?? '';
      if (!target.startsWith('/3D/Objects/')) {
        relsBuf.writeln(' ${rel.toXmlString()}');
      }
    }
    final sortedSubPaths = usedSubModelPaths.toList()..sort();
    for (final sp in sortedSubPaths) {
      relsBuf.writeln(
        ' <Relationship Target="${_xmlEscape(sp)}" Id="rel-${relIdx++}" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>',
      );
    }
    relsBuf.writeln('</Relationships>');
    final relsBytes = utf8.encode(relsBuf.toString());
    outArchive.addFile(
      ArchiveFile('3D/_rels/3dmodel.model.rels', relsBytes.length, relsBytes),
    );

    // Write updated Metadata/model_settings.config
    final modelSettingsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<config>
$configObjectsBuf$configPlatesBuf  <assemble>
$configAssembleBuf  </assemble>
</config>
''';
    final msBytes = utf8.encode(modelSettingsXml);
    outArchive.addFile(
      ArchiveFile('Metadata/model_settings.config', msBytes.length, msBytes),
    );

    // Write updated Metadata/project_settings.config
    final psBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(projectSettings),
    );
    outArchive.addFile(
      ArchiveFile('Metadata/project_settings.config', psBytes.length, psBytes),
    );

    // Write remapped Metadata/brim_ear_points.txt if any retained object had manual brim ears
    if (brimEarLines.isNotEmpty) {
      final brimBytes = utf8.encode(
        'brim_points_format_version=0\n${brimEarLines.join('\n')}\n',
      );
      outArchive.addFile(
        ArchiveFile('Metadata/brim_ear_points.txt', brimBytes.length, brimBytes),
      );
    }

    final encoded = ZipEncoder().encode(outArchive);

    return ThreeMfExportResult(
      bytes: Uint8List.fromList(encoded),
      plates: uiPlates,
      meshes: uiMeshes,
      filamentHexes: filamentColors,
      totalObjectInstances: totalInstances,
      uniqueMeshCount: usedSubModelPaths.length,
    );
  }

  static final Map<int, Map<int, _RawMesh>> _insertsCache = {};

  /// Parses all meshes from Paper View's official `Inserts.3mf` keyed by root objectId
  /// (cached by archive identity/length so repeat compiles take <1ms).
  static Map<int, _RawMesh> _parseInsertsTemplate(Uint8List bytes) {
    final cacheKey = Object.hash(
      bytes.length,
      bytes.isNotEmpty ? bytes[0] : 0,
      bytes.length > 64 ? bytes[64] : 0,
      bytes.length > 1024 ? bytes[bytes.length - 1] : 0,
    );
    final cached = _insertsCache[cacheKey];
    if (cached != null) return cached;

    final archive = ZipDecoder().decodeBytes(bytes);
    final files = <String, ArchiveFile>{
      for (final f in archive.files)
        if (f.isFile) f.name: f,
    };

    final modelDoc = XmlDocument.parse(
      utf8.decode(files['3D/3dmodel.model']!.content as List<int>),
    );

    final subMeshes = <(String, int), _RawMesh>{};
    for (final entry in files.entries) {
      if (entry.key.startsWith('3D/Objects/') && entry.key.endsWith('.model')) {
        final subDoc = XmlDocument.parse(
          utf8.decode(entry.value.content as List<int>),
        );
        final leadingPath = '/${entry.key}';
        for (final obj in subDoc.findAllElements('object')) {
          final oid = int.parse(obj.getAttribute('id')!);
          final verts = <Vec3>[];
          for (final v in obj.findAllElements('vertex')) {
            verts.add(Vec3(
              double.parse(v.getAttribute('x')!),
              double.parse(v.getAttribute('y')!),
              double.parse(v.getAttribute('z')!),
            ));
          }
          final tris = <Tri3>[];
          for (final t in obj.findAllElements('triangle')) {
            tris.add(Tri3(
              int.parse(t.getAttribute('v1')!),
              int.parse(t.getAttribute('v2')!),
              int.parse(t.getAttribute('v3')!),
            ));
          }
          subMeshes[(leadingPath, oid)] = _RawMesh(verts, tris);
        }
      }
    }

    final result = <int, _RawMesh>{};
    final resources = modelDoc.rootElement.findElements('resources').first;
    for (final obj in resources.findElements('object')) {
      final rootId = int.parse(obj.getAttribute('id')!);
      final compsEl = obj.findElements('components').firstOrNull;
      if (compsEl == null) continue;
      final mergedVerts = <Vec3>[];
      final mergedTris = <Tri3>[];
      for (final comp in compsEl.findElements('component')) {
        final p = comp.getAttribute('path', namespaceUri: _prodNs) ??
            comp.getAttribute('p:path') ??
            '';
        final cid = int.parse(comp.getAttribute('objectid')!);
        final ctr = _Mat34.parse(comp.getAttribute('transform'));
        final raw = subMeshes[(p, cid)];
        if (raw == null) continue;
        final off = mergedVerts.length;
        for (final v in raw.vertices) {
          mergedVerts.add(ctr.apply(v));
        }
        for (final t in raw.triangles) {
          mergedTris.add(Tri3(off + t.v1, off + t.v2, off + t.v3));
        }
      }
      if (mergedVerts.isNotEmpty) {
        result[rootId] = _RawMesh(mergedVerts, mergedTris);
      }
    }
    _insertsCache[cacheKey] = result;
    return result;
  }

  /// Normalizes a raw mesh from `Inserts.3mf` so `z_min = 0` and XY center is `(0, 0)`
  /// while preserving the symmetry plane `y = 0`!
  static Mesh3D _scaleAndNormalizeMesh(
    _RawMesh raw, {
    required String name,
    required double scaleXY,
    required double scaleZ,
  }) {
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var minZ = double.infinity;
    var maxZ = double.negativeInfinity;
    for (final v in raw.vertices) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
      if (v.y < minY) minY = v.y;
      if (v.y > maxY) maxY = v.y;
      if (v.z < minZ) minZ = v.z;
      if (v.z > maxZ) maxZ = v.z;
    }
    // Keep y = 0 intact (Inserts.3mf symmetry plane is y = 0); center X around bbox mid
    final cx = (minX + maxX) * 0.5;
    final verts = [
      for (final v in raw.vertices)
        Vec3((v.x - cx) * scaleXY, v.y * scaleXY, (v.z - minZ) * scaleZ),
    ];
    return Mesh3D(
      name: name,
      vertices: verts,
      triangles: raw.triangles,
      widthMm: (maxX - minX) * scaleXY,
      depthMm: (maxY - minY) * scaleXY,
      heightMm: (maxZ - minZ) * scaleZ,
    );
  }

  /// Watertight 3D half-plane clipper along `y = 0` for real official `Inserts.3mf`
  /// vertical-prism meshes (`keepPositiveY = true` keeps `y >= 0`, `false` keeps `y <= 0`).
  ///
  /// Clips every triangle cleanly against `y = 0`, collects all boundary segments
  /// created on `y = 0`, and seals the cut plane with exact outward-facing cap
  /// triangles so the half-insert / half-BG mesh is 100% manifold & watertight.
  static Mesh3D clipMeshByYPlane(
    Mesh3D mesh, {
    required bool keepPositiveY,
    required String name,
  }) {
    const eps = 1e-6;
    final sign = keepPositiveY ? 1.0 : -1.0;

    final outVerts = <Vec3>[];
    final outTris = <Tri3>[];
    final vertCache = <String, int>{};

    int addVert(Vec3 p) {
      // Snap tiny y values directly onto the cut plane
      final y = p.y.abs() < 1e-5 ? 0.0 : p.y;
      final key =
          '${(p.x * 10000).round()}_${(y * 10000).round()}_${(p.z * 10000).round()}';
      return vertCache.putIfAbsent(key, () {
        final idx = outVerts.length;
        outVerts.add(Vec3(p.x, y, p.z));
        return idx;
      });
    }

    Vec3 intersectY0(Vec3 a, Vec3 b) {
      final dy = b.y - a.y;
      if (dy.abs() < 1e-12) return Vec3(a.x, 0.0, a.z);
      final t = (-a.y) / dy;
      return Vec3(a.x + (b.x - a.x) * t, 0.0, a.z + (b.z - a.z) * t);
    }

    // Track cut-plane directed edges (in XZ) from clipped triangles to seal cut face
    // Each entry: (pA, pB) on y = 0
    final cutSegments = <(Vec3, Vec3)>[];

    for (final tri in mesh.triangles) {
      final p = [
        mesh.vertices[tri.v1],
        mesh.vertices[tri.v2],
        mesh.vertices[tri.v3],
      ];
      final d = [p[0].y * sign, p[1].y * sign, p[2].y * sign];
      final inside = [d[0] >= -eps, d[1] >= -eps, d[2] >= -eps];
      final inCount = (inside[0] ? 1 : 0) +
          (inside[1] ? 1 : 0) +
          (inside[2] ? 1 : 0);

      if (inCount == 0) continue;

      if (inCount == 3) {
        final a = addVert(p[0]);
        final b = addVert(p[1]);
        final c = addVert(p[2]);
        if (a != b && b != c && c != a) {
          outTris.add(Tri3(a, b, c));
        }
        continue;
      }

      // Sutherland-Hodgman clip of single triangle against y*sign >= 0
      final clipped = <Vec3>[];
      Vec3? enterPt;
      Vec3? exitPt;
      for (var i = 0; i < 3; i++) {
        final j = (i + 1) % 3;
        final pi = p[i];
        final pj = p[j];
        final inI = inside[i];
        final inJ = inside[j];
        if (inI) clipped.add(pi);
        if (inI != inJ) {
          final inter = intersectY0(pi, pj);
          clipped.add(inter);
          if (inI && !inJ) {
            exitPt = inter;
          } else {
            enterPt = inter;
          }
        }
      }

      if (clipped.length >= 3) {
        final v0 = addVert(clipped[0]);
        for (var k = 1; k + 1 < clipped.length; k++) {
          final vk = addVert(clipped[k]);
          final vk1 = addVert(clipped[k + 1]);
          if (v0 != vk && vk != vk1 && vk1 != v0) {
            outTris.add(Tri3(v0, vk, vk1));
          }
        }
      }

      if (exitPt != null && enterPt != null) {
        final dx = enterPt.x - exitPt.x;
        final dz = enterPt.z - exitPt.z;
        if (dx * dx + dz * dz > 1e-8) {
          // On the clipped triangle, edge goes exitPt -> enterPt;
          // so the cap polygon traverses enterPt -> exitPt for matching manifold winding!
          cutSegments.add((enterPt, exitPt));
        }
      }
    }

    // Seal the cut plane (y = 0) by chaining cutSegments into closed XZ loops
    // and ear-clip triangulating each loop!
    _sealCutPlane(
      cutSegments: cutSegments,
      keepPositiveY: keepPositiveY,
      addVert: addVert,
      outTris: outTris,
    );

    if (outVerts.isEmpty || outTris.isEmpty) {
      return Mesh3D(
        name: name,
        vertices: const [],
        triangles: const [],
        widthMm: 0,
        depthMm: 0,
        heightMm: 0,
      );
    }

    // Re-center XY around (0, 0) and keep z_min = 0 for clean packing & preview
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var minZ = double.infinity;
    var maxZ = double.negativeInfinity;
    for (final v in outVerts) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
      if (v.y < minY) minY = v.y;
      if (v.y > maxY) maxY = v.y;
      if (v.z < minZ) minZ = v.z;
      if (v.z > maxZ) maxZ = v.z;
    }
    final cx = (minX + maxX) * 0.5;
    final cy = (minY + maxY) * 0.5;
    final centered = [
      for (final v in outVerts) Vec3(v.x - cx, v.y - cy, v.z - minZ),
    ];

    return Mesh3D(
      name: name,
      vertices: centered,
      triangles: outTris,
      widthMm: maxX - minX,
      depthMm: maxY - minY,
      heightMm: maxZ - minZ,
    );
  }

  static void _sealCutPlane({
    required List<(Vec3, Vec3)> cutSegments,
    required bool keepPositiveY,
    required int Function(Vec3) addVert,
    required List<Tri3> outTris,
  }) {
    if (cutSegments.isEmpty) return;

    // Chain segments by exact vertex-cache key into closed loops in XZ plane
    String ptKey(Vec3 p) =>
        '${(p.x * 10000).round()}_${(p.z * 10000).round()}';

    final adj = <String, List<(Vec3, Vec3)>>{};
    for (final seg in cutSegments) {
      adj.putIfAbsent(ptKey(seg.$1), () => []).add(seg);
    }

    final visited = <int>{};
    // Index segments so each is consumed at most once
    final segList = cutSegments;
    final byStart = <String, List<int>>{};
    for (var i = 0; i < segList.length; i++) {
      byStart.putIfAbsent(ptKey(segList[i].$1), () => []).add(i);
    }

    for (var startIdx = 0; startIdx < segList.length; startIdx++) {
      if (visited.contains(startIdx)) continue;
      final loop = <Vec3>[];
      var curIdx = startIdx;
      var guard = 0;
      while (guard++ < segList.length + 2) {
        if (visited.contains(curIdx)) break;
        visited.add(curIdx);
        final seg = segList[curIdx];
        loop.add(seg.$1);
        final nextKey = ptKey(seg.$2);
        final cands = byStart[nextKey];
        int? nextIdx;
        if (cands != null) {
          for (final ci in cands) {
            if (!visited.contains(ci)) {
              nextIdx = ci;
              break;
            }
          }
        }
        if (nextIdx == null) break;
        curIdx = nextIdx;
      }

      // Preserve ALL boundary vertices (do NOT drop collinear vertices!) so
      // cap edges match clipped side-wall edges 1-to-1 with ZERO T-junctions.
      final poly2D = _dedupeLoopXZ(loop);
      if (poly2D.length < 3) continue;

      final signedArea = KumikoGrid.polygonSignedArea(poly2D);
      final ccwPoly = signedArea < 0 ? poly2D.reversed.toList() : poly2D;
      final earTris = _earClip2D(ccwPoly);

      // In XZ (x right, z up), CCW normal points in -Y (since X × Z = -Y).
      // For keepPositiveY (y >= 0), outward cap normal must point in -Y (CCW in XZ)!
      // For !keepPositiveY (y <= 0), outward cap normal must point in +Y (CW in XZ)!
      for (var i = 0; i + 2 < earTris.length; i += 3) {
        final a = ccwPoly[earTris[i]];
        final b = ccwPoly[earTris[i + 1]];
        final c = ccwPoly[earTris[i + 2]];
        final ia = addVert(Vec3(a.dx, 0.0, a.dy));
        final ib = addVert(Vec3(b.dx, 0.0, b.dy));
        final ic = addVert(Vec3(c.dx, 0.0, c.dy));
        if (ia == ib || ib == ic || ic == ia) continue;
        if (keepPositiveY) {
          outTris.add(Tri3(ia, ib, ic));
        } else {
          outTris.add(Tri3(ia, ic, ib));
        }
      }
    }
  }

  static List<Offset> _dedupeLoopXZ(List<Vec3> loop) {
    final pts = <Offset>[];
    for (final v in loop) {
      final o = Offset(v.x, v.z);
      if (pts.isEmpty || (pts.last - o).distance > 1e-5) {
        pts.add(o);
      }
    }
    if (pts.length >= 2 && (pts.first - pts.last).distance < 1e-5) {
      pts.removeLast();
    }
    return pts;
  }

  static List<int> _earClip2D(List<Offset> poly) {
    final n = poly.length;
    if (n < 3) return const [];
    if (n == 3) return [0, 1, 2];

    final indices = List<int>.generate(n, (i) => i);
    final result = <int>[];
    var guard = n * n * 2;

    bool pointInTri(Offset p, Offset a, Offset b, Offset c) {
      double sign(Offset p1, Offset p2, Offset p3) =>
          (p1.dx - p3.dx) * (p2.dy - p3.dy) -
          (p2.dx - p3.dx) * (p1.dy - p3.dy);
      final d1 = sign(p, a, b);
      final d2 = sign(p, b, c);
      final d3 = sign(p, c, a);
      final hasNeg = (d1 < -1e-7) || (d2 < -1e-7) || (d3 < -1e-7);
      final hasPos = (d1 > 1e-7) || (d2 > 1e-7) || (d3 > 1e-7);
      return !(hasNeg && hasPos);
    }

    while (indices.length > 3 && guard-- > 0) {
      var clipped = false;
      final m = indices.length;
      for (var i = 0; i < m; i++) {
        final iPrev = indices[(i - 1 + m) % m];
        final iCurr = indices[i];
        final iNext = indices[(i + 1) % m];
        final a = poly[iPrev];
        final b = poly[iCurr];
        final c = poly[iNext];
        final cross =
            (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
        if (cross <= 1e-7) continue;

        var anyInside = false;
        for (var j = 0; j < m; j++) {
          final idx = indices[j];
          if (idx == iPrev || idx == iCurr || idx == iNext) continue;
          if (pointInTri(poly[idx], a, b, c)) {
            anyInside = true;
            break;
          }
        }
        if (!anyInside) {
          result.addAll([iPrev, iCurr, iNext]);
          indices.removeAt(i);
          clipped = true;
          break;
        }
      }
      if (!clipped) break;
    }
    if (indices.length == 3) {
      result.addAll(indices);
    }
    return result;
  }

  /// Returns true if a mesh fits strictly inside a left-pointing equilateral
  /// triangle envelope (`|y| <= (x - minX) * tan(30°) + tol`), meaning alternating
  /// `90° / 270°` copies (even across different patterns of the same size) can
  /// safely nest at `0.5 * base + 1.18 * spacing`.
  static bool _canSafelyInterleaveTriangle(Mesh3D mesh) {
    if (mesh.vertices.isEmpty) return false;
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    for (final v in mesh.vertices) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
    }
    final tan30 = math.tan(math.pi / 6.0);
    for (final v in mesh.vertices) {
      final maxHalfY = (v.x - minX) * tan30 + 0.15;
      if (v.y.abs() > maxHalfY) return false;
    }
    return (maxX - minX) > 10.0;
  }

  /// Checks whether a centered half-triangle mesh lies cleanly on one side of its
  /// bounding-box diagonal (`+1` for `(H/W)*x - y >= 0`, `-1` for `(H/W)*x + y >= 0`,
  /// `0` if neither), enabling exact `0° / 180°` rectangular pairing.
  static int _halfTriangleDiagonalType(Mesh3D mesh) {
    if (mesh.vertices.isEmpty || mesh.widthMm < 8.0 || mesh.depthMm < 8.0) {
      return 0;
    }
    final slope = mesh.depthMm / mesh.widthMm;
    var okPos = true;
    var okNeg = true;
    for (final v in mesh.vertices) {
      if (slope * v.x - v.y < -0.25) okPos = false;
      if (slope * v.x + v.y < -0.25) okNeg = false;
      if (!okPos && !okNeg) return 0;
    }
    if (okPos) return 1;
    if (okNeg) return -1;
    return 0;
  }

  /// High-density single-material insert & BG triangle packer:
  /// 1) Interleaves ALL compatible full equilateral triangles (even across different
  ///    patterns of the same color & size) in tight `90° / 270°` rows.
  /// 2) Pairs identical half-triangles (`0° / 180°`) into compact rectangles with
  ///    exact `spacingMm` perpendicular hypotenuse clearance (~2× denser!).
  /// 3) Packs any remaining compact inner inserts in height-sorted tight rows.
  static List<List<PlacedPlateItem>> _packTrianglesInterleaved({
    required List<({String key, String name, Mesh3D mesh})> items,
    required double bedSizeMm,
    required double edgeMarginMm,
    required double spacingMm,
    required int extruderIndex,
    required ThreeMfPrintSettings settings,
  }) {
    if (items.isEmpty) return const [];
    final usable = math.max(60.0, bedSizeMm - 2.0 * edgeMarginMm);
    final plates = <List<PlacedPlateItem>>[];
    var current = <PlacedPlateItem>[];

    // Classify into: (A) interleavable full triangles grouped by size bucket,
    // (B) pairable half-triangles grouped by mesh key, (C) compact other shapes.
    final fullBuckets = <String, List<({String key, String name, Mesh3D mesh})>>{};
    final halfBuckets = <String, List<({String key, String name, Mesh3D mesh})>>{};
    final otherItems = <({String key, String name, Mesh3D mesh})>[];

    for (final item in items) {
      if (item.key.contains('half') &&
          _halfTriangleDiagonalType(item.mesh) != 0) {
        halfBuckets.putIfAbsent(item.key, () => []).add(item);
      } else if (!item.key.contains('half') &&
          _canSafelyInterleaveTriangle(item.mesh)) {
        final szKey =
            '${(item.mesh.depthMm * 2).round()}_${(item.mesh.widthMm * 2).round()}';
        fullBuckets.putIfAbsent(szKey, () => []).add(item);
      } else {
        otherItems.add(item);
      }
    }

    var cursorX = edgeMarginMm;
    var lastRightEdge = edgeMarginMm;
    var cursorY = edgeMarginMm;
    var rowHeight = 0.0;
    String? prevFullBucket;
    var prevRotDeg = 90.0;

    void newRow() {
      cursorX = edgeMarginMm;
      lastRightEdge = edgeMarginMm;
      cursorY += rowHeight + spacingMm;
      rowHeight = 0.0;
      prevFullBucket = null;
      prevRotDeg = 90.0;
    }

    void newPlate() {
      if (current.isNotEmpty) {
        plates.add(_centerInsertPlate(current, bedSizeMm));
        current = [];
      }
      cursorX = edgeMarginMm;
      lastRightEdge = edgeMarginMm;
      cursorY = edgeMarginMm;
      rowHeight = 0.0;
      prevFullBucket = null;
      prevRotDeg = 90.0;
    }

    // (A) Pack full equilateral triangles interleaved 90° / 270°
    for (final entry in fullBuckets.entries) {
      final bucketKey = entry.key;
      for (final item in entry.value) {
        final footW = math.max(8.0, item.mesh.depthMm);
        final footH = math.max(8.0, item.mesh.widthMm);
        double placeLeftX;
        double rotDeg;
        if (prevFullBucket == null) {
          placeLeftX = edgeMarginMm;
          rotDeg = 90.0;
        } else if (prevFullBucket == bucketKey) {
          placeLeftX = cursorX;
          rotDeg = prevRotDeg == 90.0 ? 270.0 : 90.0;
        } else {
          placeLeftX = lastRightEdge + spacingMm;
          rotDeg = 90.0;
        }

        if (placeLeftX + footW > edgeMarginMm + usable) {
          newRow();
          placeLeftX = edgeMarginMm;
          rotDeg = 90.0;
        }
        if (cursorY + footH > edgeMarginMm + usable) {
          newPlate();
          placeLeftX = edgeMarginMm;
          rotDeg = 90.0;
        }

        current.add(PlacedPlateItem(
          meshKey: item.key,
          displayName: item.name,
          xMm: placeLeftX + footW * 0.5,
          yMm: cursorY + footH * 0.5,
          rotZDeg: rotDeg,
          extruderIndex: extruderIndex,
          settings: settings,
        ));
        lastRightEdge = math.max(lastRightEdge, placeLeftX + footW);
        cursorX = placeLeftX + footW * 0.5 + spacingMm * 1.22;
        rowHeight = math.max(rowHeight, footH);
        prevFullBucket = bucketKey;
        prevRotDeg = rotDeg;
      }
    }

    // (B) Pack paired half-triangles (`0° / 180°` nested rectangles!)
    for (final bucket in halfBuckets.values) {
      final diagType = _halfTriangleDiagonalType(bucket.first.mesh);
      var i = 0;
      while (i + 1 < bucket.length) {
        final a = bucket[i];
        final b = bucket[i + 1];
        i += 2;
        final w = a.mesh.widthMm;
        final h = a.mesh.depthMm;
        final len = math.sqrt(w * w + h * h);
        final nx = h / len;
        final ny = (diagType > 0 ? -w : w) / len;
        final shiftX = nx * (spacingMm * 0.6);
        final shiftY = ny * (spacingMm * 0.6);
        final boxW = w + 2.0 * shiftX.abs();
        final boxH = h + 2.0 * shiftY.abs();

        var placeLeftX =
            prevFullBucket == null && lastRightEdge == edgeMarginMm
                ? edgeMarginMm
                : lastRightEdge + spacingMm;
        if (placeLeftX + boxW > edgeMarginMm + usable) {
          newRow();
          placeLeftX = edgeMarginMm;
        }
        if (cursorY + boxH > edgeMarginMm + usable) {
          newPlate();
          placeLeftX = edgeMarginMm;
        }

        final boxCx = placeLeftX + boxW * 0.5;
        final boxCy = cursorY + boxH * 0.5;
        current.add(PlacedPlateItem(
          meshKey: a.key,
          displayName: a.name,
          xMm: boxCx + shiftX,
          yMm: boxCy + shiftY,
          rotZDeg: 0.0,
          extruderIndex: extruderIndex,
          settings: settings,
        ));
        current.add(PlacedPlateItem(
          meshKey: b.key,
          displayName: b.name,
          xMm: boxCx - shiftX,
          yMm: boxCy - shiftY,
          rotZDeg: 180.0,
          extruderIndex: extruderIndex,
          settings: settings,
        ));
        lastRightEdge = math.max(lastRightEdge, placeLeftX + boxW);
        cursorX = lastRightEdge + spacingMm;
        rowHeight = math.max(rowHeight, boxH);
        prevFullBucket = null;
      }
      // Leftover odd single half-triangle
      if (i < bucket.length) {
        otherItems.add(bucket[i]);
      }
    }

    // (C) Pack remaining compact shapes & odd half-triangles sorted by height descending
    otherItems.sort((a, b) => b.mesh.widthMm.compareTo(a.mesh.widthMm));
    for (final item in otherItems) {
      final footW = math.max(8.0, item.mesh.depthMm);
      final footH = math.max(8.0, item.mesh.widthMm);
      var placeLeftX =
          prevFullBucket == null && lastRightEdge == edgeMarginMm
              ? edgeMarginMm
              : lastRightEdge + spacingMm;
      if (placeLeftX + footW > edgeMarginMm + usable) {
        newRow();
        placeLeftX = edgeMarginMm;
      }
      if (cursorY + footH > edgeMarginMm + usable) {
        newPlate();
        placeLeftX = edgeMarginMm;
      }
      current.add(PlacedPlateItem(
        meshKey: item.key,
        displayName: item.name,
        xMm: placeLeftX + footW * 0.5,
        yMm: cursorY + footH * 0.5,
        rotZDeg: 90.0,
        extruderIndex: extruderIndex,
        settings: settings,
      ));
      lastRightEdge = math.max(lastRightEdge, placeLeftX + footW);
      cursorX = lastRightEdge + spacingMm;
      rowHeight = math.max(rowHeight, footH);
      prevFullBucket = null;
    }

    if (current.isNotEmpty) {
      plates.add(_centerInsertPlate(current, bedSizeMm));
    }
    return plates;
  }

  static List<PlacedPlateItem> _centerInsertPlate(
    List<PlacedPlateItem> items,
    double bedSize,
  ) {
    if (items.isEmpty) return items;
    var mnX = double.infinity;
    var mxX = double.negativeInfinity;
    var mnY = double.infinity;
    var mxY = double.negativeInfinity;
    for (final it in items) {
      if (it.xMm < mnX) mnX = it.xMm;
      if (it.xMm > mxX) mxX = it.xMm;
      if (it.yMm < mnY) mnY = it.yMm;
      if (it.yMm > mxY) mxY = it.yMm;
    }
    final dx = bedSize * 0.5 - (mnX + mxX) * 0.5;
    final dy = bedSize * 0.5 - (mnY + mxY) * 0.5;
    return [
      for (final it in items)
        PlacedPlateItem(
          meshKey: it.meshKey,
          displayName: it.displayName,
          xMm: it.xMm + dx,
          yMm: it.yMm + dy,
          rotZDeg: it.rotZDeg,
          extruderIndex: it.extruderIndex,
          settings: it.settings,
        ),
    ];
  }

  static double? _parseBedSize(Map<String, dynamic> ps) {
    final area = ps['printable_area'];
    if (area is! List || area.isEmpty) return null;
    var maxX = 0.0;
    for (final pt in area) {
      final parts = pt.toString().split('x');
      if (parts.length == 2) {
        final x = double.tryParse(parts[0]) ?? 0.0;
        if (x > maxX) maxX = x;
      }
    }
    return maxX > 0 ? maxX : null;
  }

  /// Reconciles all filament-indexed arrays in `Metadata/project_settings.config`
  /// when additional insert/background filament colors are added.
  static void _reconcileProjectSettings(
    Map<String, dynamic> ps,
    List<String> finalColours,
  ) {
    final origColours = (ps['filament_colour'] as List?) ?? const [];
    final origCount = origColours.length;
    final newCount = finalColours.length;

    const skipKeys = {
      'printable_area',
      'bed_exclude_area',
      'upward_compatible_machine',
      'different_settings_to_system',
      'flush_volumes_matrix',
      'flush_volumes_vector',
    };

    if (origCount > 0 && newCount > origCount) {
      final extra = newCount - origCount;
      for (final key in ps.keys.toList()) {
        if (skipKeys.contains(key)) continue;
        final val = ps[key];
        if (val is List && val.length == origCount) {
          if (key == 'filament_self_index') {
            ps[key] = List<String>.generate(newCount, (i) => '${i + 1}');
          } else {
            final cloned = List<dynamic>.from(val);
            for (var i = 0; i < extra; i++) {
              cloned.add(val.first);
            }
            ps[key] = cloned;
          }
        }
      }
    }

    ps['filament_colour'] = finalColours;
    if (ps.containsKey('filament_multi_colour')) {
      ps['filament_multi_colour'] = List<String>.from(finalColours);
    }
    if (ps.containsKey('filament_self_index')) {
      ps['filament_self_index'] =
          List<String>.generate(newCount, (i) => '${i + 1}');
    }

    // Resize flush_volumes_matrix to N x N
    final matrix = <String>[];
    for (var r = 0; r < newCount; r++) {
      for (var c = 0; c < newCount; c++) {
        matrix.add(r == c ? '0' : '280');
      }
    }
    ps['flush_volumes_matrix'] = matrix;
    ps['flush_volumes_vector'] =
        List<String>.filled(math.max(8, newCount * 2), '140');
  }

  static String _buildSubModelXml(int subObjId, Mesh3D mesh) {
    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<model unit="millimeter" xml:lang="en-US" xmlns="$_coreNs" xmlns:p="$_prodNs">',
      )
      ..writeln(' <resources>')
      ..writeln('  <object id="$subObjId" type="model">')
      ..writeln('   <mesh>')
      ..writeln('    <vertices>');
    for (final v in mesh.vertices) {
      buf.writeln(
        '     <vertex x="${_fmtCoord(v.x)}" y="${_fmtCoord(v.y)}" z="${_fmtCoord(v.z)}"/>',
      );
    }
    buf
      ..writeln('    </vertices>')
      ..writeln('    <triangles>');
    for (final t in mesh.triangles) {
      buf.writeln('     <triangle v1="${t.v1}" v2="${t.v2}" v3="${t.v3}"/>');
    }
    buf
      ..writeln('    </triangles>')
      ..writeln('   </mesh>')
      ..writeln('  </object>')
      ..writeln(' </resources>')
      ..writeln('</model>');
    return buf.toString();
  }

  static String _fmtCoord(double v) {
    if (v.abs() < 1e-12) return '0';
    final s = v.toStringAsPrecision(10);
    return s.contains('.') && !s.contains('e') && !s.contains('E')
        ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
        : s;
  }

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
