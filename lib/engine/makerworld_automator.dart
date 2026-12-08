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
import 'integrated_triangle_backing.dart';
import 'colored_triangle_backing.dart';
import 'assembly_blowout_builder.dart';
import 'mesh_builder.dart';
import 'mesh_repair.dart';
import 'staggered_borders.dart';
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
  final List<ComponentMeshSlice> componentSlices;
  final double minX, maxX, minY, maxY, minZ, maxZ;
  final Map<String, Mesh3D> generatedMeshes;
  final int integratedBackgroundCount;
  final String? variantKey;
  final List<MeshColorPatch> colorPatches;
  final BorderAssemblyPlacement? borderPlacement;
  final _TemplateRootObject? preBackingSource;
  final bool suppressBrimEars;
  String get meshVariantKey => variantKey ?? '$id';

  _TemplateRootObject({
    required this.id,
    required this.components,
    required this.buildTransform,
    required this.printable,
    required this.settingsElement,
    required this.name,
    required this.worldVerts,
    required this.worldTris,
    required this.componentSlices,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.minZ,
    required this.maxZ,
    this.generatedMeshes = const {},
    this.integratedBackgroundCount = 0,
    this.variantKey,
    this.colorPatches = const [],
    this.borderPlacement,
    this.preBackingSource,
    this.suppressBrimEars = false,
  });

  double get width => maxX - minX;
  double get depth => maxY - minY;
  double get height => maxZ - minZ;
  double get centerX => (minX + maxX) * 0.5;
  double get centerY => (minY + maxY) * 0.5;
}

class _PlacedTemplateInstance {
  final _TemplateRootObject source;
  final int sourcePlateId;
  final String sourceTag;
  final _Mat34 plateLocalTransform; // transform from submodel space to plate-local [0..bed]
  final double localCenterX;
  final double localCenterY;
  final double rotZDeg; // extra Z-rotation applied during packing
  const _PlacedTemplateInstance({
    required this.source,
    required this.sourcePlateId,
    required this.sourceTag,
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

  /// Identical plates are merged into one plate printed [copies] times.
  final int copies;

  _FinalPlate({
    required this.name,
    required this.category,
    required this.filamentColor,
    required this.filamentName,
    required this.settings,
    required this.isFramePlate,
    this.frameInstances = const [],
    this.insertInstances = const [],
    this.copies = 1,
  });

  _FinalPlate copyWith({String? name, int? copies}) => _FinalPlate(
        name: name ?? this.name,
        category: category,
        filamentColor: filamentColor,
        filamentName: filamentName,
        settings: settings,
        isFramePlate: isFramePlate,
        frameInstances: frameInstances,
        insertInstances: insertInstances,
        copies: copies ?? this.copies,
      );
}

class _FrameTemplateIndex {
  final Archive archive;
  final Map<String, ArchiveFile> archiveMap;
  final XmlDocument modelDoc;
  final XmlDocument relsDoc;
  final Map<String, dynamic> rawProjectSettings;
  final double physicalBed;
  final Map<int, XmlElement> objectSettingsMap;
  final Map<int, String> objectNameMap;
  final Map<int, ({_Mat34 transform, bool printable})> buildItemMap;
  final Map<int, List<_RootComponent>> rootComponentMap;
  final Map<int, String> brimEarBySourceRootId;
  final Map<int, List<int>> origPlateObjectIds;

  // Lazily parsed & cached per submodel path and per root object ID
  final Map<(String, int), _RawMesh> subMeshes = {};
  final Map<String, List<int>> repairedSubModels = {};
  final Set<String> parsedSubPaths = {};
  final Map<int, _TemplateRootObject> rootObjects = {};
  int maxLoadedSubObjectId = 1000;

  _FrameTemplateIndex({
    required this.archive,
    required this.archiveMap,
    required this.modelDoc,
    required this.relsDoc,
    required this.rawProjectSettings,
    required this.physicalBed,
    required this.objectSettingsMap,
    required this.objectNameMap,
    required this.buildItemMap,
    required this.rootComponentMap,
    required this.brimEarBySourceRootId,
    required this.origPlateObjectIds,
  });

  /// Lazily parses only the submodel `.model` file(s) needed by [rootId].
  _TemplateRootObject? resolveRootObject(int rootId) {
    final cached = rootObjects[rootId];
    if (cached != null) return cached;

    final buildInfo = buildItemMap[rootId];
    final comps = rootComponentMap[rootId];
    if (buildInfo == null || comps == null) return null;

    final worldVerts = <Vec3>[];
    final worldTris = <Tri3>[];
    final componentSlices = <ComponentMeshSlice>[];
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var minZ = double.infinity;
    var maxZ = double.negativeInfinity;

    for (var cIdx = 0; cIdx < comps.length; cIdx++) {
      final c = comps[cIdx];
      _ensureSubModelParsed(c.subModelPath);
      final raw = subMeshes[(c.subModelPath, c.subObjectId)];
      if (raw == null) continue;
      final combined = buildInfo.transform.multiply(c.transform);
      final vOff = worldVerts.length;
      final triStart = worldTris.length;
      var cMinX = double.infinity;
      var cMaxX = double.negativeInfinity;
      var cMinY = double.infinity;
      var cMaxY = double.negativeInfinity;
      var cMinZ = double.infinity;
      var cMaxZ = double.negativeInfinity;
      for (final v in raw.vertices) {
        final wp = combined.apply(v);
        worldVerts.add(wp);
        if (wp.x < minX) minX = wp.x;
        if (wp.x > maxX) maxX = wp.x;
        if (wp.y < minY) minY = wp.y;
        if (wp.y > maxY) maxY = wp.y;
        if (wp.z < minZ) minZ = wp.z;
        if (wp.z > maxZ) maxZ = wp.z;
        if (wp.x < cMinX) cMinX = wp.x;
        if (wp.x > cMaxX) cMaxX = wp.x;
        if (wp.y < cMinY) cMinY = wp.y;
        if (wp.y > cMaxY) cMaxY = wp.y;
        if (wp.z < cMinZ) cMinZ = wp.z;
        if (wp.z > cMaxZ) cMaxZ = wp.z;
      }
      for (final t in raw.triangles) {
        worldTris.add(Tri3(vOff + t.v1, vOff + t.v2, vOff + t.v3));
      }
      if (raw.triangles.isNotEmpty) {
        componentSlices.add(ComponentMeshSlice(
          componentIndex: cIdx,
          subObjectId: c.subObjectId,
          triStart: triStart,
          triCount: raw.triangles.length,
          minX: cMinX,
          maxX: cMaxX,
          minY: cMinY,
          maxY: cMaxY,
          minZ: cMinZ,
          maxZ: cMaxZ,
        ));
      }
    }
    if (worldVerts.isEmpty) return null;

    final obj = _TemplateRootObject(
      id: rootId,
      components: comps,
      buildTransform: buildInfo.transform,
      printable: buildInfo.printable,
      settingsElement: objectSettingsMap[rootId],
      name: objectNameMap[rootId] ?? 'Object_$rootId',
      worldVerts: worldVerts,
      worldTris: worldTris,
      componentSlices: componentSlices,
      minX: minX,
      maxX: maxX,
      minY: minY,
      maxY: maxY,
      minZ: minZ,
      maxZ: maxZ,
    );
    rootObjects[rootId] = obj;
    return obj;
  }

  void _ensureSubModelParsed(String leadingPath) {
    if (parsedSubPaths.contains(leadingPath)) return;
    parsedSubPaths.add(leadingPath);
    final zipKey =
        leadingPath.startsWith('/') ? leadingPath.substring(1) : leadingPath;
    final file = archiveMap[zipKey];
    if (file == null) return;
    final subDoc = XmlDocument.parse(utf8.decode(file.content as List<int>));
    var changed = false;
    for (final obj in subDoc.findAllElements('object').toList()) {
      final oid = int.parse(obj.getAttribute('id')!);
      if (oid > maxLoadedSubObjectId) maxLoadedSubObjectId = oid;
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
      final repair = repairZeroThicknessSheets(verts, tris);
      if (!meshEdgeDiagnostics(repair.triangles).isClosedAndOriented) {
        throw StateError('Frame mesh $oid still has open, non-manifold or incorrectly oriented edges.');
      }
      subMeshes[(leadingPath, oid)] = _RawMesh(verts, repair.triangles);
      if (repair.changed) {
        changed = true;
        final originalFaces = obj.findAllElements('triangle').toList();
        final container = obj.findAllElements('triangles').single;
        final replacements = <XmlElement>[];
        for (var i = 0; i < repair.triangles.length; i++) {
          final face = originalFaces[repair.sourceFaceIndices[i]].copy();
          final t = repair.triangles[i];
          face.setAttribute('v1', '${t.v1}');
          face.setAttribute('v2', '${t.v2}');
          face.setAttribute('v3', '${t.v3}');
          replacements.add(face);
        }
        container.children
          ..clear()
          ..addAll(replacements);
      }
    }
    if (changed) repairedSubModels[leadingPath] = utf8.encode(subDoc.toXmlString());
  }
}

class _InsertsTemplateIndex {
  final Map<String, ArchiveFile> files;
  final Map<int, List<_RootComponent>> rootComponentMap;
  final Map<int, Vec3> sourceOffsetByRootId;
  final Map<(String, int), _RawMesh> subMeshes = {};
  final Set<String> parsedSubPaths = {};
  final Map<int, _RawMesh> resolvedMeshes = {};

  _InsertsTemplateIndex({
    required this.files,
    required this.rootComponentMap,
    required this.sourceOffsetByRootId,
  });

  Vec3 sourceOffsetFor(int rootId) =>
      sourceOffsetByRootId[rootId] ?? const Vec3(0, 0, 0);

  _RawMesh? resolveInsert(int rootId) {
    final cached = resolvedMeshes[rootId];
    if (cached != null) return cached;
    final comps = rootComponentMap[rootId];
    if (comps == null) return null;
    final mergedVerts = <Vec3>[];
    final mergedTris = <Tri3>[];
    for (final c in comps) {
      _ensureSubParsed(c.subModelPath);
      final raw = subMeshes[(c.subModelPath, c.subObjectId)];
      if (raw == null) continue;
      final off = mergedVerts.length;
      for (final v in raw.vertices) {
        mergedVerts.add(c.transform.apply(v));
      }
      for (final t in raw.triangles) {
        mergedTris.add(Tri3(off + t.v1, off + t.v2, off + t.v3));
      }
    }
    if (mergedVerts.isEmpty) return null;
    final res = _RawMesh(mergedVerts, mergedTris);
    resolvedMeshes[rootId] = res;
    return res;
  }

  void _ensureSubParsed(String leadingPath) {
    if (parsedSubPaths.contains(leadingPath)) return;
    parsedSubPaths.add(leadingPath);
    final zipKey =
        leadingPath.startsWith('/') ? leadingPath.substring(1) : leadingPath;
    final file = files[zipKey];
    if (file == null) return;
    final subDoc = XmlDocument.parse(utf8.decode(file.content as List<int>));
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

  static final Map<int, _FrameTemplateIndex> _frameIndexCache = {};
  static final Map<int, _InsertsTemplateIndex> _insertsIndexCache = {};

  static int _bytesCacheKey(Uint8List bytes) => Object.hash(
        bytes.length,
        bytes.isNotEmpty ? bytes[0] : 0,
        bytes.length > 64 ? bytes[64] : 0,
        bytes.length > 512 ? bytes[bytes.length ~/ 3] : 0,
        bytes.length > 1024 ? bytes[bytes.length ~/ 2] : 0,
        bytes.length > 1024 ? bytes[bytes.length - 1] : 0,
      );

  static _FrameTemplateIndex _getFrameIndex(
    Uint8List frameTemplateBytes,
    MakerWorldProfileSpec spec,
  ) {
    final key = _bytesCacheKey(frameTemplateBytes);
    final cached = _frameIndexCache[key];
    if (cached != null) return cached;

    final templateArchive = ZipDecoder().decodeBytes(frameTemplateBytes);
    final archiveMap = <String, ArchiveFile>{};
    for (final file in templateArchive.files) {
      if (file.isFile) archiveMap[file.name] = file;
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
    final rawProjectSettings = jsonDecode(
      utf8.decode(
        archiveMap['Metadata/project_settings.config']!.content as List<int>,
      ),
    ) as Map<String, dynamic>;

    final physicalBed =
        _parseBedSize(rawProjectSettings) ?? spec.physicalBedSizeMm;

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

    final buildItemMap = <int, ({_Mat34 transform, bool printable})>{};
    final buildEl = modelDoc.rootElement.findElements('build').first;
    for (final itemEl in buildEl.findElements('item')) {
      final oid = int.parse(itemEl.getAttribute('objectid')!);
      final tr = _Mat34.parse(itemEl.getAttribute('transform'));
      final pr = (itemEl.getAttribute('printable') ?? '1') != '0';
      buildItemMap[oid] = (transform: tr, printable: pr);
    }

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

    final rootComponentMap = <int, List<_RootComponent>>{};
    final brimEarBySourceRootId = <int, String>{};
    final resourcesEl = modelDoc.rootElement.findElements('resources').first;
    var origResourceOrdinal = 0;
    for (final objEl in resourcesEl.findElements('object')) {
      origResourceOrdinal++;
      final oid = int.parse(objEl.getAttribute('id')!);
      final brimPayload = brimEarByOrigOrdinal[origResourceOrdinal];
      if (brimPayload != null) brimEarBySourceRootId[oid] = brimPayload;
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
      rootComponentMap[oid] = comps;
    }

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

    final idx = _FrameTemplateIndex(
      archive: templateArchive,
      archiveMap: archiveMap,
      modelDoc: modelDoc,
      relsDoc: relsDoc,
      rawProjectSettings: rawProjectSettings,
      physicalBed: physicalBed,
      objectSettingsMap: objectSettingsMap,
      objectNameMap: objectNameMap,
      buildItemMap: buildItemMap,
      rootComponentMap: rootComponentMap,
      brimEarBySourceRootId: brimEarBySourceRootId,
      origPlateObjectIds: origPlateObjectIds,
    );
    _frameIndexCache[key] = idx;
    return idx;
  }

  static _InsertsTemplateIndex _getInsertsIndex(Uint8List bytes) {
    final key = _bytesCacheKey(bytes);
    final cached = _insertsIndexCache[key];
    if (cached != null) return cached;

    final archive = ZipDecoder().decodeBytes(bytes);
    final files = <String, ArchiveFile>{
      for (final f in archive.files)
        if (f.isFile) f.name: f,
    };
    final modelDoc = XmlDocument.parse(
      utf8.decode(files['3D/3dmodel.model']!.content as List<int>),
    );
    final rootComponentMap = <int, List<_RootComponent>>{};
    final resources = modelDoc.rootElement.findElements('resources').first;
    for (final obj in resources.findElements('object')) {
      final rootId = int.parse(obj.getAttribute('id')!);
      final compsEl = obj.findElements('components').firstOrNull;
      if (compsEl == null) continue;
      final comps = <_RootComponent>[];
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
      rootComponentMap[rootId] = comps;
    }

    // Parse per-object source_offset_x/y/z from Metadata/model_settings.config
    // so every insert & BG mesh is restored to the exact shared MakerWorld CAD
    // equilateral triangle frame (centroid C = (7.216878365, 0)).
    final sourceOffsetByRootId = <int, Vec3>{};
    final msFile = files['Metadata/model_settings.config'];
    if (msFile != null) {
      final msDoc = XmlDocument.parse(utf8.decode(msFile.content as List<int>));
      for (final obj in msDoc.rootElement.findElements('object')) {
        final rootId = int.tryParse(obj.getAttribute('id') ?? '');
        if (rootId == null) continue;
        final part = obj.findElements('part').firstOrNull;
        if (part == null) continue;
        var ox = 0.0;
        var oy = 0.0;
        var oz = 0.0;
        for (final md in part.findElements('metadata')) {
          final k = md.getAttribute('key');
          final v = double.tryParse(md.getAttribute('value') ?? '');
          if (v == null) continue;
          if (k == 'source_offset_x') {
            ox = v;
          } else if (k == 'source_offset_y') {
            oy = v;
          } else if (k == 'source_offset_z') {
            oz = v;
          }
        }
        sourceOffsetByRootId[rootId] = Vec3(ox, oy, oz);
      }
    }

    final idx = _InsertsTemplateIndex(
      files: files,
      rootComponentMap: rootComponentMap,
      sourceOffsetByRootId: sourceOffsetByRootId,
    );
    _insertsIndexCache[key] = idx;
    return idx;
  }

  /// Non-blocking, time-sliced async compiler for Flutter Web & Desktop UI.
  ///
  /// Yields to the browser paint loop every ~10ms, reports fine-grained
  /// `(progress: 0.0..1.0, status)` updates, supports instant cancellation, and
  /// skips expensive ZIP encoding when `encodeZip == false` (live preview mode).
  static Future<ThreeMfExportResult> compileAsync({
    required KumikoProject project,
    required Uint8List frameTemplateBytes,
    required Uint8List insertsTemplateBytes,
    ThreeMfExportOptions options = const ThreeMfExportOptions(),
    bool encodeZip = true,
    void Function(double progress, String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final sw = Stopwatch()..start();
    Future<void> maybeYield({bool force = false}) async {
      if (isCancelled?.call() == true) throw const PackCancelledException();
      if (force || sw.elapsedMilliseconds >= 10) {
        await Future<void>.delayed(Duration.zero);
        sw.reset();
        if (isCancelled?.call() == true) throw const PackCancelledException();
      }
    }

    final config = project.config;
    _validateIntegratedBackingOptions(config, options);
    var integratedCount = 0;
    final spec = MakerWorldProfileSpec.forConfig(config);
    final plan = spec.planFor(config.widthTriangles, config.heightTriangles);
    final calc = PanelCalculator.calculate(project.config, project.cells);

    final wantsAnyFrame = options.includeFrameSubpanels ||
        options.includeBordersAndSeams ||
        options.includeOuterBorders ||
        options.includeLedRails ||
        options.includeWallHangers;

    if (wantsAnyFrame && !plan.isSupportedByProfile) {
      throw MakerWorldUnsupportedSizeException(
        plan.unsupportedReason ??
            'Selected panel dimensions are smaller than the official MakerWorld profile minimum.',
      );
    }

    // -------------------------------------------------------------------------
    // STAGE 1 (0.00 .. 0.18): Index Frame Template & Lazily Parse Needed Parts
    // -------------------------------------------------------------------------
    onProgress?.call(0.03, 'Indexing official ${spec.label} template...');
    await maybeYield(force: true);
    final frameIdx = _getFrameIndex(frameTemplateBytes, spec);
    final physicalBed = frameIdx.physicalBed;
    final stride = physicalBed * 1.2;

    final finalPlates = <_FinalPlate>[];
    final frameHex = colorToHex(config.frameColor);
    final frameName = nearestFilamentName(config.frameColor);

    if (wantsAnyFrame) {
      final rawDemandMap = <int, ({int sourcePlateId, String tag, int qty})>{};
      for (var pid = 1; pid <= 21; pid++) {
        final q = plan.plateQuantities[pid] ?? 0;
        if (q <= 0) continue;

        // Plan the complete frame first: stock plates mix border trim, frame
        // combs, seams and LED rails. Select physical components after layout.

        final tag = _plateShortTag(pid);
        final sourceIds = _sourceObjectIdsForPlate(pid, plan, frameIdx);
        for (final oid in sourceIds) {
          if (spec.discPlaceholderIds.contains(oid)) continue;
          final prev = rawDemandMap[oid];
          rawDemandMap[oid] = prev == null
              ? (sourcePlateId: pid, tag: tag, qty: q)
              : (sourcePlateId: prev.sourcePlateId, tag: prev.tag, qty: prev.qty + q);
        }
      }

      // Add verified Small-180 seam supplements where official template selections
      // under-supply a vertical/row/top-handed seam cover (100% cover + 0 gap).
      {
        for (final e in plan.seamSupplements.entries) {
          final prev = rawDemandMap[e.key];
          rawDemandMap[e.key] = prev == null
              ? (
                  sourcePlateId: e.value.sourcePlateId,
                  tag: '${_plateShortTag(e.value.sourcePlateId)} Seam+',
                  qty: e.value.qty,
                )
              : (
                  sourcePlateId: prev.sourcePlateId,
                  tag: prev.tag,
                  qty: prev.qty + e.value.qty,
                );
        }
      }

      // Lazily parse ONLY the ~15-25 submodels actually needed by this panel!
      final packDemands =
          <PackDemand<({_TemplateRootObject obj, int sourcePlateId, String tag})>>[];
      var resolved = 0;
      final totalUnique = rawDemandMap.length;
      for (final entry in rawDemandMap.entries) {
        onProgress?.call(
          0.05 + (resolved / math.max(1, totalUnique)) * 0.13,
          'Loading official CAD mesh ${resolved + 1}/$totalUnique...',
        );
        await maybeYield();
        var obj = frameIdx.resolveRootObject(entry.key);
        if (obj == null) {
          throw StateError(
            'Template ${spec.id} is missing verified object ${entry.key} (${entry.value.tag}).',
          );
        }
        // Ridge-bearing combs also occur in the horizontal/vertical frame
        // bundles (plates 11/12). Detect actual ridge geometry in every part;
        // source plate labels are not a complete list of combs.
        if (options.integrateBackgroundTriangles) {
          obj = _integrateBackgrounds(obj, config.bgInsertThicknessMm);
          integratedCount += obj.integratedBackgroundCount * entry.value.qty;
        }
        packDemands.add(PackDemand(
          prototype: _buildPrototype(spec.id, obj, entry.value.tag),
          payload: (
            obj: obj,
            sourcePlateId: entry.value.sourcePlateId,
            tag: entry.value.tag,
          ),
          quantity: entry.value.qty,
        ));
        resolved++;
      }

      // -----------------------------------------------------------------------
      // STAGE 2 (0.18 .. 0.72): Cooperative Real-Geometry 2D Plate Packing
      // -----------------------------------------------------------------------
      final packedBeds = await HighDensityPlatePacker.packAllAsync(
        demands: packDemands,
        bedSizeMm: physicalBed,
        clearanceMm: 4.0,
        edgeMarginMm: 2.0,
        reservedRegions: _backgroundTowerRegions(project, options, physicalBed, frameIdx.rawProjectSettings),
        isCancelled: isCancelled,
        onProgress: (p, msg) => onProgress?.call(0.18 + p * 0.54, msg),
      );

      for (var bIdx = 0; bIdx < packedBeds.length; bIdx++) {
        finalPlates.add(_buildFinalFramePlate(
          bIdx: bIdx,
          bed: packedBeds[bIdx],
          frameColor: config.frameColor,
          frameName: frameName,
        ));
      }
    }

    // -------------------------------------------------------------------------
    // STAGE 3 (0.72 .. 0.88): Lazily Load Inserts.3mf & Pack Inserts / BG
    // -------------------------------------------------------------------------
    if (options.integrateBackgroundTriangles && integratedCount != config.fullTriangleCount + config.halfTriangleCount) {
      throw StateError('Integrated backing recognized $integratedCount of '
          '${config.fullTriangleCount + config.halfTriangleCount} triangles. Backing coverage is incomplete; the export was stopped to avoid missing backgrounds.');
    }
    final insertMeshes = <String, Mesh3D>{};
    final filamentColors = <String>[frameHex];
    final origFilColours =
        (frameIdx.rawProjectSettings['filament_colour'] as List?)
                ?.cast<String>() ??
            ['#D2AC86'];
    while (filamentColors.length < origFilColours.length) {
      filamentColors.add(origFilColours[filamentColors.length]);
    }

    int registerFilament(String hex) {
      final norm = hex.toUpperCase();
      final existing =
          filamentColors.indexWhere((c) => c.toUpperCase() == norm);
      if (existing >= 0) return existing + 1;
      filamentColors.add(norm);
      return filamentColors.length;
    }

    final stagger = options.staggerBorderJoints && options.includeOuterBorders;
    if (finalPlates.isNotEmpty && (stagger || _needsFrameSelection(options))) {
      onProgress?.call(0.72, stagger ? 'Staggering border joints across frame joins...' : 'Selecting requested frame components...');
      final preview = _backingAssemblyPreview(frameIdx, finalPlates, filamentColors, stride);
      final assembly = await AssemblyBlowoutBuilder.buildAsync(project: project,
          grid: KumikoGrid.fromConfig(config), calc: calc, exportResult: preview, isCancelled: isCancelled);
      final planned = stagger
          ? _staggeredBorderDemands(project: project, plates: finalPlates, preview: preview, assembly: assembly)
          : _frameDemands(finalPlates);
      final demands = _selectFrameDemands(planned, assembly, preview, options);
      final beds = await HighDensityPlatePacker.packAllAsync(demands: demands,
          bedSizeMm: physicalBed, clearanceMm: 4, edgeMarginMm: 2,
          reservedRegions: _backgroundTowerRegions(project, options, physicalBed, frameIdx.rawProjectSettings),
          isCancelled: isCancelled);
      finalPlates.clear();
      for (var i = 0; i < beds.length; i++) {
        finalPlates.add(_buildFinalFramePlate(bIdx: i, bed: beds[i],
            frameColor: config.frameColor, frameName: frameName));
      }
    }
    var integratedCells = <String>{};
    if (options.integrateBackgroundTriangles) {
      onProgress?.call(0.73, 'Mapping background colours to assembled combs...');
      final preview = _backingAssemblyPreview(frameIdx, finalPlates, filamentColors, stride);
      final assembly = await AssemblyBlowoutBuilder.buildAsync(project: project,
          grid: KumikoGrid.fromConfig(config), calc: calc, exportResult: preview,
          isCancelled: isCancelled);
      integratedCells = _applyBackgroundColours(project: project, options: options,
          frameIdx: frameIdx, plates: finalPlates, preview: preview, assembly: assembly,
          registerFilament: registerFilament);
      integratedCount = integratedCells.length;
      await maybeYield(force: true);
    }
    final hasLooseBackgrounds = integratedCount < config.totalCellCount;
    final wantsInserts =
        (options.includeBackgroundTriangles && hasLooseBackgrounds) ||
        options.includePatternInserts;

    if (wantsInserts) {
      onProgress?.call(0.74, 'Loading official Inserts.3mf catalog...');
      await maybeYield(force: true);
      final insertsIdx = _getInsertsIndex(insertsTemplateBytes);
      final scaleXY = config.pitchMm / 50.0;
      final scaleZ = ((config.frameDepthMm - 1.0).clamp(2.0, 40.0)) / 11.0;

      if (options.includeBackgroundTriangles && hasLooseBackgrounds && calc.bgColorCounts.isNotEmpty) {
        onProgress?.call(0.77, 'Packing Background Triangles...');
        await maybeYield();
        _appendBgPlates(
          insertsIdx: insertsIdx,
          calc: calc,
          cells: project.cells,
          omittedCells: integratedCells,
          config: config,
          physicalBed: physicalBed,
          options: options,
          scaleXY: scaleXY,
          insertMeshes: insertMeshes,
          registerFilament: registerFilament,
          finalPlates: finalPlates,
        );
      }

      if (options.includePatternInserts && calc.insertGroups.isNotEmpty) {
        onProgress?.call(0.80, 'Slicing & packing #1–#40 Pattern Inserts...');
        await maybeYield();
        await _appendPatternInsertPlatesAsync(
          insertsIdx: insertsIdx,
          calc: calc,
          physicalBed: physicalBed,
          options: options,
          scaleXY: scaleXY,
          scaleZ: scaleZ,
          insertMeshes: insertMeshes,
          registerFilament: registerFilament,
          finalPlates: finalPlates,
          maybeYield: maybeYield,
          onProgress: onProgress,
        );
      }
    }

    if (finalPlates.isEmpty) {
      throw StateError('No plates selected for export.');
    }

    // -------------------------------------------------------------------------
    // STAGE 4 (0.88 .. 1.00): Build Previews & Optionally Package .3mf ZIP
    // -------------------------------------------------------------------------
    onProgress?.call(
      0.89,
      encodeZip
          ? 'Packaging Bambu Studio .3mf (${finalPlates.length} plates)...'
          : 'Building preview for ${finalPlates.length} plates...',
    );
    await maybeYield(force: true);

    final merged = _mergeAndNamePlates(finalPlates);
    final chunks = encodeZip ? _splitForBambu(merged) : [merged];
    final results = <ThreeMfExportResult>[];
    for (var i = 0; i < chunks.length; i++) {
      results.add(await _serializePlatesAsync(
        frameIdx: frameIdx,
        finalPlates: chunks[i],
        insertMeshes: insertMeshes,
        filamentColors: filamentColors,
        stride: stride,
        encodeZip: encodeZip,
        maybeYield: maybeYield,
        onProgress: onProgress == null
            ? null
            : (p, msg) => onProgress(
                  0.89 + (i + ((p - 0.89) / 0.11).clamp(0.0, 1.0)) / chunks.length * 0.11,
                  chunks.length > 1 ? 'File ${i + 1}/${chunks.length}: $msg' : msg,
                ),
      ));
    }
    final result = results.length == 1 ? results.single : _combineParts(results);

    onProgress?.call(1.0, 'Ready (${result.filePlates.length} plates)');
    return result;
  }

  /// Synchronous compiler entry point (used in synchronous unit tests).
  static ThreeMfExportResult compile({
    required KumikoProject project,
    required Uint8List frameTemplateBytes,
    required Uint8List insertsTemplateBytes,
    ThreeMfExportOptions options = const ThreeMfExportOptions(),
    bool encodeZip = true,
  }) {
    final config = project.config;
    _validateIntegratedBackingOptions(config, options);
    var integratedCount = 0;
    final spec = MakerWorldProfileSpec.forConfig(config);
    final plan = spec.planFor(config.widthTriangles, config.heightTriangles);
    final calc = PanelCalculator.calculate(project.config, project.cells);

    final wantsAnyFrame = options.includeFrameSubpanels ||
        options.includeBordersAndSeams ||
        options.includeOuterBorders ||
        options.includeLedRails ||
        options.includeWallHangers;

    if (wantsAnyFrame && !plan.isSupportedByProfile) {
      throw MakerWorldUnsupportedSizeException(
        plan.unsupportedReason ??
            'Selected panel dimensions are smaller than the official MakerWorld profile minimum.',
      );
    }

    final frameIdx = _getFrameIndex(frameTemplateBytes, spec);
    final physicalBed = frameIdx.physicalBed;
    final stride = physicalBed * 1.2;

    final finalPlates = <_FinalPlate>[];
    final frameHex = colorToHex(config.frameColor);
    final frameName = nearestFilamentName(config.frameColor);

    if (wantsAnyFrame) {
      final rawDemandMap = <int, ({int sourcePlateId, String tag, int qty})>{};
      for (var pid = 1; pid <= 21; pid++) {
        final q = plan.plateQuantities[pid] ?? 0;
        if (q <= 0) continue;

        // Inclusion is resolved per physical component after the complete layout.

        final tag = _plateShortTag(pid);
        final sourceIds = _sourceObjectIdsForPlate(pid, plan, frameIdx);
        for (final oid in sourceIds) {
          if (spec.discPlaceholderIds.contains(oid)) continue;
          final prev = rawDemandMap[oid];
          rawDemandMap[oid] = prev == null
              ? (sourcePlateId: pid, tag: tag, qty: q)
              : (sourcePlateId: prev.sourcePlateId, tag: prev.tag, qty: prev.qty + q);
        }
      }

      {
        for (final e in plan.seamSupplements.entries) {
          final prev = rawDemandMap[e.key];
          rawDemandMap[e.key] = prev == null
              ? (
                  sourcePlateId: e.value.sourcePlateId,
                  tag: '${_plateShortTag(e.value.sourcePlateId)} Seam+',
                  qty: e.value.qty,
                )
              : (
                  sourcePlateId: prev.sourcePlateId,
                  tag: prev.tag,
                  qty: prev.qty + e.value.qty,
                );
        }
      }

      final packDemands =
          <PackDemand<({_TemplateRootObject obj, int sourcePlateId, String tag})>>[];
      for (final entry in rawDemandMap.entries) {
        var obj = frameIdx.resolveRootObject(entry.key);
        if (obj == null) {
          throw StateError(
            'Template ${spec.id} is missing verified object ${entry.key} (${entry.value.tag}).',
          );
        }
        // Ridge-bearing combs also occur in the horizontal/vertical frame
        // bundles (plates 11/12). Detect actual ridge geometry in every part;
        // source plate labels are not a complete list of combs.
        if (options.integrateBackgroundTriangles) {
          obj = _integrateBackgrounds(obj, config.bgInsertThicknessMm);
          integratedCount += obj.integratedBackgroundCount * entry.value.qty;
        }
        packDemands.add(PackDemand(
          prototype: _buildPrototype(spec.id, obj, entry.value.tag),
          payload: (
            obj: obj,
            sourcePlateId: entry.value.sourcePlateId,
            tag: entry.value.tag,
          ),
          quantity: entry.value.qty,
        ));
      }

      final packedBeds = HighDensityPlatePacker.packAll(
        demands: packDemands,
        bedSizeMm: physicalBed,
        clearanceMm: 4.0,
        edgeMarginMm: 2.0,
        reservedRegions: _backgroundTowerRegions(project, options, physicalBed, frameIdx.rawProjectSettings),
      );

      for (var bIdx = 0; bIdx < packedBeds.length; bIdx++) {
        finalPlates.add(_buildFinalFramePlate(
          bIdx: bIdx,
          bed: packedBeds[bIdx],
          frameColor: config.frameColor,
          frameName: frameName,
        ));
      }
    }

    if (options.integrateBackgroundTriangles && integratedCount != config.fullTriangleCount + config.halfTriangleCount) {
      throw StateError('Integrated backing recognized $integratedCount of '
          '${config.fullTriangleCount + config.halfTriangleCount} triangles. Backing coverage is incomplete; the export was stopped to avoid missing backgrounds.');
    }
    final insertMeshes = <String, Mesh3D>{};
    final filamentColors = <String>[frameHex];
    final origFilColours =
        (frameIdx.rawProjectSettings['filament_colour'] as List?)
                ?.cast<String>() ??
            ['#D2AC86'];
    while (filamentColors.length < origFilColours.length) {
      filamentColors.add(origFilColours[filamentColors.length]);
    }

    int registerFilament(String hex) {
      final norm = hex.toUpperCase();
      final existing =
          filamentColors.indexWhere((c) => c.toUpperCase() == norm);
      if (existing >= 0) return existing + 1;
      filamentColors.add(norm);
      return filamentColors.length;
    }

    final stagger = options.staggerBorderJoints && options.includeOuterBorders;
    if (finalPlates.isNotEmpty && (stagger || _needsFrameSelection(options))) {
      final preview = _backingAssemblyPreview(frameIdx, finalPlates, filamentColors, stride);
      final assembly = AssemblyBlowoutBuilder.build(project: project,
          grid: KumikoGrid.fromConfig(config), calc: calc, exportResult: preview);
      final planned = stagger
          ? _staggeredBorderDemands(project: project, plates: finalPlates, preview: preview, assembly: assembly)
          : _frameDemands(finalPlates);
      final demands = _selectFrameDemands(planned, assembly, preview, options);
      final beds = HighDensityPlatePacker.packAll(demands: demands,
          bedSizeMm: physicalBed, clearanceMm: 4, edgeMarginMm: 2,
          reservedRegions: _backgroundTowerRegions(project, options, physicalBed, frameIdx.rawProjectSettings));
      finalPlates.clear();
      for (var i = 0; i < beds.length; i++) {
        finalPlates.add(_buildFinalFramePlate(bIdx: i, bed: beds[i],
            frameColor: config.frameColor, frameName: frameName));
      }
    }
    var integratedCells = <String>{};
    if (options.integrateBackgroundTriangles) {
      final preview = _backingAssemblyPreview(frameIdx, finalPlates, filamentColors, stride);
      final assembly = AssemblyBlowoutBuilder.build(project: project,
          grid: KumikoGrid.fromConfig(config), calc: calc, exportResult: preview);
      integratedCells = _applyBackgroundColours(project: project, options: options,
          frameIdx: frameIdx, plates: finalPlates, preview: preview, assembly: assembly,
          registerFilament: registerFilament);
      integratedCount = integratedCells.length;
    }
    final hasLooseBackgrounds = integratedCount < config.totalCellCount;
    final wantsInserts =
        (options.includeBackgroundTriangles && hasLooseBackgrounds) ||
        options.includePatternInserts;

    if (wantsInserts) {
      final insertsIdx = _getInsertsIndex(insertsTemplateBytes);
      final scaleXY = config.pitchMm / 50.0;
      final scaleZ = ((config.frameDepthMm - 1.0).clamp(2.0, 40.0)) / 11.0;

      if (options.includeBackgroundTriangles && hasLooseBackgrounds && calc.bgColorCounts.isNotEmpty) {
        _appendBgPlates(
          insertsIdx: insertsIdx,
          calc: calc,
          cells: project.cells,
          omittedCells: integratedCells,
          config: config,
          physicalBed: physicalBed,
          options: options,
          scaleXY: scaleXY,
          insertMeshes: insertMeshes,
          registerFilament: registerFilament,
          finalPlates: finalPlates,
        );
      }

      if (options.includePatternInserts && calc.insertGroups.isNotEmpty) {
        _appendPatternInsertPlates(
          insertsIdx: insertsIdx,
          calc: calc,
          physicalBed: physicalBed,
          options: options,
          scaleXY: scaleXY,
          scaleZ: scaleZ,
          insertMeshes: insertMeshes,
          registerFilament: registerFilament,
          finalPlates: finalPlates,
        );
      }
    }

    if (finalPlates.isEmpty) {
      throw StateError('No plates selected for export.');
    }

    final merged = _mergeAndNamePlates(finalPlates);
    final chunks = encodeZip ? _splitForBambu(merged) : [merged];
    final results = [
      for (final chunk in chunks)
        _serializePlates(
          frameIdx: frameIdx,
          finalPlates: chunk,
          insertMeshes: insertMeshes,
          filamentColors: filamentColors,
          stride: stride,
          encodeZip: encodeZip,
        ),
    ];
    return results.length == 1 ? results.single : _combineParts(results);
  }

  /// 3 mm border-background standoff rails (the LED cavity rails): every
  /// object of plates 17/18 plus identical rails bundled on plates 5/6/8/10.
  static bool _isLedRail(double height, int sourcePlateId) {
    if (sourcePlateId == 17 || sourcePlateId == 18) return true;
    if (sourcePlateId >= 19) return false; // hanger cleats / drill templates
    return (height - 3.0).abs() <= 0.4;
  }

  static bool _needsFrameSelection(ThreeMfExportOptions options) =>
      !options.includeFrameSubpanels || !options.includeBordersAndSeams ||
      !options.includeOuterBorders || !options.includeLedRails || !options.includeWallHangers;

  static List<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>> _frameDemands(
    List<_FinalPlate> plates,
  ) => [for (final p in plates) for (final i in p.frameInstances)
    PackDemand(prototype: _buildPrototype('selected',i.source,i.sourceTag),
        payload: (obj:i.source,sourcePlateId:i.sourcePlateId,tag:i.sourceTag),quantity:1)];

  static List<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>> _selectFrameDemands(
    List<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>> demands,
    AssemblyBlowoutPlan assembly, ThreeMfExportResult preview, ThreeMfExportOptions options,
  ) {
    final borders=<(int,int)>{
      for (final p in assembly.pieces.where((p)=>isOuterBorderRole(p.role)))
        (preview.plates.firstWhere((b)=>b.plateId==p.plateId).items[p.itemIndex].sourceObjectId!,
            p.componentIndex??0),
    };
    bool keep(int plate, double height, bool border) {
      if (border) return options.includeOuterBorders;
      if (_isLedRail(height,plate)) return options.includeLedRails;
      if (plate>=19) return options.includeWallHangers;
      if (const {1,2,4,6,7,9}.contains(plate)) return options.includeFrameSubpanels;
      return options.includeBordersAndSeams;
    }
    final selected=<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>>[];
    for (final demand in demands) {
      var source=demand.payload.obj;
      var allBorders=source.borderPlacement!=null;
      if (source.borderPlacement!=null || source.componentSlices.isEmpty) {
        if (!keep(demand.payload.sourcePlateId,source.height,allBorders)) continue;
      } else {
        final slices=source.componentSlices.where((s)=>keep(demand.payload.sourcePlateId,
            s.heightMm,borders.contains((source.id,s.componentIndex)))).toList();
        if (slices.isEmpty) continue;
        allBorders=slices.every((s)=>borders.contains((source.id,s.componentIndex)));
        if (slices.length!=source.componentSlices.length) {
          source=_retainPhysicalComponents(source,slices.map((s)=>s.componentIndex).toSet());
        }
      }
      final tag=allBorders?(source.borderPlacement!=null?'Staggered Borders':'Outer Borders'):demand.payload.tag;
      selected.add(PackDemand(prototype:_buildPrototype('selected',source,tag),
          payload:(obj:source,sourcePlateId:demand.payload.sourcePlateId,tag:tag),quantity:demand.quantity));
    }
    return selected;
  }

  static String _plateSignature(_FinalPlate p) {
    final parts = p.isFramePlate
        ? [for (final i in p.frameInstances) i.source.meshVariantKey]
        : [for (final i in p.insertInstances) i.meshKey];
    parts.sort();
    return '${p.category}|${colorToHex(p.filamentColor)}|'
        '${p.settings.layerHeight}|${parts.join(',')}';
  }

  /// Merges plates holding exactly the same parts into one plate printed
  /// several times, then names every plate after its print count:
  /// `"12x ML, Vert Seam, Horiz Seam (18% bed)"`,
  /// `"1x BG Triangles - Ivory White (22 pcs)"`.
  static List<_FinalPlate> _mergeAndNamePlates(List<_FinalPlate> plates) {
    final firstBySig = <String, _FinalPlate>{};
    final countBySig = <String, int>{};
    for (final p in plates) {
      final sig = _plateSignature(p);
      firstBySig.putIfAbsent(sig, () => p);
      countBySig[sig] = (countBySig[sig] ?? 0) + 1;
    }
    final seen = <String, int>{};
    final out = <_FinalPlate>[];
    for (final e in firstBySig.entries) {
      final p = e.value;
      final copies = countBySig[e.key]!;
      final body = p.isFramePlate
          ? p.name
          : '${p.name} (${p.insertInstances.length} pcs)';
      var name = '${copies}x $body';
      final dup = (seen[name] ?? 0) + 1;
      seen[name] = dup;
      if (dup > 1) name = '$name #$dup';
      out.add(p.copyWith(name: name, copies: copies));
    }
    return out;
  }

  /// Splits plates into files Bambu Studio can open ([kBambuMaxPlatesPerFile]),
  /// breaking between plate categories when that does not add files.
  static List<List<_FinalPlate>> _splitForBambu(List<_FinalPlate> plates) {
    const maxN = kBambuMaxPlatesPerFile;
    if (plates.length <= maxN) return [plates];
    final minFiles = (plates.length / maxN).ceil();
    final runs = <List<_FinalPlate>>[];
    for (final p in plates) {
      if (runs.isEmpty || runs.last.first.category != p.category) {
        runs.add([p]);
      } else {
        runs.last.add(p);
      }
    }
    final parts = <List<_FinalPlate>>[];
    for (final run in runs) {
      for (var i = 0; i < run.length; i += maxN) {
        final piece = run.sublist(i, math.min(i + maxN, run.length));
        if (parts.isNotEmpty && parts.last.length + piece.length <= maxN) {
          parts.last.addAll(piece);
        } else {
          parts.add([...piece]);
        }
      }
    }
    if (parts.length <= minFiles) return parts;
    final size = (plates.length / minFiles).ceil();
    return [
      for (var i = 0; i < plates.length; i += size)
        plates.sublist(i, math.min(i + size, plates.length)),
    ];
  }

  /// Joins separately serialized files into one result with global plate ids.
  static ThreeMfExportResult _combineParts(List<ThreeMfExportResult> results) {
    final plates = <BuildPlatePlan>[];
    final meshes = <String, Mesh3D>{};
    final parts = <ThreeMfFilePart>[];
    var offset = 0;
    var instances = 0;
    var uniqueMeshes = 0;
    for (var i = 0; i < results.length; i++) {
      final r = results[i];
      for (final p in r.plates) {
        plates.add(p.copyWith(plateId: p.plateId + offset));
      }
      meshes.addAll(r.meshes);
      final n = r.filePlates.length;
      parts.add(ThreeMfFilePart(
        partIndex: i + 1,
        partCount: results.length,
        bytes: r.bytes,
        firstPlateId: offset + 1,
        lastPlateId: offset + n,
      ));
      offset += n;
      instances += r.totalObjectInstances;
      uniqueMeshes = math.max(uniqueMeshes, r.uniqueMeshCount);
    }
    return ThreeMfExportResult(
      bytes: results.first.bytes,
      plates: plates,
      meshes: meshes,
      filamentHexes: results.first.filamentHexes,
      totalObjectInstances: instances,
      uniqueMeshCount: uniqueMeshes,
      bedSizeMm: results.first.bedSizeMm,
      parts: parts,
      integratedBackgroundCount: results.fold(0, (n, r) => n + r.integratedBackgroundCount),
    );
  }

  static String _plateShortTag(int pid) => switch (pid) {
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

  static List<int> _sourceObjectIdsForPlate(
    int pid,
    MakerWorldPanelPlan plan,
    _FrameTemplateIndex frameIdx,
  ) =>
      switch (pid) {
        4 => plan.selectedTrSubpanelIds,
        5 => plan.selectedTrBorderIds,
        6 => plan.selectedMrBundleIds,
        7 => plan.selectedBrSubpanelIds,
        8 => plan.selectedBrBorderIds,
        9 => plan.selectedBlSubpanelIds,
        10 => plan.selectedBlBorderIds,
        _ => frameIdx.origPlateObjectIds[pid] ?? const <int>[],
      };

  static PackPrototype _buildPrototype(
    String specId,
    _TemplateRootObject obj,
    String tag,
  ) {
    final cx = obj.centerX;
    final cy = obj.centerY;
    final mz = obj.minZ;
    final centered = [
      for (final v in obj.worldVerts) Vec3(v.x - cx, v.y - cy, v.z - mz),
    ];
    final isSlenderOrSeam =
        obj.height <= 6.5 || math.min(obj.width, obj.depth) <= 50.0;
    return PackPrototype(
      key: '${specId}_obj_${obj.meshVariantKey}_${obj.generatedMeshes.isEmpty ? 'original' : obj.name}',
      label: obj.name,
      categoryTag: tag,
      centeredVerts: centered,
      triangles: obj.worldTris,
      widthMm: obj.width,
      depthMm: obj.depth,
      allowExtendedAngles: isSlenderOrSeam,
    );
  }

  static void _validateIntegratedBackingOptions(
    PanelConfig config, ThreeMfExportOptions options,
  ) {
    if (!options.integrateBackgroundTriangles) return;
    if (!options.includeFrameSubpanels || !options.includeBordersAndSeams || !options.includeBackgroundTriangles) {
      throw ArgumentError('Integrated backgrounds require Frame Subpanels, Outer Frames & Joint Seams and Background Triangles.');
    }
    if (!config.pitchMm.isFinite || !config.frameDepthMm.isFinite ||
        (config.pitchMm - 50).abs() > 0.0001 ||
        (config.frameDepthMm - 12).abs() > 0.0001 ||
        !config.bgInsertThicknessMm.isFinite ||
        config.bgInsertThicknessMm < 0.2 || config.bgInsertThicknessMm > 2.0) {
      throw ArgumentError('Experimental integrated backgrounds require 50 mm pitch, '
          '12 mm frame depth and 0.2–2.0 mm background thickness.');
    }
  }

  static int _integratedCount(List<_FinalPlate> plates) => plates.fold(0,
      (n, p) => n + p.copies * p.frameInstances.fold(0,
          (m, i) => m + i.source.integratedBackgroundCount));

  static double _backgroundTowerDepth(int colours, Map<String, dynamic> settings) {
    final volumes = (settings['filament_prime_volume'] as List?) ?? const [];
    final volume = volumes.fold<double>(60, (v, n) => math.max(v, double.tryParse('$n') ?? 60));
    return math.max(60, (colours * volume / (24 * 0.2) + 24).ceilToDouble());
  }

  static List<Rect> _backgroundTowerRegions(KumikoProject project,
      ThreeMfExportOptions options, double bed, Map<String, dynamic> settings) {
    if (!options.integrateBackgroundTriangles ||
        options.backgroundIntegrationMode != BackgroundIntegrationMode.preserveColors) {
      return const [];
    }
    final cfg = project.config;
    final colours = {colorToHex(cfg.frameColor),
      for (final c in KumikoGrid.fromConfig(cfg).cells)
        colorToHex(project.cells[c.key]?.bgColor ?? cfg.defaultBgColor)};
    if (colours.length == 1) return const [];
    final depth = math.min(bed - 4, _backgroundTowerDepth(colours.length, settings));
    return [Rect.fromLTWH(bed - 34, bed - depth - 2, 32, depth)];
  }

  static void _configureBackgroundTower(Map<String, dynamic> settings,
      List<_FinalPlate> plates, double bed) {
    final colours = <String>{};
    for (final plate in plates) {
      for (final instance in plate.frameInstances) {
        if (instance.source.colorPatches.any((p) => p.color != plate.filamentColor)) {
          colours.add(colorToHex(plate.filamentColor));
          colours.addAll(instance.source.colorPatches.map((p) => colorToHex(p.color)));
        }
      }
    }
    if (colours.length < 2) return;
    final depth = math.min(bed - 4, _backgroundTowerDepth(colours.length, settings));
    settings['enable_prime_tower'] = '1';
    settings['prime_tower_width'] = '24';
    settings['prime_tower_brim_width'] = '3';
    settings['wipe_tower_rotation_angle'] = '0';
    settings['wipe_tower_x'] = List<String>.filled(plates.length, '${bed - 30}');
    settings['wipe_tower_y'] = List<String>.filled(plates.length, '${bed - depth + 3}');
  }

  /// New meshes use template world coordinates with an identity root transform.
  /// Never mutate the shared template cache: toggling the option off must recover
  /// the exact original mesh, including original part IDs and settings.
  static _TemplateRootObject _integrateBackgrounds(
    _TemplateRootObject source, double backgroundThicknessMm,
  ) {
    final verts = <Vec3>[];
    final tris = <Tri3>[];
    final slices = <ComponentMeshSlice>[];
    final components = <_RootComponent>[];
    final generated = <String, Mesh3D>{};
    final partsXml = StringBuffer();
    var count = 0;
    for (final slice in source.componentSlices) {
      final localVerts = <Vec3>[];
      final localTris = <Tri3>[];
      final remap = <int, int>{};
      int local(int i) => remap.putIfAbsent(i, () {
        localVerts.add(source.worldVerts[i]);
        return localVerts.length - 1;
      });
      for (var ti = slice.triStart; ti < slice.triStart + slice.triCount; ti++) {
        final t = source.worldTris[ti];
        localTris.add(Tri3(local(t.v1), local(t.v2), local(t.v3)));
      }
      final result = integrateTriangleBackings(Mesh3D(
        name: source.name, vertices: localVerts, triangles: localTris,
        widthMm: slice.widthMm, depthMm: slice.depthMm,
        heightMm: slice.heightMm,
      ), backgroundThicknessMm: backgroundThicknessMm);
      count += result.count;
      final mesh = result.mesh;
      final sid = 1000000 + source.id * 100 + slice.componentIndex;
      final path = '/3D/Objects/kmk_backed_${source.id}_${slice.componentIndex}.model';
      components.add(_RootComponent(subModelPath: path, subObjectId: sid,
          transform: _Mat34.identity()));
      generated[path] = mesh;
      final vOff = verts.length;
      slices.add(ComponentMeshSlice(componentIndex: slice.componentIndex,
          subObjectId: sid, triStart: tris.length, triCount: mesh.triangles.length,
          minX: slice.minX, maxX: slice.maxX, minY: slice.minY, maxY: slice.maxY,
          minZ: slice.minZ, maxZ: slice.maxZ));
      verts.addAll(mesh.vertices);
      tris.addAll(mesh.triangles.map((t) => Tri3(t.v1 + vOff, t.v2 + vOff, t.v3 + vOff)));
      partsXml.writeln('''<part id="$sid" subtype="normal_part">
        <metadata key="name" value="Integrated comb ${source.id}-${slice.componentIndex}"/>
        <metadata key="extruder" value="1"/>
        <metadata key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/>
      </part>''');
    }
    if (count == 0) return source;
    final name = '${source.name} Integrated BG ${backgroundThicknessMm.toStringAsFixed(3)}';
    final metadata = source.settingsElement?.findElements('metadata')
        .where((m) => m.getAttribute('face_count') == null &&
            !const {'name', 'extruder'}.contains(m.getAttribute('key')))
        .map((m) => m.toXmlString()).join('\n') ?? '';
    final settings = XmlDocument.parse('''<object id="${source.id}">
      <metadata key="name" value="${_xmlEscape(name)}"/>
      <metadata key="extruder" value="1"/>
      $metadata
      <metadata face_count="${tris.length}"/>
      $partsXml
    </object>''').rootElement;
    return _TemplateRootObject(id: source.id, components: components,
        buildTransform: _Mat34.identity(), printable: source.printable,
        settingsElement: settings, name: name, worldVerts: verts, worldTris: tris,
        componentSlices: slices, minX: source.minX, maxX: source.maxX,
        minY: source.minY, maxY: source.maxY, minZ: source.minZ, maxZ: source.maxZ,
        generatedMeshes: generated, integratedBackgroundCount: count,
        preBackingSource: source);
  }

  static _TemplateRootObject _colourBackgroundInstance(
    _TemplateRootObject source, {
    required int variantId,
    required PanelConfig config,
    required BackingColorChoice? Function(int, TriangleBacking) choose,
    required int Function(String) registerFilament,
    required int Function() allocateId,
  }) {
    final verts = <Vec3>[];
    final tris = <Tri3>[];
    final slices = <ComponentMeshSlice>[];
    final components = <_RootComponent>[];
    final generated = <String, Mesh3D>{};
    final patches = <MeshColorPatch>[];
    final partsXml = StringBuffer();
    final key = '${source.id}_v$variantId';
    int addVolume(Mesh3D mesh, int extruder, String label) {
      final id = allocateId();
      final path = '/3D/Objects/kmk_colour_${key}_${components.length}.model';
      generated[path] = mesh;
      components.add(_RootComponent(subModelPath: path, subObjectId: id,
          transform: _Mat34.identity()));
      partsXml.writeln('''<part id="$id" subtype="normal_part">
        <metadata key="name" value="${_xmlEscape(label)}"/>
        <metadata key="extruder" value="$extruder"/>
        <metadata key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/>
      </part>''');
      return id;
    }
    for (final slice in source.componentSlices) {
      final localVerts = <Vec3>[];
      final localTris = <Tri3>[];
      final remap = <int, int>{};
      int local(int i) => remap.putIfAbsent(i, () {
        localVerts.add(source.worldVerts[i]);
        return localVerts.length - 1;
      });
      for (var ti = slice.triStart; ti < slice.triStart + slice.triCount; ti++) {
        final t = source.worldTris[ti];
        localTris.add(Tri3(local(t.v1), local(t.v2), local(t.v3)));
      }
      final result = colorTriangleBackings(Mesh3D(name: source.name,
          vertices: localVerts, triangles: localTris,
          widthMm: slice.widthMm, depthMm: slice.depthMm,
          heightMm: slice.heightMm),
          thicknessMm: config.bgInsertThicknessMm, frameColor: config.frameColor,
          choose: (backing) => choose(slice.componentIndex, backing));
      final frameId = addVolume(result.frame, 1, 'Comb ${source.id}-${slice.componentIndex}');
      for (final part in result.parts) {
        addVolume(part.mesh, registerFilament(colorToHex(part.choice.color)),
            'Background ${part.choice.cellKey}');
      }
      patches.addAll(result.patches);
      final mesh = result.combined;
      final off = verts.length;
      slices.add(ComponentMeshSlice(componentIndex: slice.componentIndex,
          subObjectId: frameId, triStart: tris.length, triCount: mesh.triangles.length,
          minX: slice.minX, maxX: slice.maxX, minY: slice.minY, maxY: slice.maxY,
          minZ: slice.minZ, maxZ: slice.maxZ));
      verts.addAll(mesh.vertices);
      tris.addAll(mesh.triangles.map((t) => Tri3(off+t.v1,off+t.v2,off+t.v3)));
    }
    if (patches.isEmpty) return source;
    final name = '${source.name} Integrated BG $variantId';
    final metadata = source.settingsElement?.findElements('metadata')
        .where((m) => m.getAttribute('face_count') == null &&
            !const {'name', 'extruder'}.contains(m.getAttribute('key')))
        .map((m) => m.toXmlString()).join('\n') ?? '';
    final settings = XmlDocument.parse('''<object id="${source.id}">
      <metadata key="name" value="${_xmlEscape(name)}"/>
      <metadata key="extruder" value="1"/>
      $metadata
      <metadata face_count="${generated.values.fold<int>(0, (n,m) => n+m.triangles.length)}"/>
      $partsXml
    </object>''').rootElement;
    return _TemplateRootObject(id: source.id, components: components,
        buildTransform: _Mat34.identity(), printable: source.printable,
        settingsElement: settings, name: name, worldVerts: verts, worldTris: tris,
        componentSlices: slices, minX: source.minX, maxX: source.maxX,
        minY: source.minY, maxY: source.maxY, minZ: source.minZ, maxZ: source.maxZ,
        generatedMeshes: generated, integratedBackgroundCount: patches.length,
        variantKey: key, colorPatches: patches, preBackingSource: source);
  }

  static ThreeMfExportResult _backingAssemblyPreview(
    _FrameTemplateIndex frameIdx, List<_FinalPlate> plates,
    List<String> filamentColors, double stride,
  ) {
    // Pack with every opening filled so no other part can occupy space needed
    // by a selected backing. Register colours using the original CAD geometry.
    final originals = [for (final p in plates) _FinalPlate(
      name: p.name, category: p.category, filamentColor: p.filamentColor,
      filamentName: p.filamentName, settings: p.settings, isFramePlate: p.isFramePlate,
      frameInstances: [for (final i in p.frameInstances) _PlacedTemplateInstance(
        source: i.source.preBackingSource ?? i.source, sourcePlateId: i.sourcePlateId,
        sourceTag: i.sourceTag, plateLocalTransform: i.plateLocalTransform,
        localCenterX: i.localCenterX, localCenterY: i.localCenterY, rotZDeg: i.rotZDeg,
      )],
    )];
    return _serializePlates(frameIdx: frameIdx, finalPlates: originals,
        insertMeshes: const {}, filamentColors: filamentColors, stride: stride,
        encodeZip: false);
  }

  static Set<String> _applyBackgroundColours({
    required KumikoProject project, required ThreeMfExportOptions options,
    required _FrameTemplateIndex frameIdx, required List<_FinalPlate> plates,
    required ThreeMfExportResult preview, required AssemblyBlowoutPlan assembly,
    required int Function(String) registerFilament,
  }) {
    final cfg = project.config, grid = assembly.grid;
    final pieces = {for (final p in assembly.pieces)
      (p.plateId, p.itemIndex, p.componentIndex): p};
    final visited = <String>{}, integrated = <String>{};
    var nextId = 2000000, variant = 0;
    for (var pi = 0; pi < plates.length; pi++) {
      final plate = plates[pi];
      final instances = <_PlacedTemplateInstance>[];
      for (var ii = 0; ii < plate.frameInstances.length; ii++) {
        final instance = plate.frameInstances[ii];
        final original = instance.source.preBackingSource ?? instance.source;
        final item = preview.plates[pi].items[ii];
        final mesh = preview.meshes[item.meshKey]!;
        final backed = _colourBackgroundInstance(original,
            variantId: variant++, config: cfg,
            registerFilament: registerFilament, allocateId: () => nextId++,
            choose: (component, backing) {
              final piece = pieces[(pi+1,ii,component)] ?? pieces[(pi+1,ii,null)];
              if (piece == null) {
                throw StateError('Missing assembly position for a background.');
              }
              final p = AssemblyBlowoutBuilder.meshPointInPanel(mesh, piece,
                  Vec3(backing.center.x-original.centerX,
                      backing.center.y-original.centerY, backing.center.z-original.minZ));
              final cell = grid.hitTest(p);
              if (cell == null || cell.isHalf != backing.isHalf || !visited.add(cell.key)) {
                throw StateError('Background could not be uniquely mapped to its painted cell '
                    '(part ${original.id}, point $p, cell ${cell?.key}).');
              }
              final color = project.cells[cell.key]?.bgColor ?? cfg.defaultBgColor;
              if (options.backgroundIntegrationMode == BackgroundIntegrationMode.matchingFrame &&
                  color != cfg.frameColor) {
                return null;
              }
              integrated.add(cell.key);
              return (color: color, cellKey: cell.key);
            });
        final tr = _Mat34.translation(instance.localCenterX, instance.localCenterY, 0)
            .multiply(_Mat34.rotationZ(instance.rotZDeg * math.pi / 180))
            .multiply(_Mat34.translation(-backed.centerX, -backed.centerY, 0))
            .multiply(backed.buildTransform);
        instances.add(_PlacedTemplateInstance(source: backed,
            sourcePlateId: instance.sourcePlateId, sourceTag: instance.sourceTag,
            plateLocalTransform: tr, localCenterX: instance.localCenterX,
            localCenterY: instance.localCenterY, rotZDeg: instance.rotZDeg));
      }
      plates[pi] = _FinalPlate(name: plate.name, category: plate.category,
          filamentColor: plate.filamentColor, filamentName: plate.filamentName,
          settings: plate.settings, isFramePlate: true, frameInstances: instances);
    }
    if (visited.length != grid.cells.length) {
      throw StateError('Only ${visited.length} of ${grid.cells.length} backgrounds were mapped.');
    }
    return integrated;
  }

  static _TemplateRootObject _retainPhysicalComponents(
    _TemplateRootObject source, Set<int> keep,
  ) {
    final verts=<Vec3>[], tris=<Tri3>[], slices=<ComponentMeshSlice>[];
    final retained=source.componentSlices.where((s)=>keep.contains(s.componentIndex)).toList();
    final ids=retained.map((s)=>s.subObjectId).toSet();
    for(final slice in retained) {
      final map=<int,int>{};
      int vertex(int i)=>map.putIfAbsent(i,(){verts.add(source.worldVerts[i]);return verts.length-1;});
      final start=tris.length;
      for(var i=slice.triStart;i<slice.triStart+slice.triCount;i++) {
        final t=source.worldTris[i];tris.add(Tri3(vertex(t.v1),vertex(t.v2),vertex(t.v3)));
      }
      slices.add(ComponentMeshSlice(componentIndex:slice.componentIndex,subObjectId:slice.subObjectId,
          triStart:start,triCount:tris.length-start,minX:slice.minX,maxX:slice.maxX,
          minY:slice.minY,maxY:slice.maxY,minZ:slice.minZ,maxZ:slice.maxZ));
    }
    final components=source.components.where((c)=>ids.contains(c.subObjectId)).toList();
    final settings=source.settingsElement?.copy();
    if(settings!=null) {
      settings.children.removeWhere((n)=>n is XmlElement&&n.name.local=='part'&&!ids.contains(int.tryParse(n.getAttribute('id')??'')));
      for(final m in settings.findElements('metadata')) {
        if(m.getAttribute('face_count')!=null)m.setAttribute('face_count','${tris.length}');
      }
    }
    return _TemplateRootObject(id:source.id,components:components,buildTransform:source.buildTransform,
        printable:source.printable,settingsElement:settings,name:source.name,
        worldVerts:verts,worldTris:tris,componentSlices:slices,
        minX:verts.map((v)=>v.x).reduce(math.min),maxX:verts.map((v)=>v.x).reduce(math.max),
        minY:verts.map((v)=>v.y).reduce(math.min),maxY:verts.map((v)=>v.y).reduce(math.max),
        minZ:verts.map((v)=>v.z).reduce(math.min),maxZ:verts.map((v)=>v.z).reduce(math.max),
        generatedMeshes:{for(final c in components) if(source.generatedMeshes.containsKey(c.subModelPath))
          c.subModelPath:source.generatedMeshes[c.subModelPath]!},
        integratedBackgroundCount:source.integratedBackgroundCount,
        variantKey:'${source.meshVariantKey}_components_${(keep.toList()..sort()).join('_')}',suppressBrimEars:true,
        preBackingSource:source.preBackingSource==null?null:_retainPhysicalComponents(source.preBackingSource!,keep));
  }

  static List<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>> _staggeredBorderDemands({
    required KumikoProject project, required List<_FinalPlate> plates,
    required ThreeMfExportResult preview, required AssemblyBlowoutPlan assembly,
  }) {
    final revised=buildStaggeredBorders(assembly:assembly,preview:preview,clipper:clipMeshByYPlane);
    final removed=<(int,int),Set<int>>{};
    for(final p in assembly.pieces.where((p)=>!p.isRearPart && isOuterBorderRole(p.role))) {
      removed.putIfAbsent((p.plateId,p.itemIndex),()=>{}).add(p.componentIndex??0);
    }
    final demands=<PackDemand<({_TemplateRootObject obj,int sourcePlateId,String tag})>>[];
    for(var pi=0;pi<plates.length;pi++) {
      for(var ii=0;ii<plates[pi].frameInstances.length;ii++) {
        final i=plates[pi].frameInstances[ii];
        var src=i.source;
        final drop=removed[(pi+1,ii)];
        if(drop!=null) {
          final keep=src.componentSlices.map((s)=>s.componentIndex).where((n)=>!drop.contains(n)).toSet();
          if(keep.isEmpty)continue;
          src=_retainPhysicalComponents(src,keep);
        }
        demands.add(PackDemand(prototype:_buildPrototype('staggered',src,i.sourceTag),
            payload:(obj:src,sourcePlateId:i.sourcePlateId,tag:i.sourceTag),quantity:1));
      }
    }
    var nextId=4000000;
    final configuration=jsonEncode(project.config.toJson());
    for(var index=0;index<revised.length;index++) {
      final p=revised[index];
      final item=preview.plates.firstWhere((b)=>b.plateId==p.owner.plateId).items[p.owner.itemIndex];
      final originalSource=plates[p.owner.plateId-1].frameInstances[p.owner.itemIndex].source;
      final printMetadata=originalSource.settingsElement?.findElements('metadata')
          .where((m)=>m.getAttribute('face_count')==null &&
              !const {'name','extruder'}.contains(m.getAttribute('key')))
          .map((m)=>m.toXmlString()).join('\n') ?? '';
      final components=<_RootComponent>[], generated=<String,Mesh3D>{};
      final verts=<Vec3>[],tris=<Tri3>[];
      final parts=StringBuffer();
      for(var j=0;j<p.volumes.length;j++) {
        final mesh=p.volumes[j],id=nextId++;
        final path='/3D/Objects/kmk_staggered_border_${index}_$j.model';
        generated[path]=mesh;
        components.add(_RootComponent(subModelPath:path,subObjectId:id,transform:_Mat34.identity()));
        final offset=verts.length;verts.addAll(mesh.vertices);
        tris.addAll(mesh.triangles.map((t)=>Tri3(t.v1+offset,t.v2+offset,t.v3+offset)));
        parts.writeln('<part id="$id" subtype="normal_part"><metadata key="name" value="Border section ${j+1}"/>'
            '<metadata key="extruder" value="1"/><metadata key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/></part>');
      }
      final name='Staggered ${p.owner.side.name} ${p.owner.shortLabel} ${index+1}';
      final settings=XmlDocument.parse('<object id="${item.sourceObjectId}"><metadata key="name" value="${_xmlEscape(name)}"/>'
          '<metadata key="extruder" value="1"/>$printMetadata<metadata face_count="${tris.length}"/>$parts</object>').rootElement;
      final source=_TemplateRootObject(id:item.sourceObjectId!,components:components,
          buildTransform:_Mat34.identity(),printable:true,settingsElement:settings,name:name,
          worldVerts:verts,worldTris:tris,componentSlices:const [],
          minX:verts.map((v)=>v.x).reduce(math.min),maxX:verts.map((v)=>v.x).reduce(math.max),
          minY:verts.map((v)=>v.y).reduce(math.min),maxY:verts.map((v)=>v.y).reduce(math.max),
          minZ:verts.map((v)=>v.z).reduce(math.min),maxZ:verts.map((v)=>v.z).reduce(math.max),
          generatedMeshes:generated,variantKey:'border_${index}_$configuration',borderPlacement:p.placement);
      demands.add(PackDemand(prototype:_buildPrototype('staggered',source,'Staggered Borders'),
          payload:(obj:source,sourcePlateId:p.owner.sourcePlateId,tag:'Staggered Borders'),quantity:1));
    }
    return demands;
  }

  static _FinalPlate _buildFinalFramePlate({
    required int bIdx,
    required PackedBed<({_TemplateRootObject obj, int sourcePlateId, String tag})> bed,
    required Color frameColor,
    required String frameName,
  }) {
    final instances = <_PlacedTemplateInstance>[];
    final tagCounts = <String, int>{};
    final tagArea = <String, double>{};

    for (final p in bed.placements) {
      final obj = p.payload.obj;
      tagCounts[p.payload.tag] = (tagCounts[p.payload.tag] ?? 0) + 1;
      tagArea[p.payload.tag] =
          math.max(tagArea[p.payload.tag] ?? 0, obj.width * obj.depth);
      final rad = p.rotZDeg * math.pi / 180.0;
      final localTr = _Mat34.translation(p.centerXMm, p.centerYMm, 0)
          .multiply(_Mat34.rotationZ(rad))
          .multiply(_Mat34.translation(-obj.centerX, -obj.centerY, 0))
          .multiply(obj.buildTransform);
      instances.add(_PlacedTemplateInstance(
        source: obj,
        sourcePlateId: p.payload.sourcePlateId,
        sourceTag: p.payload.tag,
        plateLocalTransform: localTr,
        localCenterX: p.centerXMm,
        localCenterY: p.centerYMm,
        rotZDeg: p.rotZDeg,
      ));
    }

    // Part types only (largest first); the only count in a plate name is
    // its "Nx" print count.
    final sortedTags = tagCounts.entries.toList()
      ..sort((a, b) => tagArea[b.key]!.compareTo(tagArea[a.key]!));
    final summary = sortedTags.take(3).map((e) => e.key).join(', ');
    final more =
        sortedTags.length > 3 ? ' +${sortedTags.length - 3} more' : '';
    final utilPct = (bed.utilizationRatio * 100).round();

    return _FinalPlate(
      name: '$summary$more ($utilPct% bed)',
      category: 'Frame Components',
      filamentColor: frameColor,
      filamentName: frameName,
      settings: ThreeMfPrintSettings.subpanel,
      isFramePlate: true,
      frameInstances: instances,
    );
  }

  static void _appendBgPlates({
    required _InsertsTemplateIndex insertsIdx,
    required PanelCalculationResult calc,
    Map<String, TriangleCellDesign> cells = const {},
    Set<String> omittedCells = const {},
    required PanelConfig config,
    required double physicalBed,
    required ThreeMfExportOptions options,
    required double scaleXY,
    required Map<String, Mesh3D> insertMeshes,
    required int Function(String hex) registerFilament,
    required List<_FinalPlate> finalPlates,
  }) {
    final bgOid = MakerWorldInsertsSpec.bgTriangleObjectId;
    final rawBg = insertsIdx.resolveInsert(bgOid);
    if (rawBg == null) {
      throw StateError(
        'Official Inserts.3mf is missing BG triangle oid=$bgOid.',
      );
    }
    final bgScaleZ = config.bgInsertThicknessMm / 0.6;
    final bgAligned = _buildAlignedInsertMesh(
      rawBg,
      sourceOffset: insertsIdx.sourceOffsetFor(bgOid),
      makerWorldNumber: 0,
      name: 'BG_Triangle_Full',
      scaleXY: scaleXY,
      scaleZ: bgScaleZ,
    );
    final fullBgMesh = _recenterMeshXY(bgAligned, name: 'BG_Triangle_Full');
    final halfBgLeftMesh = clipMeshByYPlane(
      bgAligned,
      keepPositiveY: true,
      name: 'BG_Triangle_HalfL',
    );
    final halfBgRightMesh = clipMeshByYPlane(
      bgAligned,
      keepPositiveY: false,
      name: 'BG_Triangle_HalfR',
    );
    insertMeshes['bg_full'] = fullBgMesh;
    insertMeshes['bg_half_left'] = halfBgLeftMesh;
    insertMeshes['bg_half_right'] = halfBgRightMesh;

    final counts = Map.of(calc.bgColorCounts);
    final grid = KumikoGrid.fromConfig(config);
    for (final key in omittedCells) {
      final cell = grid.cellByKey[key]!;
      final hex = colorToHex(cells[key]?.bgColor ?? config.defaultBgColor);
      final old = counts[hex]!;
      counts[hex] = (color: old.color,
          fullCount: old.fullCount - (cell.isHalf ? 0 : 1),
          halfCount: old.halfCount - (cell.isHalf ? 1 : 0),
          leftHalfCount: old.leftHalfCount - (cell.halfKind == CellHalfKind.leftHalf ? 1 : 0),
          rightHalfCount: old.rightHalfCount - (cell.halfKind == CellHalfKind.rightHalf ? 1 : 0));
    }
    for (final entry in counts.entries) {
      if (entry.value.fullCount + entry.value.halfCount == 0) continue;
      final colorHex = entry.key;
      final data = entry.value;
      final extIdx = registerFilament(colorHex);
      final colorName = nearestFilamentName(data.color);
      // Preserve both scalene 30-60-90 BG hands separately so the 0.4mm raised
      // perimeter rim always faces +Z without ever flipping a BG piece upside down.
      final leftCount = (data.leftHalfCount == 0 && data.rightHalfCount == 0)
          ? data.halfCount
          : data.leftHalfCount;
      final rightCount = (data.leftHalfCount == 0 && data.rightHalfCount == 0)
          ? 0
          : data.rightHalfCount;
      final toPack = <({String key, String name, Mesh3D mesh})>[
        for (var i = 0; i < data.fullCount; i++)
          (key: 'bg_full', name: 'BG_Full_${i + 1}', mesh: fullBgMesh),
        for (var i = 0; i < leftCount; i++)
          (
            key: 'bg_half_left',
            name: 'BG_HalfL_${i + 1}',
            mesh: halfBgLeftMesh,
          ),
        for (var i = 0; i < rightCount; i++)
          (
            key: 'bg_half_right',
            name: 'BG_HalfR_${i + 1}',
            mesh: halfBgRightMesh,
          ),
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
          name: 'BG Triangles - $colorName',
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

  static void _collectPatternInsertPackItems({
    required _InsertsTemplateIndex insertsIdx,
    required InsertGroupSummary group,
    required double scaleXY,
    required double scaleZ,
    required Map<String, Mesh3D> insertMeshes,
    required List<({String key, String name, Mesh3D mesh})> toPack,
  }) {
    final pat = kKumikoPatternById[group.patternId];
    if (pat == null || pat.makerWorldNumber <= 0) return;
    final mwNum = pat.makerWorldNumber;
    final insertOid = MakerWorldInsertsSpec.patternObjectIds[mwNum];
    final rawMesh =
        insertOid != null ? insertsIdx.resolveInsert(insertOid) : null;
    if (rawMesh == null || insertOid == null) return;
    final srcOffset = insertsIdx.sourceOffsetFor(insertOid);
    final safePatLabel = _sanitizeBambuName(pat.makerWorldLabel);

    // Full inserts: chiral patterns (#32) preserve explicit mirrored variants;
    // bilaterally symmetric patterns share one canonical full mesh.
    final isChiral = MakerWorldInsertsSpec.chiralPatternNumbers.contains(mwNum);
    final mirFullCount = isChiral ? group.mirroredFullCount : 0;
    final normFullCount = math.max(0, group.fullCount - mirFullCount);

    if (normFullCount > 0) {
      final fullKey = 'mw_insert_${mwNum}_full';
      final fullMesh = insertMeshes.putIfAbsent(
        fullKey,
        () => _recenterMeshXY(
          _buildAlignedInsertMesh(
            rawMesh,
            sourceOffset: srcOffset,
            makerWorldNumber: mwNum,
            name: 'Insert_${mwNum}_Full',
            scaleXY: scaleXY,
            scaleZ: scaleZ,
          ),
          name: 'Insert_${mwNum}_Full',
        ),
      );
      for (var i = 0; i < normFullCount; i++) {
        toPack.add((
          key: fullKey,
          name: '${safePatLabel}_Full_${i + 1}',
          mesh: fullMesh,
        ));
      }
    }

    if (mirFullCount > 0) {
      final mirFullKey = 'mw_insert_${mwNum}_full_m';
      final mirFullMesh = insertMeshes.putIfAbsent(
        mirFullKey,
        () => _recenterMeshXY(
          _buildAlignedInsertMesh(
            rawMesh,
            sourceOffset: srcOffset,
            makerWorldNumber: mwNum,
            name: 'Insert_${mwNum}_FullM',
            scaleXY: scaleXY,
            scaleZ: scaleZ,
            mirrored: true,
          ),
          name: 'Insert_${mwNum}_FullM',
        ),
      );
      for (var i = 0; i < mirFullCount; i++) {
        toPack.add((
          key: mirFullKey,
          name: '${safePatLabel}_FullM_${i + 1}',
          mesh: mirFullMesh,
        ));
      }
    }

    // Half inserts: aggregate per canonicalized (halfKind, rotationSteps, mirrored)
    // variant so each half-cell is sliced along its exact 30-60-90 altitude!
    final effectiveVariants = <InsertHalfVariant, int>{};
    if (group.halfVariants.isNotEmpty) {
      for (final entry in group.halfVariants.entries) {
        if (entry.value <= 0) continue;
        final v = entry.key;
        final canon = MakerWorldInsertsSpec.canonicalizeHalfTransform(
          mwNum,
          rotationSteps: v.rotationSteps,
          mirrored: v.mirrored,
        );
        final eff = InsertHalfVariant(
          halfKind: v.halfKind,
          rotationSteps: canon.rotationSteps,
          mirrored: canon.mirrored,
        );
        effectiveVariants[eff] = (effectiveVariants[eff] ?? 0) + entry.value;
      }
    } else {
      // Fallback for manually constructed InsertGroupSummary without halfVariants
      if (group.leftHalfCount > 0) {
        effectiveVariants[const InsertHalfVariant(
          halfKind: CellHalfKind.leftHalf,
          rotationSteps: 0,
        )] = group.leftHalfCount;
      }
      if (group.rightHalfCount > 0) {
        effectiveVariants[const InsertHalfVariant(
          halfKind: CellHalfKind.rightHalf,
          rotationSteps: 0,
        )] = group.rightHalfCount;
      }
    }

    // Deterministic order: leftHalf then rightHalf, then rot 0/1/2, then mirrored
    final sortedVariants = effectiveVariants.entries.toList()
      ..sort((a, b) {
        final hk = a.key.halfKind.index.compareTo(b.key.halfKind.index);
        if (hk != 0) return hk;
        final r = a.key.rotationSteps.compareTo(b.key.rotationSteps);
        if (r != 0) return r;
        return (a.key.mirrored ? 1 : 0).compareTo(b.key.mirrored ? 1 : 0);
      });

    for (final entry in sortedVariants) {
      final v = entry.key;
      final count = entry.value;
      final isLeft = v.halfKind == CellHalfKind.leftHalf;
      final sideTag = isLeft ? 'half_l' : 'half_r';
      final sideLabel = isLeft ? 'HalfL' : 'HalfR';
      final mirTag = v.mirrored ? '_m' : '';
      final mirLabel = v.mirrored ? 'M' : '';
      final rotTag = v.rotationSteps == 0 ? '' : '_r${v.rotationSteps}';
      final rotLabel = v.rotationSteps == 0 ? '' : '_R${v.rotationSteps}';
      final meshKey = 'mw_insert_${mwNum}_$sideTag$rotTag$mirTag';
      final mesh = insertMeshes.putIfAbsent(meshKey, () {
        final aligned = _buildAlignedInsertMesh(
          rawMesh,
          sourceOffset: srcOffset,
          makerWorldNumber: mwNum,
          name: 'Insert_${mwNum}_${sideLabel}_Aligned',
          scaleXY: scaleXY,
          scaleZ: scaleZ,
          rotationSteps: v.rotationSteps,
          mirrored: v.mirrored,
        );
        return clipMeshByYPlane(
          aligned,
          keepPositiveY: isLeft,
          name: 'Insert_${mwNum}_$sideLabel$rotLabel$mirLabel',
        );
      });
      if (!mesh.isEmpty) {
        for (var i = 0; i < count; i++) {
          toPack.add((
            key: meshKey,
            name: '${safePatLabel}_$sideLabel$rotLabel${mirLabel}_${i + 1}',
            mesh: mesh,
          ));
        }
      }
    }
  }

  static void _appendPatternInsertPlates({
    required _InsertsTemplateIndex insertsIdx,
    required PanelCalculationResult calc,
    required double physicalBed,
    required ThreeMfExportOptions options,
    required double scaleXY,
    required double scaleZ,
    required Map<String, Mesh3D> insertMeshes,
    required int Function(String hex) registerFilament,
    required List<_FinalPlate> finalPlates,
  }) {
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
        _collectPatternInsertPackItems(
          insertsIdx: insertsIdx,
          group: g,
          scaleXY: scaleXY,
          scaleZ: scaleZ,
          insertMeshes: insertMeshes,
          toPack: toPack,
        );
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
          name: 'Pattern Inserts - $colorName',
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

  static ThreeMfExportResult _serializePlates({
    required _FrameTemplateIndex frameIdx,
    required List<_FinalPlate> finalPlates,
    required Map<String, Mesh3D> insertMeshes,
    required List<String> filamentColors,
    required double stride,
    required bool encodeZip,
  }) {
    final totalPlates = finalPlates.length;
    final gridCols = math.max(1, math.sqrt(totalPlates).ceil());

    var nextSubMeshId = math.max(10000, frameIdx.maxLoadedSubObjectId + 1);
    final insertSubInfo =
        <String, ({String path, int subObjId, Mesh3D mesh})>{};
    var insertFileCounter = 1;
    for (final entry in insertMeshes.entries) {
      final path = '/3D/Objects/kmk_insert_${insertFileCounter++}.model';
      final sid = nextSubMeshId++;
      insertSubInfo[entry.key] = (path: path, subObjId: sid, mesh: entry.value);
    }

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

    final framePreviewCache = <String, Mesh3D>{};
    final copyCounters = <(int, int), int>{};
    Mesh3D previewMeshFor(_TemplateRootObject src) {
      return framePreviewCache.putIfAbsent(src.meshVariantKey, () {
        final cx = src.centerX;
        final cy = src.centerY;
        final mz = src.minZ;
        final centeredVerts = [
          for (final v in src.worldVerts) Vec3(v.x - cx, v.y - cy, v.z - mz),
        ];
        final centeredSlices = [
          for (final s in src.componentSlices)
            ComponentMeshSlice(
              componentIndex: s.componentIndex,
              subObjectId: s.subObjectId,
              triStart: s.triStart,
              triCount: s.triCount,
              minX: s.minX - cx,
              maxX: s.maxX - cx,
              minY: s.minY - cy,
              maxY: s.maxY - cy,
              minZ: s.minZ - mz,
              maxZ: s.maxZ - mz,
            ),
        ];
        return Mesh3D(
          name: src.name,
          vertices: centeredVerts,
          triangles: src.worldTris,
          widthMm: src.width,
          depthMm: src.depth,
          heightMm: src.height,
          componentSlices: centeredSlices,
          borderPlacement: src.borderPlacement,
          colorPatches: [for (final p in src.colorPatches) MeshColorPatch(
            color: p.color, cellKey: p.cellKey,
            polygon: [for (final v in p.polygon) Offset(v.dx-cx, v.dy-cy)],
          )],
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
          totalInstances++;
          for (final c in src.components) {
            usedSubModelPaths.add(c.subModelPath);
          }

          if (encodeZip) {
            final rootId = nextRootId++;
            final identifyId = nextIdentifyId++;
            final srcBrim = src.generatedMeshes.isEmpty && !src.suppressBrimEars
                ? frameIdx.brimEarBySourceRootId[src.id] : null;
            if (srcBrim != null) {
              brimEarLines.add('object_id=$rootId|$srcBrim');
            }
            final worldTr = toWorld.multiply(inst.plateLocalTransform);
            final worldTrAttr = worldTr.toAttr();

            rootResourcesBuf.writeln(
              '  <object id="$rootId" p:UUID="${_uuid.v4()}" type="model">',
            );
            rootResourcesBuf.writeln('   <components>');
            for (final c in src.components) {
              rootResourcesBuf.writeln(
                '    <component p:path="${_xmlEscape(c.subModelPath)}" objectid="${c.subObjectId}" transform="${c.transform.toAttr()}"/>',
              );
            }
            rootResourcesBuf.writeln('   </components>');
            rootResourcesBuf.writeln('  </object>');

            rootBuildBuf.writeln(
              '  <item objectid="$rootId" p:UUID="${_uuid.v4()}" transform="$worldTrAttr" printable="1"/>',
            );

            if (src.settingsElement != null) {
              final cloned = src.settingsElement!.copy();
              cloned.setAttribute('id', '$rootId');
              for (final md in cloned.findAllElements('metadata')) {
                if (md.getAttribute('key') == 'name') {
                  final rawVal = md.getAttribute('value');
                  if (rawVal != null) {
                    md.setAttribute('value', _sanitizeBambuName(rawVal));
                  }
                }
              }
              configObjectsBuf.writeln(cloned.toXmlString(pretty: true));
            } else {
              configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="${_xmlEscape(_sanitizeBambuName(src.name))}"/>
    <metadata key="extruder" value="1"/>
  </object>''');
            }

            plateInstancesXml.writeln('''    <model_instance>
      <metadata key="object_id" value="$rootId"/>
      <metadata key="instance_id" value="0"/>
      <metadata key="identify_id" value="$identifyId"/>
    </model_instance>''');

            configAssembleBuf.writeln(
              '    <assemble_item object_id="$rootId" instance_id="0" transform="$worldTrAttr" offset="0 0 0"/>',
            );
          }

          final pKey = 'tpl_obj_${src.meshVariantKey}';
          uiMeshes.putIfAbsent(pKey, () => previewMeshFor(src));
          final copyKey = (inst.sourcePlateId, src.id);
          final cIdx = copyCounters[copyKey] ?? 0;
          copyCounters[copyKey] = cIdx + 1;
          uiItems.add(PlacedPlateItem(
            meshKey: pKey,
            displayName: src.name,
            xMm: inst.localCenterX,
            yMm: inst.localCenterY,
            rotZDeg: inst.rotZDeg,
            extruderIndex: 1,
            settings: fp.settings,
            sourcePlateId: inst.sourcePlateId,
            sourceObjectId: src.id,
            sourceTag: inst.sourceTag,
            copyIndex: cIdx,
          ));
        }
      } else {
        for (final item in fp.insertInstances) {
          final info = insertSubInfo[item.meshKey];
          if (info == null) continue;
          totalInstances++;
          usedSubModelPaths.add(info.path);

          if (encodeZip) {
            final rootId = nextRootId++;
            final identifyId = nextIdentifyId++;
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
            final safeItemName = _xmlEscape(_sanitizeBambuName(item.displayName));
            configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="$safeItemName"/>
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
      <metadata key="name" value="$safeItemName"/>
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
          }

          uiItems.add(item);
        }
      }

      if (encodeZip) {
        final plateLayerHeightXml = fp.isFramePlate
            ? ''
            : '\n    <metadata key="layer_height" value="${fp.settings.layerHeight}"/>';
        configPlatesBuf.writeln('''  <plate>
    <metadata key="plater_id" value="$plateId"/>
    <metadata key="plater_name" value="${_xmlEscape(_sanitizeBambuName(fp.name))}"/>
    <metadata key="locked" value="false"/>
    <metadata key="filament_map_mode" value="Auto For Flush"/>$plateLayerHeightXml
$plateInstancesXml  </plate>''');
      }

      for (var copy = 1; copy <= fp.copies; copy++) {
        uiPlates.add(BuildPlatePlan(
          plateId: plateId,
          name: fp.name,
          category: fp.category,
          filamentColor: fp.filamentColor,
          filamentName: fp.filamentName,
          settings: fp.settings,
          items: uiItems,
          copies: fp.copies,
          copyIndex: copy,
        ));
      }
      totalInstances += uiItems.length * (fp.copies - 1);
    }

    if (!encodeZip) {
      return ThreeMfExportResult(
        bytes: Uint8List(0),
        plates: uiPlates,
        meshes: uiMeshes,
        filamentHexes: filamentColors,
        totalObjectInstances: totalInstances,
        uniqueMeshCount: usedSubModelPaths.length,
        bedSizeMm: frameIdx.physicalBed,
        integratedBackgroundCount: _integratedCount(finalPlates),
      );
    }

    // Deep-copy projectSettings so cached template settings are never mutated!
    final projectSettings = jsonDecode(
      jsonEncode(frameIdx.rawProjectSettings),
    ) as Map<String, dynamic>;
    _reconcileProjectSettings(projectSettings, filamentColors);
    _configureBackgroundTower(projectSettings, finalPlates, frameIdx.physicalBed);

    final outArchive = Archive();

    for (final file in frameIdx.archive.files) {
      if (!file.isFile) continue;
      final name = file.name;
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
      if (name.startsWith('3D/Objects/') && name.endsWith('.model')) {
        if (!usedSubModelPaths.contains('/$name')) continue;
      }
      final content = frameIdx.repairedSubModels['/$name'] ?? file.content as List<int>;
      outArchive.addFile(ArchiveFile(name, content.length, content));
    }

    final writtenGenerated = <String>{};
    for (final plate in finalPlates) {
      for (final instance in plate.frameInstances) {
        final src = instance.source;
        for (final component in src.components) {
          final mesh = src.generatedMeshes[component.subModelPath];
          if (mesh == null || !writtenGenerated.add(component.subModelPath)) continue;
          final bytes = utf8.encode(_buildSubModelXml(component.subObjectId, mesh));
          outArchive.addFile(ArchiveFile(component.subModelPath.substring(1), bytes.length, bytes));
        }
      }
    }
    for (final info in insertSubInfo.values) {
      if (!usedSubModelPaths.contains(info.path)) continue;
      final bytes = utf8.encode(_buildSubModelXml(info.subObjId, info.mesh));
      final zipPath = info.path.substring(1);
      outArchive.addFile(ArchiveFile(zipPath, bytes.length, bytes));
    }

    final origMetaXml = frameIdx.modelDoc.rootElement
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

    final relsBuf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      );
    var relIdx = 1;
    for (final rel in frameIdx.relsDoc.rootElement.findElements('Relationship')) {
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

    final psBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(projectSettings),
    );
    outArchive.addFile(
      ArchiveFile('Metadata/project_settings.config', psBytes.length, psBytes),
    );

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
      bedSizeMm: frameIdx.physicalBed,
      integratedBackgroundCount: _integratedCount(finalPlates),
    );
  }

  static Future<void> _appendPatternInsertPlatesAsync({
    required _InsertsTemplateIndex insertsIdx,
    required PanelCalculationResult calc,
    required double physicalBed,
    required ThreeMfExportOptions options,
    required double scaleXY,
    required double scaleZ,
    required Map<String, Mesh3D> insertMeshes,
    required int Function(String hex) registerFilament,
    required List<_FinalPlate> finalPlates,
    required Future<void> Function({bool force}) maybeYield,
    void Function(double progress, String status)? onProgress,
  }) async {
    final byColor = <String, List<InsertGroupSummary>>{};
    for (final g in calc.insertGroups) {
      byColor.putIfAbsent(g.colorHex, () => []).add(g);
    }
    var processedGroups = 0;
    final totalGroups = math.max(1, calc.insertGroups.length);

    for (final entry in byColor.entries) {
      final colorHex = entry.key;
      final groups = entry.value;
      final color = groups.first.color;
      final colorName = nearestFilamentName(color);
      final extIdx = registerFilament(colorHex);

      final toPack = <({String key, String name, Mesh3D mesh})>[];
      for (final g in groups) {
        await maybeYield();
        _collectPatternInsertPackItems(
          insertsIdx: insertsIdx,
          group: g,
          scaleXY: scaleXY,
          scaleZ: scaleZ,
          insertMeshes: insertMeshes,
          toPack: toPack,
        );
        processedGroups++;
        onProgress?.call(
          0.80 + (processedGroups / totalGroups) * 0.08,
          'Preparing pattern inserts ($processedGroups/$totalGroups)...',
        );
      }

      if (toPack.isEmpty) continue;
      await maybeYield();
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
          name: 'Pattern Inserts - $colorName',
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

  static Future<ThreeMfExportResult> _serializePlatesAsync({
    required _FrameTemplateIndex frameIdx,
    required List<_FinalPlate> finalPlates,
    required Map<String, Mesh3D> insertMeshes,
    required List<String> filamentColors,
    required double stride,
    required bool encodeZip,
    required Future<void> Function({bool force}) maybeYield,
    void Function(double progress, String status)? onProgress,
  }) async {
    final totalPlates = finalPlates.length;
    final gridCols = math.max(1, math.sqrt(totalPlates).ceil());

    var nextSubMeshId = math.max(10000, frameIdx.maxLoadedSubObjectId + 1);
    final insertSubInfo =
        <String, ({String path, int subObjId, Mesh3D mesh})>{};
    var insertFileCounter = 1;
    for (final entry in insertMeshes.entries) {
      final path = '/3D/Objects/kmk_insert_${insertFileCounter++}.model';
      final sid = nextSubMeshId++;
      insertSubInfo[entry.key] = (path: path, subObjId: sid, mesh: entry.value);
    }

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

    final framePreviewCache = <String, Mesh3D>{};
    final copyCounters = <(int, int), int>{};
    Mesh3D previewMeshFor(_TemplateRootObject src) {
      return framePreviewCache.putIfAbsent(src.meshVariantKey, () {
        final cx = src.centerX;
        final cy = src.centerY;
        final mz = src.minZ;
        final centeredVerts = [
          for (final v in src.worldVerts) Vec3(v.x - cx, v.y - cy, v.z - mz),
        ];
        final centeredSlices = [
          for (final s in src.componentSlices)
            ComponentMeshSlice(
              componentIndex: s.componentIndex,
              subObjectId: s.subObjectId,
              triStart: s.triStart,
              triCount: s.triCount,
              minX: s.minX - cx,
              maxX: s.maxX - cx,
              minY: s.minY - cy,
              maxY: s.maxY - cy,
              minZ: s.minZ - mz,
              maxZ: s.maxZ - mz,
            ),
        ];
        return Mesh3D(
          name: src.name,
          vertices: centeredVerts,
          triangles: src.worldTris,
          widthMm: src.width,
          depthMm: src.depth,
          heightMm: src.height,
          componentSlices: centeredSlices,
          borderPlacement: src.borderPlacement,
          colorPatches: [for (final p in src.colorPatches) MeshColorPatch(
            color: p.color, cellKey: p.cellKey,
            polygon: [for (final v in p.polygon) Offset(v.dx-cx, v.dy-cy)],
          )],
        );
      });
    }

    for (var pIdx0 = 0; pIdx0 < totalPlates; pIdx0++) {
      await maybeYield();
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
          totalInstances++;
          for (final c in src.components) {
            usedSubModelPaths.add(c.subModelPath);
          }

          if (encodeZip) {
            final rootId = nextRootId++;
            final identifyId = nextIdentifyId++;
            final srcBrim = src.generatedMeshes.isEmpty && !src.suppressBrimEars
                ? frameIdx.brimEarBySourceRootId[src.id] : null;
            if (srcBrim != null) {
              brimEarLines.add('object_id=$rootId|$srcBrim');
            }
            final worldTr = toWorld.multiply(inst.plateLocalTransform);
            final worldTrAttr = worldTr.toAttr();

            rootResourcesBuf.writeln(
              '  <object id="$rootId" p:UUID="${_uuid.v4()}" type="model">',
            );
            rootResourcesBuf.writeln('   <components>');
            for (final c in src.components) {
              rootResourcesBuf.writeln(
                '    <component p:path="${_xmlEscape(c.subModelPath)}" objectid="${c.subObjectId}" transform="${c.transform.toAttr()}"/>',
              );
            }
            rootResourcesBuf.writeln('   </components>');
            rootResourcesBuf.writeln('  </object>');

            rootBuildBuf.writeln(
              '  <item objectid="$rootId" p:UUID="${_uuid.v4()}" transform="$worldTrAttr" printable="1"/>',
            );

            if (src.settingsElement != null) {
              final cloned = src.settingsElement!.copy();
              cloned.setAttribute('id', '$rootId');
              for (final md in cloned.findAllElements('metadata')) {
                if (md.getAttribute('key') == 'name') {
                  final rawVal = md.getAttribute('value');
                  if (rawVal != null) {
                    md.setAttribute('value', _sanitizeBambuName(rawVal));
                  }
                }
              }
              configObjectsBuf.writeln(cloned.toXmlString(pretty: true));
            } else {
              configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="${_xmlEscape(_sanitizeBambuName(src.name))}"/>
    <metadata key="extruder" value="1"/>
  </object>''');
            }

            plateInstancesXml.writeln('''    <model_instance>
      <metadata key="object_id" value="$rootId"/>
      <metadata key="instance_id" value="0"/>
      <metadata key="identify_id" value="$identifyId"/>
    </model_instance>''');

            configAssembleBuf.writeln(
              '    <assemble_item object_id="$rootId" instance_id="0" transform="$worldTrAttr" offset="0 0 0"/>',
            );
          }

          final pKey = 'tpl_obj_${src.meshVariantKey}';
          uiMeshes.putIfAbsent(pKey, () => previewMeshFor(src));
          final copyKey = (inst.sourcePlateId, src.id);
          final cIdx = copyCounters[copyKey] ?? 0;
          copyCounters[copyKey] = cIdx + 1;
          uiItems.add(PlacedPlateItem(
            meshKey: pKey,
            displayName: src.name,
            xMm: inst.localCenterX,
            yMm: inst.localCenterY,
            rotZDeg: inst.rotZDeg,
            extruderIndex: 1,
            settings: fp.settings,
            sourcePlateId: inst.sourcePlateId,
            sourceObjectId: src.id,
            sourceTag: inst.sourceTag,
            copyIndex: cIdx,
          ));
        }
      } else {
        for (final item in fp.insertInstances) {
          final info = insertSubInfo[item.meshKey];
          if (info == null) continue;
          totalInstances++;
          usedSubModelPaths.add(info.path);

          if (encodeZip) {
            final rootId = nextRootId++;
            final identifyId = nextIdentifyId++;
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
            final safeItemName = _xmlEscape(_sanitizeBambuName(item.displayName));
            configObjectsBuf.writeln('''  <object id="$rootId">
    <metadata key="name" value="$safeItemName"/>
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
      <metadata key="name" value="$safeItemName"/>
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
          }

          uiItems.add(item);
        }
      }

      if (encodeZip) {
        final plateLayerHeightXml = fp.isFramePlate
            ? ''
            : '\n    <metadata key="layer_height" value="${fp.settings.layerHeight}"/>';
        configPlatesBuf.writeln('''  <plate>
    <metadata key="plater_id" value="$plateId"/>
    <metadata key="plater_name" value="${_xmlEscape(_sanitizeBambuName(fp.name))}"/>
    <metadata key="locked" value="false"/>
    <metadata key="filament_map_mode" value="Auto For Flush"/>$plateLayerHeightXml
$plateInstancesXml  </plate>''');
      }

      for (var copy = 1; copy <= fp.copies; copy++) {
        uiPlates.add(BuildPlatePlan(
          plateId: plateId,
          name: fp.name,
          category: fp.category,
          filamentColor: fp.filamentColor,
          filamentName: fp.filamentName,
          settings: fp.settings,
          items: uiItems,
          copies: fp.copies,
          copyIndex: copy,
        ));
      }
      totalInstances += uiItems.length * (fp.copies - 1);

      onProgress?.call(
        0.89 + ((pIdx0 + 1) / math.max(1, totalPlates)) * (encodeZip ? 0.03 : 0.10),
        encodeZip
            ? 'Building .3mf XML (plate $plateId/$totalPlates)...'
            : 'Preparing preview (plate $plateId/$totalPlates)...',
      );
    }

    if (!encodeZip) {
      return ThreeMfExportResult(
        bytes: Uint8List(0),
        plates: uiPlates,
        meshes: uiMeshes,
        filamentHexes: filamentColors,
        totalObjectInstances: totalInstances,
        uniqueMeshCount: usedSubModelPaths.length,
        bedSizeMm: frameIdx.physicalBed,
        integratedBackgroundCount: _integratedCount(finalPlates),
      );
    }

    final projectSettings = jsonDecode(
      jsonEncode(frameIdx.rawProjectSettings),
    ) as Map<String, dynamic>;
    _reconcileProjectSettings(projectSettings, filamentColors);
    _configureBackgroundTower(projectSettings, finalPlates, frameIdx.physicalBed);

    final outArchive = Archive();

    for (final file in frameIdx.archive.files) {
      if (!file.isFile) continue;
      final name = file.name;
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
      if (name.startsWith('3D/Objects/') && name.endsWith('.model')) {
        if (!usedSubModelPaths.contains('/$name')) continue;
      }
      await maybeYield();
      final content = frameIdx.repairedSubModels['/$name'] ?? file.content as List<int>;
      outArchive.addFile(ArchiveFile(name, content.length, content));
    }

    final writtenGenerated = <String>{};
    for (final plate in finalPlates) {
      for (final instance in plate.frameInstances) {
        final src = instance.source;
        for (final component in src.components) {
          final mesh = src.generatedMeshes[component.subModelPath];
          if (mesh == null || !writtenGenerated.add(component.subModelPath)) continue;
          final bytes = utf8.encode(_buildSubModelXml(component.subObjectId, mesh));
          outArchive.addFile(ArchiveFile(component.subModelPath.substring(1), bytes.length, bytes));
        }
      }
    }
    for (final info in insertSubInfo.values) {
      if (!usedSubModelPaths.contains(info.path)) continue;
      await maybeYield();
      final bytes = utf8.encode(_buildSubModelXml(info.subObjId, info.mesh));
      final zipPath = info.path.substring(1);
      outArchive.addFile(ArchiveFile(zipPath, bytes.length, bytes));
    }

    await maybeYield();
    final origMetaXml = frameIdx.modelDoc.rootElement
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

    final relsBuf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      );
    var relIdx = 1;
    for (final rel in frameIdx.relsDoc.rootElement.findElements('Relationship')) {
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

    final psBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(projectSettings),
    );
    outArchive.addFile(
      ArchiveFile('Metadata/project_settings.config', psBytes.length, psBytes),
    );

    if (brimEarLines.isNotEmpty) {
      final brimBytes = utf8.encode(
        'brim_points_format_version=0\n${brimEarLines.join('\n')}\n',
      );
      outArchive.addFile(
        ArchiveFile('Metadata/brim_ear_points.txt', brimBytes.length, brimBytes),
      );
    }

    // Incremental per-entry ZIP compression so even large .3mf archives never
    // block the browser UI thread!
    final output = OutputMemoryStream();
    final encoder = ZipEncoder();
    encoder.startEncode(output, level: DeflateLevel.bestSpeed);
    final totalEntries = math.max(1, outArchive.files.length);
    for (var i = 0; i < outArchive.files.length; i++) {
      onProgress?.call(
        0.92 + ((i + 1) / totalEntries) * 0.07,
        'Compressing .3mf archive (${i + 1}/$totalEntries files)...',
      );
      await maybeYield();
      encoder.add(outArchive.files[i]);
    }
    encoder.endEncode(comment: outArchive.comment);
    final encoded = output.getBytes();

    return ThreeMfExportResult(
      bytes: encoded,
      plates: uiPlates,
      meshes: uiMeshes,
      filamentHexes: filamentColors,
      totalObjectInstances: totalInstances,
      uniqueMeshCount: usedSubModelPaths.length,
      bedSizeMm: frameIdx.physicalBed,
      integratedBackgroundCount: _integratedCount(finalPlates),
    );
  }

  /// Restores a raw mesh from `Inserts.3mf` into the exact shared CAD
  /// equilateral triangle frame centered at the full triangle centroid
  /// `(0, 0)` (with `y = 0` matching canonical `u = 125`), then applies:
  /// 1) the pattern's verified base phase alignment (`+240°` for `#14,#16-#21`),
  /// 2) canonical `mirrored` (`y -> -y` + triangle winding reversal), and
  /// 3) canonical `rotationSteps` (`-rotationSteps * 120°` in physical XY
  ///    since the canonical-to-front map `Q0` has `det = -1`).
  ///
  /// The resulting mesh sits with `z_min = 0` and the exact canonical cut
  /// altitude on `y = 0` (`y >= 0` = `leftHalf`, `y <= 0` = `rightHalf`).
  static Mesh3D _buildAlignedInsertMesh(
    _RawMesh raw, {
    required Vec3 sourceOffset,
    required int makerWorldNumber,
    required String name,
    required double scaleXY,
    required double scaleZ,
    int rotationSteps = 0,
    bool mirrored = false,
  }) {
    const cadCx = MakerWorldInsertsSpec.cadTriangleCentroidXMm;
    final baseRad =
        MakerWorldInsertsSpec.basePhaseDegFor(makerWorldNumber) * math.pi / 180.0;
    final cb = math.cos(baseRad);
    final sb = math.sin(baseRad);
    final normRot = ((rotationSteps % 3) + 3) % 3;
    final rotRad = -normRot * (2.0 * math.pi / 3.0);
    final cr = math.cos(rotRad);
    final sr = math.sin(rotRad);

    var minZ = double.infinity;
    for (final v in raw.vertices) {
      if (v.z < minZ) minZ = v.z;
    }

    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var maxZ = double.negativeInfinity;

    final verts = <Vec3>[];
    for (final v in raw.vertices) {
      final px = v.x + sourceOffset.x - cadCx;
      final py = v.y + sourceOffset.y;
      final ax = px * cb - py * sb;
      var ay = px * sb + py * cb;
      if (mirrored) ay = -ay;
      final rx = (ax * cr - ay * sr) * scaleXY;
      final ry = (ax * sr + ay * cr) * scaleXY;
      final rz = (v.z - minZ) * scaleZ;
      if (rx < minX) minX = rx;
      if (rx > maxX) maxX = rx;
      if (ry < minY) minY = ry;
      if (ry > maxY) maxY = ry;
      if (rz > maxZ) maxZ = rz;
      verts.add(Vec3(rx, ry, rz));
    }

    final tris = mirrored
        ? [for (final t in raw.triangles) Tri3(t.v1, t.v3, t.v2)]
        : raw.triangles;

    return Mesh3D(
      name: name,
      vertices: verts,
      triangles: tris,
      widthMm: verts.isEmpty ? 0.0 : maxX - minX,
      depthMm: verts.isEmpty ? 0.0 : maxY - minY,
      heightMm: verts.isEmpty ? 0.0 : maxZ,
    );
  }

  /// Recenters a mesh's XY bounding box around `(0, 0)` (keeping `z_min = 0`)
  /// for clean plate packing and top-down preview rendering.
  static Mesh3D _recenterMeshXY(Mesh3D mesh, {required String name}) {
    if (mesh.vertices.isEmpty) {
      return Mesh3D(
        name: name,
        vertices: const [],
        triangles: const [],
        widthMm: 0,
        depthMm: 0,
        heightMm: 0,
      );
    }
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    var minZ = double.infinity;
    var maxZ = double.negativeInfinity;
    for (final v in mesh.vertices) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
      if (v.y < minY) minY = v.y;
      if (v.y > maxY) maxY = v.y;
      if (v.z < minZ) minZ = v.z;
      if (v.z > maxZ) maxZ = v.z;
    }
    final cx = (minX + maxX) * 0.5;
    final cy = (minY + maxY) * 0.5;
    return Mesh3D(
      name: name,
      vertices: [
        for (final v in mesh.vertices) Vec3(v.x - cx, v.y - cy, v.z - minZ),
      ],
      triangles: mesh.triangles,
      widthMm: maxX - minX,
      depthMm: maxY - minY,
      heightMm: maxZ - minZ,
    );
  }

  /// Watertight 3D half-plane clipper along `y = 0` for aligned official
  /// `Inserts.3mf` meshes (`keepPositiveY = true` keeps `y >= 0` = canonical
  /// `leftHalf`, `false` keeps `y <= 0` = canonical `rightHalf`).
  ///
  /// Uses a single consistent plane classification tolerance (`1e-5 mm`),
  /// derives the exact cut-plane cap loops directly from all unmatched directed
  /// boundary edges of the retained mesh (handling coplanar edges cleanly),
  /// ear-clips every closed loop with collinear-boundary support (zero
  /// T-junctions), and seals outward-facing cap triangles so all 40 patterns
  /// × 3 rotations × 2 mirrors × 2 halves + BG halves are 100% manifold.
  static Mesh3D clipMeshByYPlane(
    Mesh3D mesh, {
    required bool keepPositiveY,
    required String name,
    bool recenter = true,
  }) {
    const eps = 1e-5;
    final sign = keepPositiveY ? 1.0 : -1.0;

    final outVerts = <Vec3>[];
    final outTris = <Tri3>[];
    final vertCache = <String, int>{};

    int addVert(Vec3 p) {
      final y = p.y.abs() < eps ? 0.0 : p.y;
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

    int classify(Vec3 pt) {
      if (pt.y.abs() < eps) return 0;
      return pt.y * sign > 0 ? 1 : -1;
    }

    for (final tri in mesh.triangles) {
      final p0 = mesh.vertices[tri.v1];
      final p1 = mesh.vertices[tri.v2];
      final p2 = mesh.vertices[tri.v3];
      final c0 = classify(p0);
      final c1 = classify(p1);
      final c2 = classify(p2);

      // Drop triangles completely outside OR strictly coplanar on y = 0
      // (the cap sealer reconstructs the exact cut-plane face cleanly).
      if (c0 <= 0 && c1 <= 0 && c2 <= 0) continue;

      if (c0 >= 0 && c1 >= 0 && c2 >= 0) {
        final a = addVert(p0);
        final b = addVert(p1);
        final c = addVert(p2);
        if (a != b && b != c && c != a) {
          outTris.add(Tri3(a, b, c));
        }
        continue;
      }

      // Sutherland-Hodgman clip against y*sign >= 0
      final pts = [p0, p1, p2];
      final cls = [c0, c1, c2];
      final clipped = <Vec3>[];
      for (var i = 0; i < 3; i++) {
        final j = (i + 1) % 3;
        final ci = cls[i];
        final cj = cls[j];
        if (ci >= 0) clipped.add(pts[i]);
        if ((ci > 0 && cj < 0) || (ci < 0 && cj > 0)) {
          clipped.add(intersectY0(pts[i], pts[j]));
        }
      }

      final ids = <int>[];
      for (final pt in clipped) {
        final vid = addVert(pt);
        if (ids.isEmpty || ids.last != vid) ids.add(vid);
      }
      if (ids.length >= 2 && ids.first == ids.last) ids.removeLast();

      if (ids.length >= 3) {
        final v0 = ids[0];
        for (var k = 1; k + 1 < ids.length; k++) {
          final vk = ids[k];
          final vk1 = ids[k + 1];
          if (v0 != vk && vk != vk1 && vk1 != v0) {
            outTris.add(Tri3(v0, vk, vk1));
          }
        }
      }
    }

    // Seal the cut plane (y = 0) directly from all unmatched directed edges
    // of the retained triangles!
    _sealCutPlaneFromBoundaryEdges(
      outVerts: outVerts,
      outTris: outTris,
      keepPositiveY: keepPositiveY,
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
      for (final v in outVerts)
        recenter ? Vec3(v.x - cx, v.y - cy, v.z - minZ) : v,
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

  static void _sealCutPlaneFromBoundaryEdges({
    required List<Vec3> outVerts,
    required List<Tri3> outTris,
    required bool keepPositiveY,
  }) {
    if (outTris.isEmpty) return;

    // Count every directed half-edge (u -> v) in retained triangles.
    final edgeCount = <(int, int), int>{};
    for (final t in outTris) {
      edgeCount[(t.v1, t.v2)] = (edgeCount[(t.v1, t.v2)] ?? 0) + 1;
      edgeCount[(t.v2, t.v3)] = (edgeCount[(t.v2, t.v3)] ?? 0) + 1;
      edgeCount[(t.v3, t.v1)] = (edgeCount[(t.v3, t.v1)] ?? 0) + 1;
    }

    // Any unmatched edge (u -> v) on y = 0 needs cap boundary edge (v -> u).
    final adj = <int, List<int>>{};
    for (final entry in edgeCount.entries) {
      final u = entry.key.$1;
      final v = entry.key.$2;
      final diff = entry.value - (edgeCount[(v, u)] ?? 0);
      if (diff > 0 &&
          outVerts[u].y.abs() < 1e-4 &&
          outVerts[v].y.abs() < 1e-4) {
        final list = adj.putIfAbsent(v, () => []);
        for (var k = 0; k < diff; k++) {
          list.add(u);
        }
      }
    }

    // Trace all closed vertex-ID loops on y = 0 (preserving every boundary
    // vertex so cap triangles match retained side walls with zero T-junctions).
    final loops = <List<int>>[];
    while (true) {
      int? start;
      for (final e in adj.entries) {
        if (e.value.isNotEmpty) {
          start = e.key;
          break;
        }
      }
      if (start == null) break;
      final loop = <int>[start];
      var cur = adj[start]!.removeLast();
      var guard = outVerts.length + 16;
      while (cur != start && guard-- > 0) {
        loop.add(cur);
        final nexts = adj[cur];
        if (nexts == null || nexts.isEmpty) break;
        cur = nexts.removeLast();
      }
      if (loop.length >= 3) {
        loops.add(loop);
      }
    }

    for (final loop in loops) {
      final poly2D = [
        for (final idx in loop) Offset(outVerts[idx].x, outVerts[idx].z),
      ];
      final signedArea = KumikoGrid.polygonSignedArea(poly2D);
      final workLoop = signedArea < 0 ? loop.reversed.toList() : loop;
      final workPoly = signedArea < 0 ? poly2D.reversed.toList() : poly2D;
      final earTris = _earClip2D(workPoly);

      // In XZ (x right, z up), CCW normal points in -Y (since X × Z = -Y).
      // For keepPositiveY (y >= 0), outward cap normal must point in -Y (CCW)!
      // For !keepPositiveY (y <= 0), outward cap normal must point in +Y (CW)!
      for (var i = 0; i + 2 < earTris.length; i += 3) {
        final ia = workLoop[earTris[i]];
        final ib = workLoop[earTris[i + 1]];
        final ic = workLoop[earTris[i + 2]];
        if (ia == ib || ib == ic || ic == ia) continue;
        if (keepPositiveY) {
          outTris.add(Tri3(ia, ib, ic));
        } else {
          outTris.add(Tri3(ia, ic, ib));
        }
      }
    }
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
      // Pass 1: strict convex ears (cross > 1e-7).
      // Pass 2: allow collinear subdivided boundary vertices (cross >= -1e-7)
      // so every boundary vertex is consumed cleanly without T-junctions.
      for (final allowCollinear in const [false, true]) {
        for (var i = 0; i < m; i++) {
          final iPrev = indices[(i - 1 + m) % m];
          final iCurr = indices[i];
          final iNext = indices[(i + 1) % m];
          final a = poly[iPrev];
          final b = poly[iCurr];
          final c = poly[iNext];
          final cross =
              (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
          if (!allowCollinear && cross <= 1e-7) continue;
          if (allowCollinear && cross < -1e-7) continue;

          var anyInside = false;
          if (cross > 1e-7) {
            for (var j = 0; j < m; j++) {
              final idx = indices[j];
              if (idx == iPrev || idx == iCurr || idx == iNext) continue;
              if (pointInTri(poly[idx], a, b, c)) {
                anyInside = true;
                break;
              }
            }
          }
          if (!anyInside) {
            result.addAll([iPrev, iCurr, iNext]);
            indices.removeAt(i);
            clipped = true;
            break;
          }
        }
        if (clipped) break;
      }
      if (!clipped) break;
    }
    if (indices.length == 3) {
      result.addAll(indices);
    }
    return result;
  }

  /// Returns true if a mesh fits strictly inside a left-pointing triangle cone
  /// (`|y| <= (x - minX) * min(tan(30°), depth / (2 * width)) + tol`), meaning
  /// alternating `90° / 270°` copies can safely nest at `0.5 * footW + 1.22 * spacing`.
  static bool _canSafelyInterleaveTriangle(Mesh3D mesh) {
    if (mesh.vertices.isEmpty || mesh.widthMm <= 10.0 || mesh.depthMm <= 1.0) {
      return false;
    }
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    for (final v in mesh.vertices) {
      if (v.x < minX) minX = v.x;
      if (v.x > maxX) maxX = v.x;
    }
    final width = maxX - minX;
    if (width <= 10.0) return false;
    final slope = math.min(math.tan(math.pi / 6.0), mesh.depthMm / (2.0 * width));
    for (final v in mesh.vertices) {
      final maxHalfY = (v.x - minX) * slope + 0.15;
      if (v.y.abs() > maxHalfY) return false;
    }
    return true;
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
    bool preferRepeatedPlates = true,
  }) {
    if (items.isEmpty) return const [];
    List<List<PlacedPlateItem>> pack(
      List<({String key, String name, Mesh3D mesh})> list,
    ) =>
        _packTrianglesSequential(
          items: list,
          bedSizeMm: bedSizeMm,
          edgeMarginMm: edgeMarginMm,
          spacingMm: spacingMm,
          extruderIndex: extruderIndex,
          settings: settings,
        );
    if (!preferRepeatedPlates) return pack(items);
    final plan = _planRepeatedInsertPlates(items, pack);
    return [
      for (final group in plan.plates) ...pack(group),
      ...pack(plan.tail),
    ];
  }

  /// Row-by-row interleaved triangle packer (fills plates in item order).
  static List<List<PlacedPlateItem>> _packTrianglesSequential({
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

    final meshByKey = <String, Mesh3D>{
      for (final item in items) item.key: item.mesh,
    };

    void newPlate() {
      if (current.isNotEmpty) {
        plates.add(_centerInsertPlate(current, meshByKey, bedSizeMm));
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
      plates.add(_centerInsertPlate(current, meshByKey, bedSizeMm));
    }
    return plates;
  }

  /// Plans insert plates that can be printed several times: for the largest
  /// `m` where a per-mesh mix of `remaining ~/ m` fits one plate without
  /// adding plates overall, that same mix becomes `m` plates (later merged
  /// into one `"Nx"` plate). Each planned plate is verified to fit on a
  /// single plate. Half triangles and anything that never repeats go to
  /// [tail].
  static ({
    List<List<({String key, String name, Mesh3D mesh})>> plates,
    List<({String key, String name, Mesh3D mesh})> tail,
  }) _planRepeatedInsertPlates(
    List<({String key, String name, Mesh3D mesh})> items,
    List<List<PlacedPlateItem>> Function(
      List<({String key, String name, Mesh3D mesh})>,
    ) pack,
  ) {
    final queues = <String, List<({String key, String name, Mesh3D mesh})>>{};
    final rest = <({String key, String name, Mesh3D mesh})>[];
    for (final it in items) {
      // Half triangles are packed in mirrored pairs: leave them to the tail.
      if (!it.key.contains('half')) {
        queues.putIfAbsent(it.key, () => []).add(it);
      } else {
        rest.add(it);
      }
    }
    // Plan each footprint (and packing style) separately: mixing them on one
    // plate breaks the 90°/270° row interleave and wastes space.
    String bucketOf(Mesh3D m) =>
        '${_canSafelyInterleaveTriangle(m) ? 'I' : 'O'}_'
        '${(m.depthMm * 2).round()}_${(m.widthMm * 2).round()}';
    final buckets = <String, List<String>>{};
    for (final k in queues.keys) {
      buckets.putIfAbsent(bucketOf(queues[k]!.first.mesh), () => []).add(k);
    }
    final keys = [for (final b in buckets.values) ...b];
    final rem = {for (final k in keys) k: queues[k]!.length};
    final plates = <List<({String key, String name, Mesh3D mesh})>>[];

    for (final bKeys in buckets.values) {
      List<({String key, String name, Mesh3D mesh})> seq(Map<String, int> c) => [
            for (final k in bKeys)
              for (var i = 0; i < (c[k] ?? 0); i++) queues[k]!.first,
          ];
      bool fitsOnePlate(Map<String, int> c) => pack(seq(c)).length == 1;
      List<({String key, String name, Mesh3D mesh})> take(Map<String, int> c) {
        final out = <({String key, String name, Mesh3D mesh})>[];
        for (final k in bKeys) {
          final n = c[k] ?? 0;
          if (n == 0) continue;
          final q = queues[k]!;
          out.addAll(q.take(n));
          q.removeRange(0, n);
          rem[k] = rem[k]! - n;
        }
        return out;
      }

      while (true) {
        final bRem = {for (final k in bKeys) k: rem[k]!};
        final total = bRem.values.fold(0, (a, b) => a + b);
        if (total == 0) break;
        final freePlate = pack(seq(bRem));
        if (freePlate.length == 1) break; // fits on one last plate
        final freeCap = freePlate.first.length;
        final basePlates = (total / freeCap).ceil();
        // Repeating a mix must never cost an extra plate overall.
        int platesWith(int m, int sum) =>
            m + ((total - m * sum) / freeCap).ceil();
        var found = false;
        for (var m = basePlates; m >= 2; m--) {
          final c = {for (final k in bKeys) k: bRem[k]! ~/ m};
          var sum = c.values.fold(0, (a, b) => a + b);
          if (sum == 0 || platesWith(m, sum) > basePlates) continue;
          while (sum > 0 && !fitsOnePlate(c)) {
            final maxKey =
                c.entries.reduce((a, b) => b.value > a.value ? b : a).key;
            c[maxKey] = c[maxKey]! - 1;
            sum--;
          }
          if (sum == 0 || platesWith(m, sum) > basePlates) continue;
          for (var i = 0; i < m; i++) {
            plates.add(take(c));
          }
          found = true;
          break;
        }
        if (!found) break;
      }
    }
    final tail = <({String key, String name, Mesh3D mesh})>[
      for (final k in keys) ...queues[k]!,
      ...rest,
    ];
    return (plates: plates, tail: tail);
  }

  static List<PlacedPlateItem> _centerInsertPlate(
    List<PlacedPlateItem> items,
    Map<String, Mesh3D> meshByKey,
    double bedSize,
  ) {
    if (items.isEmpty) return items;
    var mnX = double.infinity;
    var mxX = double.negativeInfinity;
    var mnY = double.infinity;
    var mxY = double.negativeInfinity;
    for (final it in items) {
      final mesh = meshByKey[it.meshKey];
      if (mesh == null || mesh.vertices.isEmpty) {
        if (it.xMm < mnX) mnX = it.xMm;
        if (it.xMm > mxX) mxX = it.xMm;
        if (it.yMm < mnY) mnY = it.yMm;
        if (it.yMm > mxY) mxY = it.yMm;
        continue;
      }
      final rad = it.rotZDeg * math.pi / 180.0;
      final ca = math.cos(rad);
      final sa = math.sin(rad);
      for (final v in mesh.vertices) {
        final wx = it.xMm + v.x * ca - v.y * sa;
        final wy = it.yMm + v.x * sa + v.y * ca;
        if (wx < mnX) mnX = wx;
        if (wx > mxX) mxX = wx;
        if (wy < mnY) mnY = wy;
        if (wy > mxY) mxY = wy;
      }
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
    // The source profiles pin these features to filament 1. Zero follows each
    // object's/part's assigned filament, including coloured fused backgrounds.
    ps['wall_filament'] = '0';
    ps['sparse_infill_filament'] = '0';
    ps['solid_infill_filament'] = '0';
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

  /// Bambu Studio rejects `< > : / \ | ? * "` (and their XML escapes) in any
  /// plate, object, or part name (`Metadata/model_settings.config`).
  static String _sanitizeBambuName(String s) => s
      .replaceAll(RegExp(r'[<>:/\\|?*"]+'), '-')
      .replaceAll('&', 'and')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
