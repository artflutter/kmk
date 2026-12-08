import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../data/makerworld_templates.dart';
import '../engine/mesh_builder.dart';
import '../engine/plate_packer.dart';
import '../engine/threemf_exporter.dart';
import '../models/kumiko_project.dart';
import '../state/kumiko_controller.dart';
import '../widgets/plate_minimap_painter.dart';

class ExportScreen extends StatefulWidget {
  final KumikoController controller;
  const ExportScreen({super.key, required this.controller});

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  bool _includeSubpanels = true;
  bool _includeBorders = true;
  bool _includeOuterBorders = true;
  bool _includeLedRails = true;
  bool _includeHangers = true;
  bool _includeBgTriangles = true;
  bool _includePatternInserts = true;
  double _edgeMarginMm = 12.0;

  bool _isCompiling = false;
  double _compileProgress = 0.0;
  String _compileStatus = 'Preparing official MakerWorld templates...';
  ThreeMfExportResult? _previewResult;
  Object? _compileError;
  int _compileGeneration = 0;
  String? _compiledKey;

  bool _isExporting = false;
  double _exportProgress = 0.0;
  String _exportStatus = 'Packaging official .3mf...';
  String? _packagedKey;
  ThreeMfExportResult? _packagedResult;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _syncCompileState(notify: false);
  }

  @override
  void didUpdateWidget(covariant ExportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _syncCompileState(notify: false);
  }

  @override
  void dispose() {
    _compileGeneration++;
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _syncCompileState(notify: true);
  }

  bool get _wantsFrame =>
      _includeSubpanels || _includeBorders || _includeOuterBorders || _includeLedRails || _includeHangers;

  bool get _blockedByMinSize =>
      _wantsFrame && !widget.controller.calc.makerWorldPlan.isSupportedByProfile;

  bool get _hasAnyPlateGroup =>
      _includeSubpanels ||
      _includeBorders ||
      _includeOuterBorders ||
      _includeLedRails ||
      _includeHangers ||
      _includeBgTriangles ||
      _includePatternInserts;

  ThreeMfExportOptions get _options => ThreeMfExportOptions(
        includeFrameSubpanels: _includeSubpanels,
        includeBordersAndSeams: _includeBorders,
        includeOuterBorders: _includeOuterBorders,
        staggerBorderJoints: widget.controller.config.staggerBorderJoints,
        includeLedRails: _includeLedRails,
        includeWallHangers: _includeHangers,
        includeBackgroundTriangles: _includeBgTriangles,
        includePatternInserts: _includePatternInserts,
        integrateBackgroundTriangles: widget.controller.config.integrateBackgroundTriangles &&
            _includeSubpanels && _includeBorders && _includeBgTriangles,
        backgroundIntegrationMode: widget.controller.config.backgroundIntegrationMode,
        edgeMarginMm: _edgeMarginMm,
      );

  String _computeCacheKey() =>
      widget.controller.compilationFingerprint(_options);

  int get _integratedBackgroundCount => !_options.integrateBackgroundTriangles ? 0 :
      widget.controller.calc.bgColorCounts.values
          .where((g) => widget.controller.config.integratesBackgroundColor(g.color))
          .fold(0, (n, g) => n + g.fullCount + g.halfCount);

  int get _looseBackgroundCount =>
      widget.controller.config.totalCellCount - _integratedBackgroundCount;

  void _syncCompileState({bool notify = true}) {
    if (_blockedByMinSize || !_hasAnyPlateGroup) {
      _compileGeneration++;
      if (_isCompiling || _previewResult != null || _compileError != null) {
        void reset() {
          _isCompiling = false;
          _compileProgress = 0.0;
          _previewResult = null;
          _compileError = null;
          _compiledKey = null;
        }

        if (notify && mounted) {
          setState(reset);
        } else {
          reset();
        }
      }
      return;
    }

    final key = _computeCacheKey();
    if (_compiledKey == key && (_isCompiling || _previewResult != null)) {
      return;
    }
    _startPreviewCompile(key, notify: notify);
  }

  Future<void> _startPreviewCompile(String key, {bool notify = true}) async {
    final gen = ++_compileGeneration;
    _compiledKey = key;
    void markStart() {
      _isCompiling = true;
      _compileProgress = 0.02;
      _compileStatus = 'Loading official MakerWorld templates...';
      _compileError = null;
    }

    if (notify && mounted) {
      setState(markStart);
    } else {
      markStart();
    }

    try {
      final result = await widget.controller.compileOfficialThreeMf(
        options: _options,
        encodeZip: false,
        isCancelled: () => !mounted || _compileGeneration != gen,
        onProgress: (p, msg) {
          if (!mounted || _compileGeneration != gen) return;
          final clamped = p.clamp(0.0, 1.0);
          if ((clamped - _compileProgress).abs() >= 0.01 ||
              msg != _compileStatus ||
              clamped >= 1.0) {
            setState(() {
              _compileProgress = clamped;
              _compileStatus = msg;
            });
          }
        },
      );
      if (!mounted || _compileGeneration != gen) return;
      setState(() {
        _previewResult = result;
        _compileProgress = 1.0;
        _compileStatus = 'Ready (${result.filePlates.length} plates)';
        _isCompiling = false;
        _compileError = null;
      });
    } on PackCancelledException {
      // A newer configuration superseded this compilation; ignore silently.
    } catch (e) {
      if (!mounted || _compileGeneration != gen) return;
      setState(() {
        _compileError = e;
        _isCompiling = false;
      });
    }
  }

  void _updateOption(VoidCallback mutate) {
    setState(mutate);
    _syncCompileState();
  }

  Future<void> _saveToSupabaseCloud() async {
    final key = _computeCacheKey();
    final gen = _compileGeneration;
    setState(() {
      _isExporting = true;
      _exportProgress = 0.02;
      _exportStatus = 'Packaging .3mf & rendering panel PNG for Supabase...';
      _statusMessage = null;
    });
    try {
      final cachedZip = (_packagedKey == key &&
              _packagedResult != null &&
              _packagedResult!.bytes.isNotEmpty)
          ? _packagedResult
          : null;
      final zipRes = cachedZip ??
          await widget.controller.compileOfficialThreeMf(
            options: _options,
            encodeZip: true,
            isCancelled: () => !mounted || _compileGeneration != gen,
            onProgress: (p, msg) {
              if (!mounted) return;
              setState(() {
                _exportProgress = (p * 0.85).clamp(0.02, 0.85);
                _exportStatus = msg;
              });
            },
          );
      if (!mounted) return;
      setState(() {
        _packagedKey = key;
        _packagedResult = zipRes;
        _exportProgress = 0.90;
        _exportStatus = 'Uploading rendered panel PNG to Supabase Storage...';
      });
      final pngOut = await widget.controller.uploadRenderedPanelToSupabase();
      if (!mounted) return;
      setState(() {
        _exportProgress = 0.95;
        _exportStatus = 'Uploading .3mf archive to Supabase Storage...';
      });
      final modelPaths = <String>[];
      for (final f in zipRes.files) {
        final out = await widget.controller.uploadThreeMfToSupabase(
          f.bytes,
          fileSuffix:
              f.partCount > 1 ? '_part${f.partIndex}of${f.partCount}' : '',
          recordInProject: f.partIndex == 1,
        );
        modelPaths.add(out.path);
      }
      if (!mounted) return;
      setState(() {
        _exportProgress = 1.0;
        _statusMessage = 'Saved to Supabase Storage!\n• Panel PNG: ${pngOut.path}'
            '${modelPaths.map((p) => '\n• 3MF Archive: $p').join()}';
      });
    } on PackCancelledException {
      if (!mounted) return;
      setState(() => _statusMessage = 'Upload cancelled (settings changed).');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Export failed: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _downloadThreeMf() async {
    final key = _computeCacheKey();
    final gen = _compileGeneration;
    setState(() {
      _isExporting = true;
      _exportProgress = 0.02;
      _exportStatus = 'Packaging official Bambu Studio .3mf...';
      _statusMessage = null;
    });
    try {
      final cachedZip = (_packagedKey == key &&
              _packagedResult != null &&
              _packagedResult!.bytes.isNotEmpty)
          ? _packagedResult
          : null;
      final out = await widget.controller.exportThreeMf(
        options: _options,
        precompiled: cachedZip,
        isCancelled: () => !mounted || _compileGeneration != gen,
        onProgress: (p, msg) {
          if (!mounted) return;
          final clamped = p.clamp(0.0, 1.0);
          if ((clamped - _exportProgress).abs() >= 0.01 ||
              msg != _exportStatus ||
              clamped >= 1.0) {
            setState(() {
              _exportProgress = clamped;
              _exportStatus = msg;
            });
          }
        },
      );
      if (!mounted) return;
      final kb = (out.result.totalBytes / 1024.0).toStringAsFixed(1);
      final files = out.result.files.length;
      setState(() {
        _packagedKey = key;
        _packagedResult = out.result;
        _previewResult = out.result;
        _exportProgress = 1.0;
        _statusMessage = out.savedLocation != null
            ? 'Saved official MakerWorld Bambu Studio .3mf '
                '(${out.result.filePlates.length} plates'
                '${files > 1 ? ' in $files files — Bambu Studio opens max $kBambuMaxPlatesPerFile plates per file' : ''}, '
                '${out.result.totalObjectInstances} parts, $kb KB) → ${out.savedLocation}'
            : 'Export cancelled.';
      });
    } on PackCancelledException {
      if (!mounted) return;
      setState(() => _statusMessage = 'Export cancelled (settings changed).');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Export failed: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final cfg = ctrl.config;
    final calc = ctrl.calc;
    final plan = calc.makerWorldPlan;
    final profile = plan.profile;
    final bedSize = profile.physicalBedSizeMm;
    final blockedByMinSize = _blockedByMinSize;
    final wide = MediaQuery.of(context).size.width >= 980;
    final currentKey = _computeCacheKey();
    final activeBytes = (_packagedKey == currentKey &&
            _packagedResult != null &&
            _packagedResult!.bytes.isNotEmpty)
        ? _packagedResult!.bytes
        : _previewResult?.bytes;

    final leftConfigPane = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Official MakerWorld .3mf Compiler',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            'Compiles directly from Paper View\'s official MakerWorld #1614814 '
            'models (${profile.id == "small_180" ? "180by180_v1.3mf" : "250by250_v1.3mf"} + Inserts.3mf) '
            'using exact 21-plate manual splitting, selections, quantities & wall hangers.',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.68),
            ),
          ),
          const SizedBox(height: 12),
          // Active Official Profile Summary Card
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF231F1D),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: plan.isSupportedByProfile
                    ? const Color(0xFF4DB6AC).withValues(alpha: 0.5)
                    : const Color(0xFFE57373).withValues(alpha: 0.7),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      plan.isSupportedByProfile
                          ? Icons.verified
                          : Icons.warning_amber_rounded,
                      size: 16,
                      color: plan.isSupportedByProfile
                          ? const Color(0xFF4DB6AC)
                          : const Color(0xFFE57373),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        profile.label,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Text(
                      '${bedSize.round()}×${bedSize.round()} mm',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (plan.isSupportedByProfile)
                  Text(
                    'Grid: ${plan.nCols} cols × ${plan.nRows} rows • '
                    'TR/MR Col ${plan.colIdx}, BL Row ${plan.rowIdx}, '
                    'BR C${plan.colIdx}×R${plan.rowIdx} • '
                    '${calc.wallHangerVariant} TR Hanger auto-enabled',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFFB2DFDB),
                    ),
                  )
                else ...[
                  Text(
                    plan.unsupportedReason ??
                        'Panel is smaller than this MakerWorld profile minimum.',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFFFFCDD2),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (profile.id == 'medium_250' &&
                          cfg.widthTriangles >=
                              MakerWorldProfileSpec.small180.minWidthTriangles &&
                          cfg.heightTriangles >=
                              MakerWorldProfileSpec.small180.minHeightTriangles)
                        FilledButton.tonal(
                          onPressed: () {
                            ctrl.updateConfig(
                              cfg.copyWith(bedPreset: PrinterBedPreset.small180),
                            );
                          },
                          child: const Text(
                            'Use Small 180×180 Profile',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      FilledButton.tonal(
                        onPressed: () {
                          ctrl.updateConfig(
                            cfg.copyWith(
                              widthTriangles: math.max(
                                cfg.widthTriangles,
                                profile.minWidthTriangles,
                              ),
                              heightTriangles: math.max(
                                cfg.heightTriangles,
                                profile.minHeightTriangles,
                              ),
                            ),
                          );
                        },
                        child: Text(
                          'Resize to ≥${profile.minWidthTriangles}×${profile.minHeightTriangles}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: () => _updateOption(() {
                          _includeSubpanels = false;
                          _includeBorders = false;
                          _includeLedRails = false;
                          _includeHangers = false;
                        }),
                        child: const Text(
                          'Inserts & BG Only',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          Builder(
            builder: (context) {
              final plateCount = _previewResult?.filePlates.length;
              final pct = ((_isExporting ? _exportProgress : _compileProgress) *
                      100)
                  .round()
                  .clamp(0, 100);
              final busy = _isExporting || _isCompiling;
              final canDownload = !busy &&
                  !blockedByMinSize &&
                  _hasAnyPlateGroup &&
                  _compileError == null &&
                  plateCount != null;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 52,
                    child: FilledButton.icon(
                      onPressed: canDownload ? _downloadThreeMf : null,
                      icon: busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_for_offline),
                      label: Text(
                        _isExporting
                            ? 'Packaging .3mf ($pct%)...'
                            : _isCompiling
                                ? 'Compiling Plates ($pct%)...'
                                : blockedByMinSize
                                    ? 'Adjust Size or Export Inserts Only'
                                    : !_hasAnyPlateGroup
                                        ? 'Select At Least One Plate Group'
                                        : plateCount != null
                                            ? 'Download .3mf ($plateCount Plates)'
                                            : 'Download .3mf',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                  if (widget.controller.isSupabaseConnected) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: canDownload ? _saveToSupabaseCloud : null,
                      icon: const Icon(
                        Icons.cloud_upload,
                        size: 18,
                        color: Color(0xFF3ECF8E),
                      ),
                      label: const Text(
                        'Save .3mf + Rendered Panel to Supabase',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                  if (busy) ...[
                    const SizedBox(height: 10),
                    _buildProgressStrip(
                      progress:
                          _isExporting ? _exportProgress : _compileProgress,
                      label: _isExporting ? _exportStatus : _compileStatus,
                    ),
                  ],
                ],
              );
            },
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _statusMessage!.startsWith('Export failed')
                    ? const Color(0xFF3A2020)
                    : const Color(0xFF28342A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _statusMessage!.startsWith('Export failed')
                      ? const Color(0xFFE57373)
                      : const Color(0xFF4CAF50),
                ),
              ),
              child: Text(
                _statusMessage!,
                style: TextStyle(
                  fontSize: 12,
                  color: _statusMessage!.startsWith('Export failed')
                      ? const Color(0xFFFFCDD2)
                      : const Color(0xFFC8E6C9),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Included Plate Groups',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.filter_alt_outlined, size: 18),
              label: const Text('Export only outer borders'),
              onPressed: () => _updateOption(() {
                _includeOuterBorders = true;
                _includeSubpanels = false;
                _includeBorders = false;
                _includeLedRails = false;
                _includeHangers = false;
                _includeBgTriangles = false;
                _includePatternInserts = false;
              }),
            ),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Frame Subpanels (Plates 1, 2, 4, 6, 7, 9)',
            ),
            subtitle: const Text(
              'Exact official TL/ML/TR/MR/BL/BR meshes & print overrides',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeSubpanels,
            onChanged: (v) =>
                _updateOption(() => _includeSubpanels = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Outer Frames & Joint Seams'),
            subtitle: const Text(
              'Perimeter comb frames and joint covers; outer trim is selected separately',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeBorders,
            onChanged: (v) => _updateOption(() => _includeBorders = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Outer Borders'),
            subtitle: const Text('Corner and straight outer trim pieces only',
                style: TextStyle(fontSize: 11)),
            value: _includeOuterBorders,
            onChanged: (v) => _updateOption(() => _includeOuterBorders = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Stagger border joints'),
            subtitle: const Text(
                'On: fewer, longer borders that bridge frame joins and fit your bed. Off: original stock pieces. Saved with this project.',
                style: TextStyle(fontSize: 11)),
            value: cfg.staggerBorderJoints,
            onChanged: (v) => widget.controller.updateConfig(
                cfg.copyWith(staggerBorderJoints: v ?? true)),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('LED Rails / Border BG (Plates 17–18 + bundled)'),
            subtitle: const Text(
              '3 mm border-background rails that form the LED strip cavity',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeLedRails,
            onChanged: (v) => _updateOption(() => _includeLedRails = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Wall Hangers (Plate 19 + ${calc.wallHangerVariant} TR)',
            ),
            subtitle: const Text(
              'Official French cleats + drill templates • auto-unsuppressed',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeHangers,
            onChanged: (v) => _updateOption(() => _includeHangers = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              _options.integrateBackgroundTriangles
                  ? 'Background Triangles ($_integratedBackgroundCount integrated · $_looseBackgroundCount separate)'
                  : 'Background Triangles (${cfg.fullTriangleCount} Full + ${cfg.halfTriangleCount} Half)',
            ),
            subtitle: Text(
              _options.integrateBackgroundTriangles
                  ? (_looseBackgroundCount == 0
                      ? 'Included in the comb plates • no separate background plates'
                      : 'Unmatched colours stay on separate background plates')
                  : 'Official Inserts.3mf BG mesh + exact half-cuts • 0.10mm layer',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeBgTriangles,
            onChanged: (v) =>
                _updateOption(() => _includeBgTriangles = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Integrate backgrounds into combs (experimental)'),
            subtitle: const Text(
              'Adds a 0.4 mm backing while keeping your painted colours. '
              'Preserves the decorative-insert seat. '
              '50 mm pitch / 12 mm frame only. '
              'Test one comb first.',
              style: TextStyle(fontSize: 11),
            ),
            value: _options.integrateBackgroundTriangles,
            onChanged: _includeSubpanels && _includeBorders && _includeBgTriangles
                ? (v) => widget.controller.updateConfig(cfg.copyWith(
                    integrateBackgroundTriangles: v ?? false))
                : null,
          ),
          if (_options.integrateBackgroundTriangles)
            DropdownButtonFormField<BackgroundIntegrationMode>(
              initialValue: cfg.backgroundIntegrationMode,
              decoration: const InputDecoration(labelText: 'Background integration'),
              isExpanded: true,
              items: const [
                DropdownMenuItem(value: BackgroundIntegrationMode.matchingFrame,
                    child: Text('Only backgrounds matching the frame colour')),
                DropdownMenuItem(value: BackgroundIntegrationMode.preserveColors,
                    child: Text('All backgrounds — preserve painted colours')),
              ],
              onChanged: (mode) {
                if (mode != null) {
                  widget.controller.updateConfig(cfg.copyWith(backgroundIntegrationMode: mode));
                }
              },
            ),
          if (_options.integrateBackgroundTriangles)
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(
              cfg.backgroundIntegrationMode == BackgroundIntegrationMode.preserveColors
                  ? 'Painted background colours become material parts in each comb. Different colours require multicolour printing.'
                  : 'Only matching colours are fused. Other backgrounds retain their colours and print separately.',
              style: const TextStyle(fontSize: 11),
            )),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Designed Pattern Inserts (${calc.totalDesignedInserts} pcs)',
            ),
            subtitle: const Text(
              'Official Inserts.3mf #1–#40 meshes, single-material per plate',
              style: TextStyle(fontSize: 11),
            ),
            value: _includePatternInserts,
            onChanged: (v) =>
                _updateOption(() => _includePatternInserts = v ?? true),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Insert Plate Edge Margin',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '${_edgeMarginMm.round()} mm (avoids oily edges)',
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFFD99B5E)),
                ),
              ),
            ],
          ),
          Slider(
            value: _edgeMarginMm,
            min: 6,
            max: 24,
            divisions: 9,
            onChanged: (v) => setState(() => _edgeMarginMm = v),
            onChangeEnd: (_) => _syncCompileState(),
          ),
          const Divider(height: 28),
          const Text(
            'Filament Shopping List',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          for (final f in calc.filamentEstimates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: f.color,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.white24),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${f.name} (${f.colorHex})',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          f.usedFor.join(' • '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: Colors.white.withValues(alpha: 0.55),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '~${f.grams.round()} g (${f.spoolsNeeded} spool${f.spoolsNeeded > 1 ? "s" : ""})',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFD99B5E),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => ctrl.setWorkflowStep(AppWorkflowStep.assembly),
            icon: const Icon(Icons.menu_book),
            label: const Text('Open Step-by-Step Assembly Guide →'),
          ),
        ],
      ),
    );

    final rightGalleryPane = blockedByMinSize
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.straighten,
                    size: 48,
                    color: Color(0xFFE57373),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    plan.unsupportedReason ??
                        'Panel is below minimum modular size.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14, color: Colors.white70),
                  ),
                ],
              ),
            ),
          )
        : !_hasAnyPlateGroup
            ? const Center(
                child: Text(
                  'Enable at least one plate group on the left to preview build plates.',
                  style: TextStyle(color: Colors.white54),
                ),
              )
            : _compileError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            size: 40,
                            color: Color(0xFFE57373),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Could not compile .3mf: $_compileError',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Color(0xFFFFCDD2)),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.tonal(
                            onPressed: () =>
                                _startPreviewCompile(_computeCacheKey()),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                : _previewResult == null
                    ? Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: Container(
                            margin: const EdgeInsets.all(24),
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: const Color(0xFF211E1C),
                              borderRadius: BorderRadius.circular(14),
                              border:
                                  Border.all(color: const Color(0xFF3A322C)),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.view_in_ar,
                                      size: 20,
                                      color: Color(0xFFD99B5E),
                                    ),
                                    const SizedBox(width: 10),
                                    const Expanded(
                                      child: Text(
                                        'Compiling Official MakerWorld Plates',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      '${(_compileProgress * 100).round().clamp(0, 100)}%',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFFD99B5E),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: _compileProgress.clamp(0.02, 1.0),
                                    minHeight: 8,
                                    backgroundColor: const Color(0xFF332D29),
                                    color: const Color(0xFFD99B5E),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  _compileStatus,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.72),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            color: const Color(0xFF211E1C),
                            child: Wrap(
                              spacing: 16,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Build Plate Preview (${_previewResult!.filePlates.length} Plates)',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                _chip(
                                  Icons.crop_square,
                                  'Bed: ${bedSize.round()}×${bedSize.round()} mm',
                                ),
                                _chip(
                                  Icons.widgets,
                                  '${_previewResult!.totalObjectInstances} parts (${_previewResult!.uniqueMeshCount} official meshes)',
                                ),
                                _chip(
                                  Icons.palette,
                                  '${_previewResult!.filamentHexes.length} filament slot${_previewResult!.filamentHexes.length == 1 ? "" : "s"}',
                                ),
                                _chip(
                                  Icons.file_present,
                                  activeBytes != null && activeBytes.isNotEmpty
                                      ? '~${(activeBytes.length / 1024).toStringAsFixed(0)} KB .3mf'
                                      : 'Ready to package .3mf',
                                ),
                              ],
                            ),
                          ),
                          if (_isCompiling || _isExporting)
                            Container(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                              color: const Color(0xFF1D1A18),
                              child: _buildProgressStrip(
                                progress: _isExporting
                                    ? _exportProgress
                                    : _compileProgress,
                                label: _isExporting
                                    ? _exportStatus
                                    : _compileStatus,
                              ),
                            ),
                          const Divider(height: 1),
                          Expanded(
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 160),
                              opacity: _isCompiling ? 0.45 : 1.0,
                              child: GridView.builder(
                                padding: const EdgeInsets.all(20),
                                gridDelegate:
                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 300,
                                  mainAxisSpacing: 16,
                                  crossAxisSpacing: 16,
                                  childAspectRatio: 0.80,
                                ),
                                itemCount: _previewResult!.filePlates.length,
                                itemBuilder: (context, idx) {
                                  final plate = _previewResult!.filePlates[idx];
                                  return _BuildPlateCard(
                                    plate: plate,
                                    meshes: _previewResult!.meshes,
                                    bedSizeMm: bedSize,
                                    edgeMarginMm: _edgeMarginMm,
                                    onTap: () => _showPlateInspector(
                                      context,
                                      plate,
                                      _previewResult!.meshes,
                                      bedSize,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 420, child: leftConfigPane),
          const VerticalDivider(width: 1),
          Expanded(child: rightGalleryPane),
        ],
      );
    }

    return SingleChildScrollView(
      child: Column(
        children: [
          leftConfigPane,
          const Divider(height: 1),
          SizedBox(height: 600, child: rightGalleryPane),
        ],
      ),
    );
  }

  Widget _buildProgressStrip({
    required double progress,
    required String label,
  }) {
    final pct = (progress * 100).round().clamp(0, 100);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.white.withValues(alpha: 0.78),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$pct%',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Color(0xFFD99B5E),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress.clamp(0.02, 1.0),
            minHeight: 6,
            backgroundColor: const Color(0xFF332D29),
            color: const Color(0xFFD99B5E),
          ),
        ),
      ],
    );
  }

  Widget _chip(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: const Color(0xFFD99B5E)),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    );
  }

  void _showPlateInspector(
    BuildContext context,
    BuildPlatePlan plate,
    Map<String, Mesh3D> meshes,
    double bedSizeMm,
  ) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1F1C1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 700),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF3A2D23),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        'Plate ${plate.plateId}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFD99B5E),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        plate.name,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: CustomPaint(
                        painter: PlateMiniMapPainter(
                          plate: plate,
                          meshes: meshes,
                          bedSizeMm: bedSizeMm,
                          edgeMarginMm: _edgeMarginMm,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Filament: ${plate.filamentName} • ${plate.items.length} parts • '
                  'Layer ${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} walls (${plate.settings.wallLoops}) • '
                  '${plate.settings.infillDensity} ${plate.settings.infillPattern} infill',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BuildPlateCard extends StatelessWidget {
  final BuildPlatePlan plate;
  final Map<String, Mesh3D> meshes;
  final double bedSizeMm;
  final double edgeMarginMm;
  final VoidCallback onTap;

  const _BuildPlateCard({
    required this.plate,
    required this.meshes,
    required this.bedSizeMm,
    required this.edgeMarginMm,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF211E1C),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF332D29)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3A2D23),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'P${plate.plateId}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      plate.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: CustomPaint(
                    painter: PlateMiniMapPainter(
                      plate: plate,
                      meshes: meshes,
                      bedSizeMm: bedSizeMm,
                      edgeMarginMm: edgeMarginMm,
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: plate.filamentColor,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white38),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          plate.filamentName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      Text(
                        '${plate.items.length} pcs',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} • ${plate.settings.infillDensity} ${plate.settings.infillPattern}',
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
