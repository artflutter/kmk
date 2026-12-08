import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../data/makerworld_asset_loader.dart';
import '../engine/kumiko_grid.dart';
import '../engine/makerworld_automator.dart';
import '../engine/panel_calculator.dart';
import '../engine/panel_image_renderer.dart';
import '../engine/threemf_exporter.dart';
import '../models/kumiko_project.dart';
import '../storage/project_storage.dart';
import '../storage/supabase_connection_service.dart';
import '../storage/supabase_project_storage.dart';

enum DesignerToolMode { paint, select, bgPaint, eyedropper }

enum SymmetryMode {
  none('Off'),
  horizontal('Mirror X'),
  vertical('Mirror Y'),
  fourWay('4-Way'),
  tileAll('Tile All');

  final String label;
  const SymmetryMode(this.label);
}

enum AppWorkflowStep {
  setup('1. Panel Size'),
  design('2. Design'),
  export3mf('3. 3MF Export'),
  assembly('4. Assembly Guide');

  final String label;
  const AppWorkflowStep(this.label);
}

class KumikoController extends ChangeNotifier {
  final ProjectStorage storage;
  final bool _injectedStorage;
  final SupabaseConnectionService supabaseService;
  final Uuid _uuid = const Uuid();

  AppWorkflowStep _currentStep = AppWorkflowStep.setup;
  List<KumikoProject> _projects = [];
  late KumikoProject _project;
  late KumikoGrid _grid;
  bool _hasGrid = false;
  late PanelCalculationResult _calc;
  String _storageLocationLabel = 'Loading...';
  bool _isInitialized = false;
  bool _isSaving = false;
  DateTime? _lastSavedAt;
  String? _lastSaveError;
  int _saveGeneration = 0;

  // Optional user-connected Supabase Cloud backend
  SupabaseConnectionState _supabaseState = SupabaseConnectionState.disconnected;
  SupabaseConnectionConfig? _supabaseConfig;
  SupabaseProjectStorage? _supabaseStorage;
  String? _supabaseStatusMessage;
  bool _isUploadingAsset = false;
  String? _lastUploadStatus;

  // Designer state
  DesignerToolMode _toolMode = DesignerToolMode.paint;
  SymmetryMode _symmetryMode = SymmetryMode.none;
  String _activePatternId = 'asanoha'; // #1 Asa-no-ha
  Color _activeColor = const Color(0xFFD3B7A7); // Latte Brown
  Color _activeBgColor = const Color(0xFF1F1F21); // Charcoal Black
  int _activeRotation = 0;
  bool _activeMirrored = false;
  bool _backlightPreview = false;
  bool _showSubpanelOverlay = false;
  String? _lastInteractedCellKey;
  final Set<String> _selectedCells = {};
  final Set<String> _favoritePatterns = {
    'asanoha',
    'curved',
    'shippo',
    'rindoasanoha',
    'kazaguruma',
    'sakura',
  };

  // Undo / Redo stacks
  final List<Map<String, TriangleCellDesign>> _undoStack = [];
  final List<Map<String, TriangleCellDesign>> _redoStack = [];
  static const int _maxHistory = 60;

  // Optional imported MakerWorld frame profile (.3mf)
  Uint8List? _makerWorldBytes;
  MakerWorldProfileInspection? _makerWorldInfo;

  // Shared compiled plate plan cache (shared between Export & Assembly Guide)
  // Project snapshots retain config/cells identity for save/checklist changes.
  // Include all compilation inputs without walking every cell on each UI event.
  (String, String, PanelConfig, Map<String, TriangleCellDesign>, Uint8List?)?
      _compilationInputs;
  int _compilationRevision = 0;
  String? _cachedPlanKey;
  ThreeMfExportResult? _cachedPlanResult;

  Timer? _autoSaveTimer;

  KumikoController({
    ProjectStorage? storage,
    SupabaseConnectionService? supabaseService,
  })  : _injectedStorage = storage != null,
        storage = storage ?? ProjectStorage.platform(),
        supabaseService = supabaseService ?? SupabaseConnectionService() {
    final now = DateTime.now();
    _project = KumikoProject(
      id: _uuid.v4(),
      name: 'My First Kumiko Panel',
      createdAt: now,
      updatedAt: now,
      config: const PanelConfig(widthTriangles: 8, heightTriangles: 8),
    );
    _recomputeDerived();
  }

  // Getters
  ProjectStorage get activeStorage => _supabaseStorage ?? storage;
  AppWorkflowStep get currentStep => _currentStep;
  List<KumikoProject> get projects => List.unmodifiable(_projects);
  KumikoProject get project => _project;
  PanelConfig get config => _project.config;
  KumikoGrid get grid => _grid;
  PanelCalculationResult get calc => _calc;
  String get storageLocationLabel => _storageLocationLabel;
  bool get isInitialized => _isInitialized;
  bool get isSaving => _isSaving;
  DateTime? get lastSavedAt => _lastSavedAt;
  String? get lastSaveError => _lastSaveError;

  SupabaseConnectionState get supabaseState => _supabaseState;
  SupabaseConnectionConfig? get supabaseConfig => _supabaseConfig;
  bool get isSupabaseConnected =>
      _supabaseState == SupabaseConnectionState.ready &&
      _supabaseStorage != null;
  String? get supabaseStatusMessage => _supabaseStatusMessage;
  bool get isUploadingAsset => _isUploadingAsset;
  String? get lastUploadStatus => _lastUploadStatus;
  CloudProjectAssets? get currentCloudAssets =>
      _supabaseStorage?.cachedAssetsFor(_project.id);

  DesignerToolMode get toolMode => _toolMode;
  SymmetryMode get symmetryMode => _symmetryMode;
  String get activePatternId => _activePatternId;
  Color get activeColor => _activeColor;
  Color get activeBgColor => _activeBgColor;
  int get activeRotation => _activeRotation;
  bool get activeMirrored => _activeMirrored;
  bool get backlightPreview => _backlightPreview;
  bool get showSubpanelOverlay => _showSubpanelOverlay;
  Set<String> get selectedCells => _selectedCells;
  Set<String> get favoritePatterns => _favoritePatterns;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  Uint8List? get makerWorldBytes => _makerWorldBytes;
  MakerWorldProfileInspection? get makerWorldInfo => _makerWorldInfo;

  Future<void> initialize() async {
    // Only auto-restore a saved Supabase cloud session in normal app launches
    // (never when a test injects a mock/in-memory ProjectStorage).
    if (!_injectedStorage) {
      final saved = await supabaseService.loadSavedConnection();
      if (saved != null) {
        _supabaseConfig = saved;
        _supabaseState = SupabaseConnectionState.connecting;
        final candidateClient = supabaseService.createClient(saved);
        final probe = await supabaseService.probeTargetProject(candidateClient);
        if (probe.state == SupabaseConnectionState.ready) {
          _supabaseStorage = SupabaseProjectStorage(
            client: candidateClient,
            config: saved,
            binaryDownloadDelegate: storage,
          );
          _supabaseState = SupabaseConnectionState.ready;
          _supabaseStatusMessage = null;
        } else {
          candidateClient.dispose();
          _supabaseState = probe.state;
          _supabaseStatusMessage = probe.message;
        }
      }
    }

    try {
      _storageLocationLabel = await activeStorage.getStorageLocationLabel();
      _projects = await activeStorage.loadAllProjects();
    } catch (e) {
      // Fallback cleanly to local storage if cloud load fails on boot
      if (_supabaseStorage != null) {
        _supabaseStorage!.dispose();
        _supabaseStorage = null;
        _supabaseState = SupabaseConnectionState.unavailable;
        _supabaseStatusMessage =
            'Could not load projects from Supabase (falling back to local storage): $e';
      }
      _storageLocationLabel = await storage.getStorageLocationLabel();
      _projects = await storage.loadAllProjects();
    }

    if (_projects.isNotEmpty) {
      _project = _projects.first;
    } else {
      // Seed a starter demo panel with classic Asa-no-ha accents so the user
      // immediately sees how gorgeous a panel looks!
      _applyStarterPattern();
      _projects = [_project];
      try {
        await activeStorage.saveProject(_project);
      } catch (e) {
        _lastSaveError = '$e';
      }
    }
    _recomputeDerived();
    _isInitialized = true;
    notifyListeners();
  }

  void _applyStarterPattern() {
    final g = KumikoGrid.fromConfig(_project.config);
    final cells = <String, TriangleCellDesign>{};
    final cx = g.innerWidthMm * 0.5;
    final cy = g.innerHeightMm * 0.5;
    final maxDist = math.sqrt(cx * cx + cy * cy);

    for (final cell in g.cells) {
      final dx = cell.centroid.dx - cx;
      final dy = cell.centroid.dy - cy;
      final dist = math.sqrt(dx * dx + dy * dy);
      final ratio = dist / maxDist;
      if (ratio < 0.35) {
        cells[cell.key] = const TriangleCellDesign(
          patternId: 'sakura',
          color: Color(0xFF8C2D2B), // Dark Red
        );
      } else if (ratio < 0.65) {
        cells[cell.key] = const TriangleCellDesign(
          patternId: 'asanoha',
          color: Color(0xFFD3B7A7), // Latte Brown
        );
      } else {
        cells[cell.key] = const TriangleCellDesign(
          patternId: 'shippo',
          color: Color(0xFF0078BF), // Marine Blue
        );
      }
    }
    _project = _project.copyWith(cells: cells);
  }

  void _recomputeDerived() {
    // Keep lattice geometry alive across cell edits and color changes.
    if (!_hasGrid || !identical(_grid.config, _project.config)) {
      _grid = KumikoGrid.fromConfig(_project.config);
      _hasGrid = true;
    }
    _calc = PanelCalculator.calculate(_project.config, _project.cells);
  }

  void _scheduleAutoSave() {
    _project = _project.copyWith(updatedAt: DateTime.now());
    _upsertProjectInList(_project);
    _autoSaveTimer?.cancel();
    final snapshot = _project;
    final targetStorage = activeStorage;
    final gen = ++_saveGeneration;
    _autoSaveTimer = Timer(const Duration(milliseconds: 500), () async {
      if (_saveGeneration != gen) return;
      _isSaving = true;
      _lastSaveError = null;
      notifyListeners();
      try {
        await targetStorage.saveProject(snapshot);
        if (_saveGeneration == gen) {
          _lastSavedAt = DateTime.now();
        }
      } catch (e) {
        if (_saveGeneration == gen) {
          _lastSaveError = '$e';
        }
      } finally {
        if (_saveGeneration == gen) {
          _isSaving = false;
          notifyListeners();
        }
      }
    });
  }

  Future<void> _flushPendingSave() async {
    if (_autoSaveTimer?.isActive == true) {
      _autoSaveTimer?.cancel();
      _saveGeneration++;
      try {
        await activeStorage.saveProject(_project);
        _lastSavedAt = DateTime.now();
      } catch (e) {
        _lastSaveError = '$e';
      }
    }
  }

  void _upsertProjectInList(KumikoProject p) {
    final idx = _projects.indexWhere((x) => x.id == p.id);
    if (idx >= 0) {
      _projects[idx] = p;
    } else {
      _projects.insert(0, p);
    }
    _projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  void setWorkflowStep(AppWorkflowStep step) {
    if (_currentStep == step) return;
    _currentStep = step;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Project Management & Storage
  // ---------------------------------------------------------------------------

  Future<void> chooseStorageDirectory() async {
    final newPath = await storage.chooseCustomDirectory();
    if (newPath == null) return;
    _storageLocationLabel = newPath;
    _projects = await storage.loadAllProjects();
    if (_projects.isNotEmpty) {
      _project = _projects.first;
      _selectedCells.clear();
      _undoStack.clear();
      _redoStack.clear();
      _recomputeDerived();
    } else {
      await storage.saveProject(_project);
      _projects = [_project];
    }
    notifyListeners();
  }

  Future<void> createNewProject({
    required String name,
    PanelConfig? config,
  }) async {
    await _flushPendingSave();
    final now = DateTime.now();
    _project = KumikoProject(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? 'Untitled Kumiko' : name.trim(),
      createdAt: now,
      updatedAt: now,
      config: config ?? const PanelConfig(widthTriangles: 8, heightTriangles: 8),
    );
    _selectedCells.clear();
    _undoStack.clear();
    _redoStack.clear();
    _recomputeDerived();
    _upsertProjectInList(_project);
    await activeStorage.saveProject(_project);
    notifyListeners();
  }

  void selectProject(String projectId) {
    final found = _projects.where((p) => p.id == projectId).firstOrNull;
    if (found == null) return;
    if (_autoSaveTimer?.isActive == true) {
      final prevSnapshot = _project;
      final prevStorage = activeStorage;
      _autoSaveTimer?.cancel();
      _saveGeneration++;
      unawaited(prevStorage.saveProject(prevSnapshot).catchError((_) {}));
    }
    _project = found;
    _selectedCells.clear();
    _undoStack.clear();
    _redoStack.clear();
    _recomputeDerived();
    notifyListeners();
  }

  Future<void> renameProject(String newName) async {
    if (newName.trim().isEmpty) return;
    _project = _project.copyWith(name: newName.trim());
    _scheduleAutoSave();
    notifyListeners();
  }

  Future<void> duplicateCurrentProject() async {
    await _flushPendingSave();
    final now = DateTime.now();
    final copy = _project.copyWith(
      id: _uuid.v4(),
      name: '${_project.name} (Copy)',
      createdAt: now,
      updatedAt: now,
      cells: Map<String, TriangleCellDesign>.from(_project.cells),
    );
    _project = copy;
    _upsertProjectInList(copy);
    await activeStorage.saveProject(copy);
    notifyListeners();
  }

  Future<void> deleteProject(String projectId) async {
    if (_project.id == projectId) {
      _autoSaveTimer?.cancel();
      _saveGeneration++;
    }
    await activeStorage.deleteProject(projectId);
    _projects.removeWhere((p) => p.id == projectId);
    if (_project.id == projectId) {
      if (_projects.isNotEmpty) {
        _project = _projects.first;
      } else {
        await createNewProject(name: 'New Kumiko Panel');
        return;
      }
      _selectedCells.clear();
      _undoStack.clear();
      _redoStack.clear();
      _recomputeDerived();
    }
    notifyListeners();
  }

  Future<String?> exportProjectJsonFile() async {
    final bytes = Uint8List.fromList(utf8.encode(_project.toPrettyJson()));
    final safe = _project.name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return activeStorage.saveBinaryFile(
      bytes: bytes,
      suggestedFileName: '$safe.kmk.json',
      extension: 'json',
    );
  }

  Future<void> importProjectJson(String jsonContent) async {
    await _flushPendingSave();
    final parsed = KumikoProject.fromJson(
      jsonDecode(jsonContent) as Map<String, dynamic>,
    );
    final imported = parsed.copyWith(
      id: _uuid.v4(),
      updatedAt: DateTime.now(),
    );
    _project = imported;
    _selectedCells.clear();
    _undoStack.clear();
    _redoStack.clear();
    _recomputeDerived();
    _upsertProjectInList(imported);
    await activeStorage.saveProject(imported);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // User Supabase Cloud Storage Connection & Asset Uploads
  // ---------------------------------------------------------------------------

  Future<({SupabaseConnectionState state, String? message})> connectSupabase(
    SupabaseConnectionConfig config, {
    bool copyCurrentProjectToCloud = true,
  }) async {
    await _flushPendingSave();
    _supabaseState = SupabaseConnectionState.connecting;
    _supabaseConfig = config;
    _supabaseStatusMessage = null;
    notifyListeners();

    final candidateClient = supabaseService.createClient(config);
    final probe = await supabaseService.probeTargetProject(candidateClient);

    if (probe.state != SupabaseConnectionState.ready) {
      candidateClient.dispose();
      _supabaseState = probe.state;
      _supabaseStatusMessage = probe.message;
      // Save credentials even in needsSetup so user can run SQL and click Retry
      if (probe.state == SupabaseConnectionState.needsSetup) {
        await supabaseService.saveConnection(config);
      }
      notifyListeners();
      return probe;
    }

    // Commit connection cleanly
    final oldCloud = _supabaseStorage;
    final newCloud = SupabaseProjectStorage(
      client: candidateClient,
      config: config,
      binaryDownloadDelegate: storage,
    );

    final previousLocalProject = _project;
    _supabaseStorage = newCloud;
    _supabaseConfig = config;
    _supabaseState = SupabaseConnectionState.ready;
    _supabaseStatusMessage = null;
    oldCloud?.dispose();

    await supabaseService.saveConnection(config);
    _storageLocationLabel = await newCloud.getStorageLocationLabel();

    final cloudProjects = await newCloud.loadAllProjects();
    if (copyCurrentProjectToCloud &&
        !cloudProjects.any((p) => p.id == previousLocalProject.id)) {
      await newCloud.saveProject(previousLocalProject);
      cloudProjects.insert(0, previousLocalProject);
    }

    if (cloudProjects.isNotEmpty) {
      _projects = cloudProjects;
      _project = copyCurrentProjectToCloud
          ? previousLocalProject
          : cloudProjects.first;
    } else {
      await newCloud.saveProject(previousLocalProject);
      _projects = [previousLocalProject];
      _project = previousLocalProject;
    }
    _selectedCells.clear();
    _undoStack.clear();
    _redoStack.clear();
    _recomputeDerived();
    _lastSavedAt = DateTime.now();
    notifyListeners();

    return (state: SupabaseConnectionState.ready, message: null);
  }

  /// Disconnects from the user's Supabase project, wipes saved connection
  /// credentials from localStorage, disposes the client, and restores local storage.
  Future<void> disconnectSupabase() async {
    _autoSaveTimer?.cancel();
    _saveGeneration++;
    final oldCloud = _supabaseStorage;
    _supabaseStorage = null;
    _supabaseConfig = null;
    _supabaseState = SupabaseConnectionState.disconnected;
    _supabaseStatusMessage = null;
    _lastUploadStatus = null;
    oldCloud?.dispose();

    await supabaseService.clearConnection();
    _storageLocationLabel = await storage.getStorageLocationLabel();
    _projects = await storage.loadAllProjects();
    if (_projects.isNotEmpty) {
      _project = _projects.first;
    } else {
      _applyStarterPattern();
      _projects = [_project];
      await storage.saveProject(_project);
    }
    _selectedCells.clear();
    _undoStack.clear();
    _redoStack.clear();
    _recomputeDerived();
    notifyListeners();
  }

  /// Renders the active Kumiko panel to a crisp PNG and uploads it to the user's
  /// connected Supabase Storage bucket (`kmk-renders`).
  Future<({String path, String publicUrl})> uploadRenderedPanelToSupabase() async {
    final cloud = _supabaseStorage;
    if (cloud == null) {
      throw StateError('Connect a Supabase project first.');
    }
    _isUploadingAsset = true;
    _lastUploadStatus = 'Rendering high-DPI panel PNG...';
    notifyListeners();

    try {
      final snapshot = _project;
      final pngBytes = await KumikoPanelImageRenderer.renderPng(
        grid: _grid,
        cells: snapshot.cells,
        backlightPreview: _backlightPreview,
      );
      _lastUploadStatus =
          'Uploading ${(pngBytes.length / 1024).toStringAsFixed(0)} KB PNG to Supabase Storage...';
      notifyListeners();

      final uploaded = await cloud.uploadRenderedPanelPng(
        project: snapshot,
        pngBytes: pngBytes,
      );
      _lastUploadStatus = 'Uploaded panel render → ${uploaded.path}';
      _lastSavedAt = DateTime.now();
      return uploaded;
    } finally {
      _isUploadingAsset = false;
      notifyListeners();
    }
  }

  /// Uploads a compiled Bambu Studio `.3mf` archive to the user's Supabase
  /// Storage bucket (`kmk-renders`).
  Future<({String path, String publicUrl})> uploadThreeMfToSupabase(
    Uint8List bytes, {
    String fileSuffix = '',
    bool recordInProject = true,
  }) async {
    final cloud = _supabaseStorage;
    if (cloud == null) {
      throw StateError('Connect a Supabase project first.');
    }
    _isUploadingAsset = true;
    _lastUploadStatus =
        'Uploading ${(bytes.length / 1024).toStringAsFixed(0)} KB .3mf to Supabase Storage...';
    notifyListeners();

    try {
      final uploaded = await cloud.uploadThreeMfArchive(
        project: _project,
        bytes: bytes,
        fileSuffix: fileSuffix,
        recordInProject: recordInProject,
      );
      _lastUploadStatus = 'Uploaded .3mf → ${uploaded.path}';
      _lastSavedAt = DateTime.now();
      return uploaded;
    } finally {
      _isUploadingAsset = false;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Panel Config Updates (Step 1)
  // ---------------------------------------------------------------------------

  void updateConfig(PanelConfig newConfig) {
    final validKeys = KumikoGrid.fromConfig(newConfig).cellByKey.keys.toSet();
    final prunedCells = <String, TriangleCellDesign>{
      for (final e in _project.cells.entries)
        if (validKeys.contains(e.key)) e.key: e.value,
    };
    _selectedCells.retainWhere(validKeys.contains);
    _project = _project.copyWith(config: newConfig, cells: prunedCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Designer Tools & Interaction (Step 2)
  // ---------------------------------------------------------------------------

  void setToolMode(DesignerToolMode mode) {
    _toolMode = mode;
    notifyListeners();
  }

  void setSymmetryMode(SymmetryMode mode) {
    _symmetryMode = mode;
    notifyListeners();
  }

  void setActivePattern(String patternId) {
    _activePatternId = patternId;
    if (_toolMode == DesignerToolMode.select && _selectedCells.isNotEmpty) {
      applyPatternToSelection(patternId);
    } else {
      notifyListeners();
    }
  }

  void setActiveColor(Color color) {
    _activeColor = color;
    if (_toolMode == DesignerToolMode.select && _selectedCells.isNotEmpty) {
      applyColorToSelection(color);
    } else {
      notifyListeners();
    }
  }

  void setActiveBgColor(Color color) {
    _activeBgColor = color;
    if (_toolMode == DesignerToolMode.select && _selectedCells.isNotEmpty) {
      applyBgColorToSelection(color);
    } else {
      notifyListeners();
    }
  }

  void toggleBacklightPreview() {
    _backlightPreview = !_backlightPreview;
    notifyListeners();
  }

  void toggleSubpanelOverlay() {
    _showSubpanelOverlay = !_showSubpanelOverlay;
    notifyListeners();
  }

  void toggleFavoritePattern(String patternId) {
    if (_favoritePatterns.contains(patternId)) {
      _favoritePatterns.remove(patternId);
    } else {
      _favoritePatterns.add(patternId);
    }
    notifyListeners();
  }

  void _pushUndoSnapshot() {
    _undoStack.add(Map<String, TriangleCellDesign>.from(_project.cells));
    if (_undoStack.length > _maxHistory) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(Map<String, TriangleCellDesign>.from(_project.cells));
    final prev = _undoStack.removeLast();
    _project = _project.copyWith(cells: prev);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(Map<String, TriangleCellDesign>.from(_project.cells));
    final next = _redoStack.removeLast();
    _project = _project.copyWith(cells: next);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  List<({KumikoGridCell cell, Offset mirroredPoint})> _expandSymmetryTargets(
    KumikoGridCell cell,
    Offset clickMm,
  ) {
    switch (_symmetryMode) {
      case SymmetryMode.none:
        return [(cell: cell, mirroredPoint: clickMm)];
      case SymmetryMode.horizontal:
        return _grid.symmetricTargets(cell, clickMm, mirrorHorizontal: true);
      case SymmetryMode.vertical:
        return _grid.symmetricTargets(cell, clickMm, mirrorVertical: true);
      case SymmetryMode.fourWay:
        return _grid.symmetricTargets(
          cell,
          clickMm,
          mirrorHorizontal: true,
          mirrorVertical: true,
        );
      case SymmetryMode.tileAll:
        final rot = cell.rotationForPoint(clickMm);
        return _grid.cells
            .where((c) => c.pointsRight == cell.pointsRight && !c.isHalf)
            .map((c) => (cell: c, mirroredPoint: c.cornerForRotation(rot)))
            .toList();
    }
  }

  /// Called when user taps or drags over a triangle cell in the designer.
  /// In Paint mode, the clicked corner determines the infill's 120° orientation!
  void interactWithCell(
    KumikoGridCell cell, {
    required Offset clickMm,
    required bool isDragContinuation,
    bool? dragSelectTargetState,
  }) {
    _lastInteractedCellKey = cell.key;
    switch (_toolMode) {
      case DesignerToolMode.eyedropper:
        final existing = _project.cells[cell.key];
        if (existing != null) {
          _activePatternId = existing.patternId;
          _activeColor = existing.color;
          _activeRotation = existing.rotationSteps;
          _activeMirrored = existing.mirrored;
          if (existing.bgColor != null) _activeBgColor = existing.bgColor!;
        } else {
          _activePatternId = 'empty';
        }
        _toolMode = DesignerToolMode.paint;
        notifyListeners();
        return;

      case DesignerToolMode.select:
        final targets = _expandSymmetryTargets(cell, clickMm);
        final shouldSelect =
            dragSelectTargetState ?? !_selectedCells.contains(cell.key);
        for (final t in targets) {
          if (shouldSelect) {
            _selectedCells.add(t.cell.key);
          } else {
            _selectedCells.remove(t.cell.key);
          }
        }
        notifyListeners();
        return;

      case DesignerToolMode.paint:
        if (!isDragContinuation) _pushUndoSnapshot();
        final clickedRot = cell.rotationForPoint(clickMm);
        _activeRotation = clickedRot;
        final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
        for (final t in _expandSymmetryTargets(cell, clickMm)) {
          final existing = nextCells[t.cell.key];
          if (_activePatternId == 'empty') {
            if (existing?.bgColor != null) {
              nextCells[t.cell.key] = TriangleCellDesign(
                patternId: 'empty',
                bgColor: existing!.bgColor,
              );
            } else {
              nextCells.remove(t.cell.key);
            }
          } else {
            final targetRot = t.cell.rotationForPoint(t.mirroredPoint);
            nextCells[t.cell.key] = TriangleCellDesign(
              patternId: _activePatternId,
              rotationSteps: targetRot,
              mirrored: _activeMirrored,
              color: _activeColor,
              bgColor: existing?.bgColor,
            );
          }
        }
        _project = _project.copyWith(cells: nextCells);
        _recomputeDerived();
        _scheduleAutoSave();
        notifyListeners();
        return;

      case DesignerToolMode.bgPaint:
        if (!isDragContinuation) _pushUndoSnapshot();
        final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
        for (final t in _expandSymmetryTargets(cell, clickMm)) {
          final existing =
              nextCells[t.cell.key] ?? const TriangleCellDesign();
          nextCells[t.cell.key] = existing.copyWith(bgColor: _activeBgColor);
        }
        _project = _project.copyWith(cells: nextCells);
        _recomputeDerived();
        _scheduleAutoSave();
        notifyListeners();
        return;
    }
  }

  /// Right-click quick-rotate (+120°) on any triangle cell (and its symmetric twins).
  void rotateCellAt(KumikoGridCell cell) {
    _lastInteractedCellKey = cell.key;
    final targets = _expandSymmetryTargets(cell, cell.centroid);
    var changed = false;
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final t in targets) {
      final prev = nextCells[t.cell.key];
      if (prev != null && !prev.isEmpty) {
        if (!changed) _pushUndoSnapshot();
        nextCells[t.cell.key] =
            prev.copyWith(rotationSteps: prev.rotationSteps + 1);
        changed = true;
      }
    }
    if (!changed) return;
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  /// Double-click quick-clear: removes the pattern shape from [cell] (and its
  /// symmetric twins) while preserving any custom background triangle color.
  void clearCellShapeAt(KumikoGridCell cell) {
    _lastInteractedCellKey = cell.key;
    final expanded = _expandSymmetryTargets(cell, cell.centroid);
    final targets = expanded.isEmpty
        ? [(cell: cell, mirroredPoint: cell.centroid)]
        : expanded;
    var changed = false;
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final t in targets) {
      final prev = nextCells[t.cell.key];
      if (prev != null && !prev.isEmpty) {
        if (!changed) _pushUndoSnapshot();
        if (prev.bgColor != null) {
          nextCells[t.cell.key] = TriangleCellDesign(
            patternId: 'empty',
            bgColor: prev.bgColor,
          );
        } else {
          nextCells.remove(t.cell.key);
        }
        changed = true;
      }
    }
    if (!changed) return;
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void selectAllCells() {
    _selectedCells
      ..clear()
      ..addAll(_grid.cells.map((c) => c.key));
    _toolMode = DesignerToolMode.select;
    notifyListeners();
  }

  void clearSelection() {
    _selectedCells.clear();
    notifyListeners();
  }

  void selectSameAsSelection() {
    if (_selectedCells.isEmpty) return;
    final sample = _project.cells[_selectedCells.first];
    final targetPat = sample?.patternId ?? 'empty';
    final targetColor = sample?.color;
    for (final c in _grid.cells) {
      final d = _project.cells[c.key];
      final pat = d?.patternId ?? 'empty';
      if (pat == targetPat && (targetPat == 'empty' || d?.color == targetColor)) {
        _selectedCells.add(c.key);
      }
    }
    notifyListeners();
  }

  void applyPatternToSelection(String patternId) {
    final targets = _selectedCells.isEmpty
        ? _grid.cells.map((c) => c.key)
        : _selectedCells;
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final key in targets) {
      final prev = nextCells[key];
      if (patternId == 'empty') {
        if (prev?.bgColor != null) {
          nextCells[key] = TriangleCellDesign(
            patternId: 'empty',
            bgColor: prev!.bgColor,
          );
        } else {
          nextCells.remove(key);
        }
      } else {
        nextCells[key] = TriangleCellDesign(
          patternId: patternId,
          rotationSteps: prev?.rotationSteps ?? _activeRotation,
          mirrored: prev?.mirrored ?? _activeMirrored,
          color: _activeColor,
          bgColor: prev?.bgColor,
        );
      }
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void applyColorToSelection(Color color) {
    if (_selectedCells.isEmpty) return;
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final key in _selectedCells) {
      final prev = nextCells[key];
      if (prev != null && !prev.isEmpty) {
        nextCells[key] = prev.copyWith(color: color);
      }
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void applyBgColorToSelection(Color color) {
    final targets = _selectedCells.isEmpty
        ? _grid.cells.map((c) => c.key)
        : _selectedCells;
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final key in targets) {
      final prev = nextCells[key] ?? const TriangleCellDesign();
      nextCells[key] = prev.copyWith(bgColor: color);
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void rotateSelection120() {
    if (_selectedCells.isEmpty) {
      _activeRotation = (_activeRotation + 1) % 3;
      if (_lastInteractedCellKey != null) {
        final prev = _project.cells[_lastInteractedCellKey!];
        if (prev != null && !prev.isEmpty) {
          _pushUndoSnapshot();
          final nextCells =
              Map<String, TriangleCellDesign>.from(_project.cells);
          nextCells[_lastInteractedCellKey!] =
              prev.copyWith(rotationSteps: prev.rotationSteps + 1);
          _project = _project.copyWith(cells: nextCells);
          _recomputeDerived();
          _scheduleAutoSave();
        }
      }
      notifyListeners();
      return;
    }
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final key in _selectedCells) {
      final prev = nextCells[key];
      if (prev != null && !prev.isEmpty) {
        nextCells[key] = prev.copyWith(rotationSteps: prev.rotationSteps + 1);
      }
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void mirrorSelection() {
    if (_selectedCells.isEmpty) {
      _activeMirrored = !_activeMirrored;
      notifyListeners();
      return;
    }
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final key in _selectedCells) {
      final prev = nextCells[key];
      if (prev != null && !prev.isEmpty) {
        nextCells[key] = prev.copyWith(mirrored: !prev.mirrored);
      }
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  /// Auto-orients selected (or all) cells radially into 6-fold Kumiko flowers
  /// around the nearest hexagonal lattice vertices (ported from `flower()` in kumikodesigner.com)!
  void autoFlowerSelection() {
    final targets = _selectedCells.isEmpty
        ? _grid.cells.map((c) => c.key)
        : _selectedCells;
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    final p = config.pitchMm;
    final dx = _grid.colWidthMm;

    for (final key in targets) {
      final cell = _grid.cellByKey[key];
      final prev = nextCells[key];
      if (cell == null || prev == null || prev.isEmpty) continue;
      // Rotate based on row parity around hex hubs at (odd_col * dx, int_row * p)
      final hubCol = cell.col.isEven ? cell.col + 1 : cell.col;
      final hubX = hubCol * dx;
      final hubRow = (cell.centroid.dy / p).round();
      final hubY = hubRow * p;
      final ang = math.atan2(cell.centroid.dy - hubY, cell.centroid.dx - hubX);
      final sector = (((ang + math.pi) / (math.pi / 3.0)).floor() % 3 + 3) % 3;
      nextCells[key] = prev.copyWith(rotationSteps: sector);
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void fillEmptyCellsWithActive() {
    if (_activePatternId == 'empty') return;
    _pushUndoSnapshot();
    final nextCells = Map<String, TriangleCellDesign>.from(_project.cells);
    for (final c in _grid.cells) {
      final prev = nextCells[c.key];
      if (prev == null || prev.isEmpty) {
        nextCells[c.key] = TriangleCellDesign(
          patternId: _activePatternId,
          rotationSteps: _activeRotation,
          mirrored: _activeMirrored,
          color: _activeColor,
          bgColor: prev?.bgColor,
        );
      }
    }
    _project = _project.copyWith(cells: nextCells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void clearAllInserts() {
    _pushUndoSnapshot();
    _project = _project.copyWith(cells: const {});
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  void applyDesignPreset(String presetId) {
    _pushUndoSnapshot();
    final cells = <String, TriangleCellDesign>{};
    final cx = _grid.innerWidthMm * 0.5;
    final cy = _grid.innerHeightMm * 0.5;
    final maxDist = math.max(1.0, math.sqrt(cx * cx + cy * cy));

    for (final c in _grid.cells) {
      final normX = c.centroid.dx / math.max(1.0, _grid.innerWidthMm);
      final normY = c.centroid.dy / math.max(1.0, _grid.innerHeightMm);
      final dx = c.centroid.dx - cx;
      final dy = c.centroid.dy - cy;
      final dist = math.sqrt(dx * dx + dy * dy) / maxDist;

      if (presetId == 'classic_asanoha') {
        cells[c.key] = const TriangleCellDesign(
          patternId: 'asanoha',
          color: Color(0xFFD3B7A7),
        );
      } else if (presetId == 'japanese_sunset') {
        if (dist < 0.30) {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'sakura',
            color: Color(0xFF8C2D2B),
          );
        } else if (dist < 0.58) {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'asanoha',
            color: Color(0xFFAE835B),
          );
        } else {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'shippo',
            color: Color(0xFF1E3A5F),
          );
        }
      } else if (presetId == 'diagonal_wave') {
        final wave = normX * 0.7 + normY * 0.5 + 0.12 * math.sin(normX * 7.0);
        if (wave < 0.42) {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'curved',
            color: Color(0xFF0078BF),
          );
        } else if (wave < 0.62) {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'kazaguruma',
            color: Color(0xFFF3EFE6),
          );
        } else if (wave < 0.82) {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'kawari',
            color: Color(0xFFD3B7A7),
          );
        } else {
          cells[c.key] = const TriangleCellDesign(
            patternId: 'yae',
            color: Color(0xFF9E492C),
          );
        }
      }
    }

    _project = _project.copyWith(cells: cells);
    _recomputeDerived();
    _scheduleAutoSave();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Assembly Checklist & Step Tracking (Step 4)
  // ---------------------------------------------------------------------------

  void togglePlateCompleted(String plateKey) {
    final next = Set<String>.from(_project.completedPlates);
    if (next.contains(plateKey)) {
      next.remove(plateKey);
    } else {
      next.add(plateKey);
    }
    _project = _project.copyWith(completedPlates: next);
    _scheduleAutoSave();
    notifyListeners();
  }

  void setAssemblyStep(int stepIdx) {
    _project = _project.copyWith(assemblyStepIndex: stepIdx.clamp(0, 7));
    _scheduleAutoSave();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Optional MakerWorld 3MF Profile Integration & 3MF Export (Step 3)
  // ---------------------------------------------------------------------------

  void setMakerWorldProfile(Uint8List bytes, String fileName) {
    _makerWorldInfo =
        BambuThreeMfExporter.inspectMakerWorldThreeMf(bytes, fileName);
    _makerWorldBytes = bytes;
    notifyListeners();
  }

  void clearMakerWorldProfile() {
    _makerWorldBytes = null;
    _makerWorldInfo = null;
    notifyListeners();
  }

  String compilationFingerprint(ThreeMfExportOptions options) {
    final inputs = (_project.id, _project.name, _project.config,
        _project.cells, _makerWorldBytes);
    if (inputs != _compilationInputs) {
      _compilationInputs = inputs;
      _compilationRevision++;
    }
    return '$_compilationRevision|'
        '${options.includeFrameSubpanels}|${options.includeBordersAndSeams}|${options.includeOuterBorders}|'
        '${options.includeLedRails}|'
        '${options.includeWallHangers}|${options.includeBackgroundTriangles}|'
        '${options.includePatternInserts}|${options.integrateBackgroundTriangles}|${options.backgroundIntegrationMode.name}|${options.staggerBorderJoints}|${options.edgeMarginMm}|'
        '${options.partSpacingMm}';
  }

  ThreeMfExportResult? cachedCompiledPlan(ThreeMfExportOptions options) {
    final fp = compilationFingerprint(options);
    return _cachedPlanKey == fp ? _cachedPlanResult : null;
  }

  /// Compiles a 100% authentic Bambu Studio `.3mf` directly from Paper View's
  /// official MakerWorld #1614814 templates (`180by180_v1.3mf` / `250by250_v1.3mf`
  /// + `Inserts.3mf`) using exact 21-plate manual splitting, selection, quantity,
  /// wall-hanger unsuppression, and real `#1`-`#40` insert meshes.
  ///
  /// Uses cooperative async time-slicing so the UI never freezes, with live
  /// progress callbacks and instant cancellation support.
  Future<ThreeMfExportResult> compileOfficialThreeMf({
    required ThreeMfExportOptions options,
    bool encodeZip = true,
    void Function(double progress, String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final fp = compilationFingerprint(options);
    final project = _project;
    final templateBytes = _makerWorldBytes;
    if (!encodeZip && _cachedPlanKey == fp && _cachedPlanResult != null) {
      onProgress?.call(1.0, 'Ready (${_cachedPlanResult!.filePlates.length} plates)');
      return _cachedPlanResult!;
    }
    onProgress?.call(0.01, 'Loading official MakerWorld templates...');
    final frameBytes = templateBytes ??
        await MakerWorldAssetLoader.loadFrameTemplate(project.config);
    if (isCancelled?.call() == true) {
      return MakerWorldAutomator.compileAsync(
        project: project,
        frameTemplateBytes: frameBytes,
        insertsTemplateBytes: Uint8List(0),
        options: options,
        encodeZip: encodeZip,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    onProgress?.call(0.02, 'Loading official Inserts.3mf catalog...');
    final insertsBytes = await MakerWorldAssetLoader.loadInsertsTemplate();
    final res = await MakerWorldAutomator.compileAsync(
      project: project,
      frameTemplateBytes: frameBytes,
      insertsTemplateBytes: insertsBytes,
      options: options,
      encodeZip: encodeZip,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    _cachedPlanKey = fp;
    _cachedPlanResult = res;
    return res;
  }

  Future<({ThreeMfExportResult result, String? savedLocation})> exportThreeMf({
    required ThreeMfExportOptions options,
    bool mergeWithMakerWorld = false,
    ThreeMfExportResult? precompiled,
    void Function(double progress, String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final res = (precompiled != null && precompiled.bytes.isNotEmpty)
        ? precompiled
        : await compileOfficialThreeMf(
            options: options,
            encodeZip: true,
            onProgress: onProgress,
            isCancelled: isCancelled,
          );
    final safeName = _project.name
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    // Bambu Studio opens at most 36 plates per project, so large exports
    // arrive as several numbered files.
    final saved = <String>[];
    for (final f in res.files) {
      final suffix =
          f.partCount > 1 ? '_part${f.partIndex}of${f.partCount}' : '';
      final loc = await storage.saveBinaryFile(
        bytes: f.bytes,
        suggestedFileName:
            '${safeName}_${config.widthTriangles}x${config.heightTriangles}_BambuStudio$suffix.3mf',
        extension: '3mf',
      );
      if (loc == null) break;
      saved.add(loc);
      if (f.partIndex < f.partCount) {
        // Give the browser a beat between consecutive downloads.
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    return (result: res, savedLocation: saved.isEmpty ? null : saved.join('\n'));
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _saveGeneration++;
    _supabaseStorage?.dispose();
    supabaseService.dispose();
    super.dispose();
  }
}
