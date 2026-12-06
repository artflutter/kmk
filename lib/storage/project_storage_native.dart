import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/kumiko_project.dart';
import 'project_storage.dart';

ProjectStorage createPlatformStorage() => NativeProjectStorage();

class NativeProjectStorage implements ProjectStorage {
  static const _customDirKey = 'kmk_native_storage_dir';

  @override
  bool get supportsCustomDirectory => true;

  Future<Directory> _resolveProjectDir() async {
    final prefs = await SharedPreferences.getInstance();
    final customPath = prefs.getString(_customDirKey);
    if (customPath != null && customPath.isNotEmpty) {
      final dir = Directory(customPath);
      if (await dir.exists()) return dir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}KumikoProjects');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<String> getStorageLocationLabel() async {
    final dir = await _resolveProjectDir();
    return dir.path;
  }

  @override
  Future<String?> chooseCustomDirectory() async {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: 'Select Kumiko Projects Folder',
    );
    if (uri == null) return null;
    final picked = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
    if (picked.isEmpty) return null;
    final dir = Directory(picked);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_customDirKey, picked);
    return picked;
  }

  @override
  Future<List<KumikoProject>> loadAllProjects() async {
    final dir = await _resolveProjectDir();
    final projects = <KumikoProject>[];
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.endsWith('.kmk.json')) {
        try {
          final raw = await entity.readAsString();
          projects.add(
            KumikoProject.fromJson(jsonDecode(raw) as Map<String, dynamic>),
          );
        } catch (_) {
          // Ignore invalid json file
        }
      }
    }
    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  @override
  Future<void> saveProject(KumikoProject project) async {
    final dir = await _resolveProjectDir();
    final safeId = project.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File('${dir.path}${Platform.pathSeparator}$safeId.kmk.json');
    await file.writeAsString(project.toPrettyJson());
  }

  @override
  Future<void> deleteProject(String projectId) async {
    final dir = await _resolveProjectDir();
    final safeId = projectId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File('${dir.path}${Platform.pathSeparator}$safeId.kmk.json');
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async {
    final savedUri = await FilePicker.saveFile(
      dialogTitle: 'Save $suggestedFileName',
      fileName: suggestedFileName,
      bytes: bytes,
      allowedExtensions: [extension],
    );
    if (savedUri != null) {
      return savedUri.scheme == 'file'
          ? savedUri.toFilePath()
          : savedUri.toString();
    }
    // Fallback: write directly to project directory if dialog not supported
    if (Platform.isAndroid || Platform.isIOS) {
      final dir = await _resolveProjectDir();
      final outPath = '${dir.path}${Platform.pathSeparator}$suggestedFileName';
      await File(outPath).writeAsBytes(bytes, flush: true);
      return outPath;
    }
    return null;
  }
}
