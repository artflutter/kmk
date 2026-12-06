import 'dart:typed_data';
import '../models/kumiko_project.dart';
import 'project_storage.dart';

ProjectStorage createPlatformStorage() => _MemoryFallbackStorage();

class _MemoryFallbackStorage implements ProjectStorage {
  final Map<String, KumikoProject> _store = {};

  @override
  bool get supportsCustomDirectory => false;

  @override
  Future<String?> chooseCustomDirectory() async => null;

  @override
  Future<String> getStorageLocationLabel() async => 'In-Memory Storage';

  @override
  Future<List<KumikoProject>> loadAllProjects() async =>
      _store.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  Future<void> saveProject(KumikoProject project) async {
    _store[project.id] = project;
  }

  @override
  Future<void> deleteProject(String projectId) async {
    _store.remove(projectId);
  }

  @override
  Future<String?> saveBinaryFile({
    required Uint8List bytes,
    required String suggestedFileName,
    required String extension,
  }) async =>
      suggestedFileName;
}
