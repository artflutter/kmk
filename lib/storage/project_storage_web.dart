import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;
import '../models/kumiko_project.dart';
import 'project_storage.dart';

ProjectStorage createPlatformStorage() => WebProjectStorage();

class WebProjectStorage implements ProjectStorage {
  static const _indexKey = 'kmk_v1_project_ids';
  static const _prefix = 'kmk_v1_project_';

  @override
  bool get supportsCustomDirectory => false;

  @override
  Future<String?> chooseCustomDirectory() async => null;

  @override
  Future<String> getStorageLocationLabel() async =>
      'Browser Page Storage (localStorage)';

  @override
  Future<List<KumikoProject>> loadAllProjects() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = prefs.getStringList(_indexKey) ?? const <String>[];
    final projects = <KumikoProject>[];
    for (final id in ids) {
      final raw = prefs.getString('$_prefix$id');
      if (raw == null) continue;
      try {
        projects.add(
          KumikoProject.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } catch (_) {
        // Ignore corrupted entry
      }
    }
    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  @override
  Future<void> saveProject(KumikoProject project) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = List<String>.from(prefs.getStringList(_indexKey) ?? const []);
    if (!ids.contains(project.id)) {
      ids.add(project.id);
      await prefs.setStringList(_indexKey, ids);
    }
    await prefs.setString('$_prefix${project.id}', jsonEncode(project.toJson()));
  }

  @override
  Future<void> deleteProject(String projectId) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = List<String>.from(prefs.getStringList(_indexKey) ?? const []);
    ids.remove(projectId);
    await prefs.setStringList(_indexKey, ids);
    await prefs.remove('$_prefix$projectId');
  }

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async {
    final blobParts = <JSAny>[bytes.toJS].toJS;
    final mime = extension == '3mf'
        ? 'application/vnd.ms-package.3dmanufacturing-3dmodel+xml'
        : 'application/json';
    final blob = web.Blob(blobParts, web.BlobPropertyBag(type: mime));
    final url = web.URL.createObjectURL(blob);
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement
      ..href = url
      ..download = suggestedFileName
      ..style.display = 'none';
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    web.URL.revokeObjectURL(url);
    return 'Downloaded $suggestedFileName';
  }
}
