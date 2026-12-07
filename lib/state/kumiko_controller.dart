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
import '../engine/threemf_exporter.dart';
import '../models/kumiko_project.dart';
import '../storage/project_storage.dart';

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
  final Uuid _uuid = const Uuid();

  AppWorkflowStep _currentStep = AppWorkflowStep.setup;
  List<KumikoProject> _projects = [];
  late KumikoProject _project;
  late KumikoGrid _grid;
  late PanelCalculationResult _calc;
  String _storageLocationLabel = 'Loading...';
  bool _isInitialized = false;
  bool _isSaving = false;
  DateTime? _lastSavedAt;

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
  String? _cachedPlanKey;
  ThreeMfExportResult? _cachedPlanResult;

  Timer? _autoSaveTimer;

  KumikoController({ProjectStorage? storage})
      : storage = storage ?? ProjectStorage.platform() {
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
    _storageLocationLabel = await storage.getStorageLocationLabel();
    _projects = await storage.loadAllProjects();
    if (_projects.isNotEmpty) {
      _project = _projects.first;
    } else {
      // Seed a starter demo panel with classic Asa-no-ha accents so the user
      // immediately sees how gorgeous a panel looks!
      _applyStarterPattern();
      _projects = [_project];
      await storage.saveProject(_project);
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
    _grid = KumikoGrid.fromConfig(_project.config);
    _calc = PanelCalculator.calculate(_project.config, _project.cells);
  }

  void _scheduleAutoSave() {
    _project = _project.copyWith(updatedAt: DateTime.now());
    _upsertProjectInList(_project);
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 500), () async {
      _isSaving = true;
      notifyListeners();
      await storage.saveProject(_project);
      _isSaving = false;
      _lastSavedAt = DateTime.now();
      notifyListeners();
    });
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
    await storage.saveProject(_project);
    notifyListeners();
  }

  void selectProject(String projectId) {
    final found = _projects.where((p) => p.id == projectId).firstOrNull;
    if (found == null) return;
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
    await storage.saveProject(copy);
    notifyListeners();
  }

  Future<void> deleteProject(String projectId) async {
    await storage.deleteProject(projectId);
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
    return storage.saveBinaryFile(
      bytes: bytes,
      suggestedFileName: '$safe.kmk.json',
      extension: 'json',
    );
  }

  Future<void> importProjectJson(String jsonContent) async {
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
    await storage.saveProject(imported);
    notifyListeners();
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
    final c = _project.config;
    final cellHash = Object.hashAllUnordered([
      for (final e in _project.cells.entries)
        Object.hash(
          e.key,
          e.value.patternId,
          e.value.color.toARGB32(),
          e.value.bgColor?.toARGB32() ?? 0,
        ),
    ]);
    return '${_project.id}|${c.widthTriangles}x${c.heightTriangles}|'
        '${c.effectiveBedSizeMm}|${c.pitchMm}|${c.frameDepthMm}|'
        '${c.frameColor.toARGB32()}|${c.defaultBgColor.toARGB32()}|$cellHash|'
        '${options.includeFrameSubpanels}|${options.includeBordersAndSeams}|'
        '${options.includeWallHangers}|${options.includeBackgroundTriangles}|'
        '${options.includePatternInserts}|${options.edgeMarginMm}|'
        '${_makerWorldInfo?.fileName ?? "bundled"}';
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
    if (!encodeZip && _cachedPlanKey == fp && _cachedPlanResult != null) {
      onProgress?.call(1.0, 'Ready (${_cachedPlanResult!.plates.length} plates)');
      return _cachedPlanResult!;
    }
    onProgress?.call(0.01, 'Loading official MakerWorld templates...');
    final frameBytes = _makerWorldBytes ??
        await MakerWorldAssetLoader.loadFrameTemplate(_project.config);
    if (isCancelled?.call() == true) {
      return MakerWorldAutomator.compileAsync(
        project: _project,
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
      project: _project,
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
    final fileName =
        '${safeName}_${config.widthTriangles}x${config.heightTriangles}_BambuStudio.3mf';
    final saved = await storage.saveBinaryFile(
      bytes: res.bytes,
      suggestedFileName: fileName,
      extension: '3mf',
    );
    return (result: res, savedLocation: saved);
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    super.dispose();
  }
}
