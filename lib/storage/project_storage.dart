import 'dart:typed_data';
import '../models/kumiko_project.dart';
import 'project_storage_stub.dart'
    if (dart.library.js_interop) 'project_storage_web.dart'
    if (dart.library.io) 'project_storage_native.dart';

abstract class ProjectStorage {
  /// Human-readable description of where projects are currently stored
  /// (e.g. "Browser Page Storage (localStorage)" or "/Users/.../KumikoProjects").
  Future<String> getStorageLocationLabel();

  /// Whether changing the storage folder path is supported on this platform.
  bool get supportsCustomDirectory;

  /// Picks a new native directory for saving projects (returns new path or null).
  Future<String?> chooseCustomDirectory();

  Future<List<KumikoProject>> loadAllProjects();
  Future<void> saveProject(KumikoProject project);
  Future<void> deleteProject(String projectId);

  /// Saves/downloads a binary file (e.g. `.3mf` or `.kmk.json`).
  /// Returns the saved path or download message, or null if cancelled.
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  });

  factory ProjectStorage.platform() => createPlatformStorage();
}
