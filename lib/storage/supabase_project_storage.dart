// ignore_for_file: experimental_member_use

import 'dart:typed_data';
import 'package:supabase/supabase.dart';
import '../models/kumiko_project.dart';
import '../supabase_schema.g.dart';
import 'project_storage.dart';
import 'supabase_connection_service.dart';
import 'supabase_setup_sql.dart';

class CloudProjectAssets {
  final String? renderedPanelPath;
  final String? renderedPanelUrl;
  final String? threemfPath;
  final String? threemfUrl;

  const CloudProjectAssets({
    this.renderedPanelPath,
    this.renderedPanelUrl,
    this.threemfPath,
    this.threemfUrl,
  });

  bool get hasRenderedPanel =>
      renderedPanelUrl != null && renderedPanelUrl!.isNotEmpty;

  bool get hasThreeMf => threemfUrl != null && threemfUrl!.isNotEmpty;
}

/// Typed Supabase v3 (`supabase 3.0.0-dev.19` + `supabase_typegen 0.9.2`)
/// implementation of [ProjectStorage] + Cloud File Storage (`kmk-renders` bucket)
/// for storing user Kumiko projects, rendered panel PNGs, and `.3mf` archives.
class SupabaseProjectStorage implements ProjectStorage {
  final SupabaseClient client;
  final SupabaseConnectionConfig config;
  final ProjectStorage binaryDownloadDelegate;
  final String bucketName;

  final Map<String, CloudProjectAssets> _assetCache = {};

  SupabaseProjectStorage({
    required this.client,
    required this.config,
    required this.binaryDownloadDelegate,
    this.bucketName = kSupabaseRendersBucket,
  });

  CloudProjectAssets? cachedAssetsFor(String projectId) =>
      _assetCache[projectId];

  @override
  bool get supportsCustomDirectory => false;

  @override
  Future<String?> chooseCustomDirectory() async => null;

  @override
  Future<String> getStorageLocationLabel() async =>
      'Supabase Cloud (${config.projectName})';

  /// Paginated typed load of all projects from `public.kumiko_projects`.
  @override
  Future<List<KumikoProject>> loadAllProjects() async {
    const pageSize = 100;
    final table = client.table(KumikoProjects.table);
    final projects = <KumikoProject>[];
    var offset = 0;

    while (true) {
      final List<KumikoProjectsRow> rows = await table
          .select()
          .order(KumikoProjects.updatedAt.desc())
          .order(KumikoProjects.id)
          .range(offset, offset + pageSize - 1);

      for (final row in rows) {
        final mapped = _rowToProject(row);
        if (mapped != null) {
          projects.add(mapped);
          _assetCache[row.id] = CloudProjectAssets(
            renderedPanelPath: row.renderedPanelPath,
            renderedPanelUrl: row.renderedPanelUrl,
            threemfPath: row.threemfPath,
            threemfUrl: row.threemfUrl,
          );
        }
      }

      if (rows.length < pageSize) break;
      offset += pageSize;
    }

    return projects;
  }

  /// Typed upsert into `public.kumiko_projects` using generated
  /// [KumikoProjectsInsert]. Asset URL columns are intentionally omitted so
  /// routine autosaves never overwrite previously uploaded render/3MF paths.
  @override
  Future<void> saveProject(KumikoProject project) async {
    final json = project.toJson();
    final insert = KumikoProjectsInsert(
      id: project.id,
      name: project.name,
      widthTriangles: project.config.widthTriangles,
      heightTriangles: project.config.heightTriangles,
      bedPreset: project.config.bedPreset.name,
      configJson: project.config.toJson(),
      cellsJson: json['cells'] ?? const <String, dynamic>{},
      completedPlates: project.completedPlates.toList(),
      assemblyStepIndex: project.assemblyStepIndex,
      createdAt: project.createdAt,
      updatedAt: project.updatedAt,
    );

    await client.table(KumikoProjects.table).upsert(
          insert,
          onConflict: [KumikoProjects.id],
        );
  }

  /// Typed delete from `public.kumiko_projects` plus best-effort cleanup of
  /// uploaded cloud assets in the `kmk-renders` bucket.
  @override
  Future<void> deleteProject(String projectId) async {
    final prevAssets = _assetCache.remove(projectId);
    await client
        .table(KumikoProjects.table)
        .delete()
        .where(KumikoProjects.id.eq(projectId));

    final toRemove = <String>[
      if (prevAssets?.renderedPanelPath != null &&
          prevAssets!.renderedPanelPath!.isNotEmpty)
        prevAssets.renderedPanelPath!,
      if (prevAssets?.threemfPath != null &&
          prevAssets!.threemfPath!.isNotEmpty)
        prevAssets.threemfPath!,
    ];
    if (toRemove.isNotEmpty) {
      try {
        await client.storage.from(bucketName).remove(toRemove);
      } catch (_) {
        // Non-fatal: row already removed.
      }
    }
  }

  /// Uploads a rendered Kumiko panel PNG to the user's Supabase Storage bucket
  /// (`kmk-renders`) and updates `rendered_panel_path` / `rendered_panel_url`
  /// via typed [KumikoProjectsUpdate].
  Future<({String path, String publicUrl})> uploadRenderedPanelPng({
    required KumikoProject project,
    required Uint8List pngBytes,
  }) async {
    // Ensure row exists before updating asset columns
    await saveProject(project);

    final rev = DateTime.now().toUtc().millisecondsSinceEpoch;
    final objectPath = '${project.id}/panel_$rev.png';
    final bucket = client.storage.from(bucketName);
    final prevPath = _assetCache[project.id]?.renderedPanelPath;

    final upload = await bucket.uploadBinary(
      objectPath,
      pngBytes,
      fileOptions: const FileOptions(
        contentType: 'image/png',
        cacheControl: '3600',
        upsert: true,
      ),
    );
    final publicUrl = bucket.getPublicUrl(upload.path);

    await client
        .table(KumikoProjects.table)
        .update(KumikoProjectsUpdate(
          renderedPanelPath: upload.path,
          renderedPanelUrl: publicUrl,
          updatedAt: DateTime.now().toUtc(),
        ))
        .where(KumikoProjects.id.eq(project.id));

    final prev = _assetCache[project.id];
    _assetCache[project.id] = CloudProjectAssets(
      renderedPanelPath: upload.path,
      renderedPanelUrl: publicUrl,
      threemfPath: prev?.threemfPath,
      threemfUrl: prev?.threemfUrl,
    );

    if (prevPath != null && prevPath.isNotEmpty && prevPath != upload.path) {
      try {
        await bucket.remove([prevPath]);
      } catch (_) {
        // Best-effort old revision cleanup
      }
    }

    return (path: upload.path, publicUrl: publicUrl);
  }

  /// Uploads a compiled Bambu Studio `.3mf` archive to the user's Supabase
  /// Storage bucket (`kmk-renders`) and links it on the project row.
  /// Uploads one `.3mf`. Extra files of a split export pass a [fileSuffix]
  /// and `recordInProject: false` so the project row keeps pointing at part 1.
  Future<({String path, String publicUrl})> uploadThreeMfArchive({
    required KumikoProject project,
    required Uint8List bytes,
    String fileSuffix = '',
    bool recordInProject = true,
  }) async {
    if (recordInProject) await saveProject(project);

    final rev = DateTime.now().toUtc().millisecondsSinceEpoch;
    final objectPath = '${project.id}/panel_$rev$fileSuffix.3mf';
    final bucket = client.storage.from(bucketName);
    final prevPath = _assetCache[project.id]?.threemfPath;

    final upload = await bucket.uploadBinary(
      objectPath,
      bytes,
      fileOptions: const FileOptions(
        contentType: 'application/vnd.ms-package.3dmanufacturing-3dmodel+xml',
        cacheControl: '3600',
        upsert: true,
      ),
    );
    final publicUrl = bucket.getPublicUrl(upload.path);
    if (!recordInProject) return (path: upload.path, publicUrl: publicUrl);

    await client
        .table(KumikoProjects.table)
        .update(KumikoProjectsUpdate(
          threemfPath: upload.path,
          threemfUrl: publicUrl,
          updatedAt: DateTime.now().toUtc(),
        ))
        .where(KumikoProjects.id.eq(project.id));

    final prev = _assetCache[project.id];
    _assetCache[project.id] = CloudProjectAssets(
      renderedPanelPath: prev?.renderedPanelPath,
      renderedPanelUrl: prev?.renderedPanelUrl,
      threemfPath: upload.path,
      threemfUrl: publicUrl,
    );

    if (prevPath != null && prevPath.isNotEmpty && prevPath != upload.path) {
      try {
        await bucket.remove([prevPath]);
      } catch (_) {}
    }

    return (path: upload.path, publicUrl: publicUrl);
  }

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) =>
      binaryDownloadDelegate.saveBinaryFile(
        bytes: bytes,
        suggestedFileName: suggestedFileName,
        extension: extension,
      );

  static KumikoProject? _rowToProject(KumikoProjectsRow row) {
    try {
      final rawConfig = row.configJson;
      final configMap = rawConfig is Map
          ? Map<String, dynamic>.from(rawConfig)
          : <String, dynamic>{
              'widthTriangles': row.widthTriangles,
              'heightTriangles': row.heightTriangles,
              'bedPreset': row.bedPreset,
            };

      final rawCells = row.cellsJson;
      final cellsMap = rawCells is Map
          ? Map<String, dynamic>.from(rawCells)
          : const <String, dynamic>{};

      final rawCompleted = row.completedPlates;
      final completedList = rawCompleted is List
          ? rawCompleted.map((e) => e.toString()).toList()
          : const <String>[];

      return KumikoProject.fromJson({
        'id': row.id,
        'name': row.name,
        'createdAt': row.createdAt.toIso8601String(),
        'updatedAt': row.updatedAt.toIso8601String(),
        'config': configMap,
        'cells': cellsMap,
        'completedPlates': completedList,
        'assemblyStepIndex': row.assemblyStepIndex,
      });
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    client.dispose();
  }
}
