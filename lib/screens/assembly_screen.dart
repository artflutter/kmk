import 'package:flutter/material.dart';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../engine/assembly_blowout_builder.dart';
import '../engine/panel_calculator.dart';
import '../engine/plate_packer.dart';
import '../engine/threemf_exporter.dart';
import '../state/kumiko_controller.dart';
import '../widgets/assembly_blowout_view.dart';
import '../widgets/kumiko_panel_canvas.dart';
import '../widgets/kumiko_pattern_thumbnail.dart';
import '../widgets/plate_minimap_painter.dart';

class AssemblyScreen extends StatefulWidget {
  final KumikoController controller;
  const AssemblyScreen({super.key, required this.controller});

  @override
  State<AssemblyScreen> createState() => _AssemblyScreenState();
}

class _AssemblyScreenState extends State<AssemblyScreen> {
  ThreeMfExportOptions get _defaultOptions => ThreeMfExportOptions(
      integrateBackgroundTriangles: widget.controller.config.integrateBackgroundTriangles,
      staggerBorderJoints: widget.controller.config.staggerBorderJoints,
      backgroundIntegrationMode: widget.controller.config.backgroundIntegrationMode);

  bool get _integratedBackgrounds => widget.controller.config.integrateBackgroundTriangles;

  int get _integratedBackgroundCount => widget.controller.calc.bgColorCounts.values
      .where((g) => widget.controller.config.integratesBackgroundColor(g.color))
      .fold(0, (n, g) => n + g.fullCount + g.halfCount);

  bool get _allBackgroundsIntegrated =>
      _integratedBackgroundCount == widget.controller.config.totalCellCount;

  String? _filterPatternId;
  String? _filterColorHex;

  bool _isCompiling = false;
  double _compileProgress = 0.0;
  String _compileStatus = 'Loading packed plate layout...';
  String? _planFingerprint;
  int _compileGen = 0;
  ThreeMfExportResult? _exportResult;
  AssemblyBlowoutPlan? _blowoutPlan;
  BlowoutPiece? _selectedPiece;
  int? _lastAssemblyStep;
  Object? _compileError;
  final TransformationController _schemaZoomCtrl = TransformationController();

  static const _stepTitles = [
    '1. Print Checklist & Sorting',
    '2. Lay Out & Join Subpanel Rows',
    '3. Attach Outer Borders & Glue Joints',
    '4. Snap In Front Joint Seams',
    '5. Seat Background Triangles',
    '6. Install Pattern Inserts (Interactive Map)',
    '7. Flip Panel, Wall Hangers & LEDs',
    '8. Mount Wall Cleats & Hang Panel',
  ];

  @override
  void initState() {
    super.initState();
    _lastAssemblyStep = widget.controller.project.assemblyStepIndex;
    widget.controller.addListener(_onControllerChanged);
    _syncPlan(notify: false);
  }

  @override
  void didUpdateWidget(covariant AssemblyScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _compileGen++;
      _planFingerprint = null;
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _syncPlan(notify: false);
  }

  @override
  void dispose() {
    _compileGen++;
    widget.controller.removeListener(_onControllerChanged);
    _schemaZoomCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final curStep = widget.controller.project.assemblyStepIndex;
    if (_lastAssemblyStep != curStep) {
      _lastAssemblyStep = curStep;
      if (_selectedPiece != null) {
        setState(() => _selectedPiece = null);
      }
    }
    _syncPlan(notify: true);
  }

  void _syncPlan({required bool notify}) {
    final ctrl = widget.controller;
    final supported = ctrl.calc.makerWorldPlan.isSupportedByProfile;
    if (!supported) {
      _compileGen++;
      void clear() {
        _isCompiling = false;
        _exportResult = null;
        _blowoutPlan = null;
        _selectedPiece = null;
        _planFingerprint = null;
        _compileError = null;
      }

      if (notify && mounted) {
        setState(clear);
      } else {
        clear();
      }
      return;
    }

    final fp = ctrl.compilationFingerprint(_defaultOptions);
    if (_planFingerprint == fp && (_blowoutPlan != null || _isCompiling)) {
      return;
    }

    _startPlanCompile(fp, notify: notify);
  }

  Future<void> _startPlanCompile(String fp, {required bool notify}) async {
    final gen = ++_compileGen;
    _planFingerprint = fp;
    final ctrl = widget.controller;
    final project = ctrl.project;
    final grid = ctrl.grid;
    final calc = ctrl.calc;
    void markStart() {
      _isCompiling = true;
      _exportResult = null;
      _blowoutPlan = null;
      _selectedPiece = null;
      _compileProgress = 0.03;
      _compileStatus = 'Building color-coded assembly schema...';
      _compileError = null;
    }

    if (notify && mounted) {
      setState(markStart);
    } else {
      markStart();
    }

    try {
      final res = await ctrl.compileOfficialThreeMf(
        options: _defaultOptions,
        encodeZip: false,
        isCancelled: () => !mounted || _compileGen != gen,
        onProgress: (p, msg) {
          if (!mounted || _compileGen != gen) return;
          final clamped = p.clamp(0.0, 1.0);
          if ((clamped - _compileProgress).abs() >= 0.02 ||
              msg != _compileStatus ||
              clamped >= 1.0) {
            setState(() {
              _compileProgress = clamped;
              _compileStatus = msg;
            });
          }
        },
      );
      if (!mounted || _compileGen != gen) return;
      setState(() {
        _exportResult = res;
        _compileStatus = 'Positioning assembly parts and matching joint seams...';
      });
      final built = await AssemblyBlowoutBuilder.buildAsync(
        project: project,
        grid: grid,
        calc: calc,
        exportResult: res,
        isCancelled: () => !mounted || _compileGen != gen,
      );
      if (!mounted || _compileGen != gen) return;
      setState(() {
        _exportResult = res;
        _blowoutPlan = built;
        _selectedPiece = null;
        _isCompiling = false;
        _compileProgress = 1.0;
        _compileError = null;
      });
    } on PackCancelledException {
      // Superseded by newer configuration.
    } catch (e) {
      if (!mounted || _compileGen != gen) return;
      setState(() {
        _compileError = e;
        _isCompiling = false;
      });
    }
  }

  void _showPlatePreviewDialog({
    required BuildPlatePlan plate,
    required String title,
    String? subtitle,
    Set<int>? highlightItemIndices,
    int? highlightItemIndex,
    int? highlightComponentIndex,
  }) {
    final res = _exportResult;
    if (res == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1F1C1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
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
                        'Plate P${plate.plateId}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFFFD166),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (subtitle != null)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white60,
                              ),
                            ),
                        ],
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
                          meshes: res.meshes,
                          bedSizeMm: res.bedSizeMm,
                          highlightItemIndex: highlightItemIndex,
                          highlightComponentIndex: highlightComponentIndex,
                          highlightItemIndices: highlightItemIndices,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${plate.filamentName} • ${plate.items.length} parts • '
                  'Layer ${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} walls',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final cfg = ctrl.config;
    final calc = ctrl.calc;
    final step =
        ctrl.project.assemblyStepIndex.clamp(0, _stepTitles.length - 1);
    final wide = MediaQuery.of(context).size.width >= 960;

    final stepListPane = Container(
      color: const Color(0xFF1D1A18),
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _stepTitles.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
        itemBuilder: (context, idx) {
          final active = idx == step;
          final passed = idx < step;
          return InkWell(
            onTap: () => ctrl.setAssemblyStep(idx),
            borderRadius: BorderRadius.circular(10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFF3A2D23)
                    : const Color(0xFF24201E),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? const Color(0xFFD99B5E) : Colors.white10,
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: active
                        ? const Color(0xFFD99B5E)
                        : passed
                            ? const Color(0xFF4CAF50)
                            : Colors.white12,
                    child: passed
                        ? const Icon(Icons.check, size: 14, color: Colors.black)
                        : Text(
                            '${idx + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: active ? Colors.black : Colors.white70,
                            ),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _stepTitles[idx].substring(3),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    final mainContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Step Header + Prev/Next Navigation
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          color: const Color(0xFF211E1C),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'STEP ${step + 1} OF ${_stepTitles.length}',
                      style: const TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _stepTitles[step].substring(3),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: step > 0 ? () => ctrl.setAssemblyStep(step - 1) : null,
                icon: const Icon(Icons.arrow_back, size: 16),
                label: const Text('Back'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: step < _stepTitles.length - 1
                    ? () => ctrl.setAssemblyStep(step + 1)
                    : null,
                icon: const Icon(Icons.arrow_forward, size: 16),
                label: Text(
                  step == _stepTitles.length - 1 ? 'Complete!' : 'Next Step',
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: _buildStepBody(step, ctrl, calc, cfg),
          ),
        ),
      ],
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 280, child: stepListPane),
          const VerticalDivider(width: 1),
          Expanded(child: mainContent),
        ],
      );
    }

    return Column(
      children: [
        SizedBox(
          height: 54,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: _stepTitles.length,
            itemBuilder: (_, idx) => Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('Step ${idx + 1}'),
                selected: idx == step,
                onSelected: (_) => ctrl.setAssemblyStep(idx),
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: mainContent),
      ],
    );
  }

  Widget _buildBlowoutOrFallback({
    required KumikoController ctrl,
    required PanelCalculationResult calc,
    required AssemblyLayerFilter initialLayer,
    bool showGluePoints = false,
    bool focusRearParts = false,
    required Widget fallbackCanvas,
  }) {
    if (_blowoutPlan != null) {
      return AssemblyBlowoutView(
        plan: _blowoutPlan!,
        calc: calc,
        initialLayer: initialLayer,
        stepKey: ctrl.project.assemblyStepIndex,
        showGluePoints: showGluePoints,
        focusRearParts: focusRearParts,
        completedPlates: ctrl.project.completedPlates,
        onTogglePlateCompleted: ctrl.togglePlateCompleted,
        selectedPiece: _selectedPiece,
        onPieceSelected: (piece) {
          if (_selectedPiece?.id != piece?.id) {
            setState(() => _selectedPiece = piece);
          }
        },
        transformationController: _schemaZoomCtrl,
      );
    }
    if (_isCompiling) {
      return _buildCompilingCard();
    }
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141211),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF332D29)),
      ),
      padding: const EdgeInsets.all(14),
      child: fallbackCanvas,
    );
  }

  Widget _buildCompilingCard() {
    final positioning = _exportResult != null && _blowoutPlan == null;
    final pct = (_compileProgress * 100).round().clamp(0, 100);
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141211),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF332D29)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.layers,
                      size: 18,
                      color: Color(0xFFD99B5E),
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Preparing Assembly Schema',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    Text(
                      positioning ? 'Finishing' : '$pct%',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: LinearProgressIndicator(
                    value: positioning ? null : _compileProgress.clamp(0.03, 1.0),
                    minHeight: 7,
                    backgroundColor: const Color(0xFF332D29),
                    color: const Color(0xFFD99B5E),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _compileStatus,
                  style: const TextStyle(fontSize: 12, color: Colors.white60),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _selectedPiecePanel(KumikoController ctrl) {
    final plan = _blowoutPlan;
    final piece = _selectedPiece;
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: (plan == null || piece == null)
            ? const SizedBox.shrink(key: ValueKey('no_piece'))
            : Padding(
                key: const ValueKey('inspector_card'),
                padding: const EdgeInsets.only(bottom: 12),
                child: BlowoutPieceInspectorCard(
                  plan: plan,
                  piece: piece,
                  completedPlates: ctrl.project.completedPlates,
                  onTogglePlateCompleted: ctrl.togglePlateCompleted,
                  onClose: () => setState(() => _selectedPiece = null),
                ),
              ),
      ),
    );
  }

  Widget _buildStepBody(
    int step,
    KumikoController ctrl,
    PanelCalculationResult calc,
    dynamic cfg,
  ) {
    switch (step) {
      case 0:
        return _step1PrintChecklist(ctrl, calc);

      case 1:
        return _visualSplit(
          rawCanvas: true,
          canvas: _buildBlowoutOrFallback(
            ctrl: ctrl,
            calc: calc,
            initialLayer: AssemblyLayerFilter.inner,
            fallbackCanvas: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: calc,
              cells: const {},
              showSubpanelOverlay: true,
              interactive: false,
            ),
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _selectedPiecePanel(ctrl),
                _instructionCard(
                  'Inner Layer — Arrange ${calc.subpanels.length} Subpanels (${calc.nCols} cols × ${calc.nRows} rows)',
                  [
                    'Click any colored subpanel on the assembly schema (pinch to zoom) to view its exact packed Plate (P#) preview here in the right panel.',
                    'CRITICAL ORIENTATION: Large dovetails on TL & TR subpanels MUST point UP ↑. Large dovetails on BL & BR subpanels MUST point DOWN ↓.',
                    'Snap each horizontal row together first (left to right) before joining rows vertically.',
                    'Your bottom-right (BR) subpanel is ${calc.lastColWidth} wide × ${calc.lastRowHeight} tall.',
                  ],
                ),
                const SizedBox(height: 12),
                _layerPlateSummaryCard(AssemblyLayerFilter.inner),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in SubpanelType.values)
                      Chip(
                        avatar: CircleAvatar(backgroundColor: t.previewColor),
                        label: Text(
                          '${t.code}: ${t.dovetailHint}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );

      case 2:
        return _visualSplit(
          rawCanvas: true,
          canvas: _buildBlowoutOrFallback(
            ctrl: ctrl,
            calc: calc,
            initialLayer: AssemblyLayerFilter.outerFrame,
            showGluePoints: true,
            fallbackCanvas: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: calc,
              cells: const {},
              showSubpanelOverlay: true,
              showGluePoints: true,
              interactive: false,
            ),
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _selectedPiecePanel(ctrl),
                _instructionCard(
                  'Outer Frame Layer — Borders, Corner Frames & Glue Joints',
                  [
                    'Each corner frame, L-border, and straight rail is highlighted in its own color around the panel perimeter. Pinch to zoom and click any piece to inspect its packed plate (P#) in the right panel.',
                    'Fit the 4 Corner Frames (TL, TR, BL, BR) and straight horizontal/vertical Frame Rails first, then slide the outer Border trim bars over them.',
                    if (ctrl.config.staggerBorderJoints)
                      'Use the staggered border pieces in the order shown. Each border spans the underlying frame joins; do not line up a border end with a frame joint. Older stock corner borders may need reprinting from the updated export.'
                    else
                      'This project uses the original stock border layout. Enable Stagger border joints in 3MF Export to generate borders that bridge the frame joins.',
                    'Apply a small drop of super glue at each RED dot shown between vertical subpanel rows (place scrap cardboard underneath first).',
                    if (calc.hasUnsupportedBrCorner)
                      'UNSUPPORTED BR CORNER: Because your BR subpanel is 1 unit wide/tall, add a drop of super glue to secure the BR corner!',
                    if (calc.needsSuperGlueForSize)
                      'LARGE PANEL (>3 ft wide): Support the middle with cardboard or a wooden board when lifting.',
                  ],
                ),
                const SizedBox(height: 12),
                _layerPlateSummaryCard(AssemblyLayerFilter.outerFrame),
              ],
            ),
          ),
        );

      case 3:
        return _visualSplit(
          rawCanvas: true,
          canvas: _buildBlowoutOrFallback(
            ctrl: ctrl,
            calc: calc,
            initialLayer: AssemblyLayerFilter.seamCovers,
            fallbackCanvas: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: calc,
              cells: const {},
              showSubpanelOverlay: true,
              interactive: false,
            ),
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _selectedPiecePanel(ctrl),
                _instructionCard(
                  'Seam Covers Layer — Snap In Front Joint Seams',
                  [
                    'Each vertical zigzag seam, horizontal seam, and edge seam is color-coded directly on its joint line. Pinch to zoom and click any seam to inspect its printed plate (P#) in the right panel.',
                    'Press each 6mm seam cover strip into the front joint grooves between subpanels to hide every seam seamlessly.',
                    'Top-row and bottom-row seams are mirror images — if a seam does not drop in cleanly, flip it to the opposite edge.',
                    'Optional: add a tiny dab of super glue under each seam once satisfied with the fit.',
                  ],
                ),
                const SizedBox(height: 12),
                _layerPlateSummaryCard(AssemblyLayerFilter.seamCovers),
              ],
            ),
          ),
        );

      case 4:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: const {},
            backlightPreview: ctrl.backlightPreview,
            interactive: false,
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _instructionCard(
                  _allBackgroundsIntegrated
                      ? 'Backgrounds Are Integrated Into the Combs'
                      : (_integratedBackgrounds
                          ? 'Seat Remaining Backgrounds ($_integratedBackgroundCount already integrated)'
                          : 'Seat Background Triangles (${ctrl.config.fullTriangleCount} Full + ${ctrl.config.halfTriangleCount} Half)'),
                  [
                    if (_allBackgroundsIntegrated)
                      'Full and half backgrounds were printed as part of the combs in their painted colours. No loose backgrounds to install; continue to the decorative inserts.'
                    else if (_integratedBackgrounds)
                      'Backgrounds matching the frame colour are already fused into the combs. Install the remaining coloured backgrounds from the plates below.'
                    else
                      'Drop one thin 0.1mm-layer background triangle into the back of every cell in your frame.',
                    if (!_allBackgroundsIntegrated) ...[
                      'Push all 3 corners cleanly down to the bottom ledge of each triangle so none sit crooked or creased.',
                      'Click any Plate P# badge below to preview the exact packed build plate for that color.',
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                for (final e in calc.bgColorCounts.entries)
                  if (!ctrl.config.integratesBackgroundColor(e.value.color))
                    _bgColorPlateTile(e.key, e.value),
              ],
            ),
          ),
        );

      case 5:
        return _step6InteractiveInsertMap(ctrl, calc);

      case 6:
        return _visualSplit(
          rawCanvas: true,
          canvas: _buildBlowoutOrFallback(
            ctrl: ctrl,
            calc: calc,
            initialLayer: AssemblyLayerFilter.rearMount,
            focusRearParts: true,
            fallbackCanvas: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: calc,
              cells: ctrl.project.cells,
              backlightPreview: true,
              interactive: false,
            ),
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _selectedPiecePanel(ctrl),
                _instructionCard(
                  'Flip Panel, Rear Wall Hangers, Border Standoffs & LEDs',
                  [
                    'Carefully flip the completed panel face-down onto a soft surface (support the center with cardboard/wood for wide panels).',
                    'Click any colored rear wall hanger or 3mm border standoff rail on the rear assembly schema to inspect its exact packed plate (P#) in the right panel.',
                    'Attach the TL Wall Hanger at the top-left rear corner and the ${calc.wallHangerVariant} TR Wall Hanger at the top-right rear corner (auto-selected for width W=${ctrl.config.widthTriangles}).',
                    'Snap in the remaining 3mm Border Background standoff rails around the back perimeter.',
                    'Optional LED Backlighting: route an LED strip inside the Border Background channel starting from the bottom center. Total perimeter: ${ctrl.config.perimeterMeters.toStringAsFixed(2)} m${calc.needsLongLedStrip ? " (>5m: daisy-chain two strips!)" : " (fits a single 5m LED strip!)"}.',
                  ],
                ),
                const SizedBox(height: 12),
                _layerPlateSummaryCard(AssemblyLayerFilter.rearMount),
              ],
            ),
          ),
        );

      case 7:
      default:
        final wMm = ctrl.config.totalWidthMm;
        final hMm = ctrl.config.totalHeightMm;
        return _visualSplit(
          rawCanvas: true,
          canvas: _buildBlowoutOrFallback(
            ctrl: ctrl,
            calc: calc,
            initialLayer: AssemblyLayerFilter.rearMount,
            focusRearParts: true,
            fallbackCanvas: KumikoPanelCanvas(
              grid: ctrl.grid,
              calc: calc,
              cells: ctrl.project.cells,
              backlightPreview: ctrl.backlightPreview,
              interactive: false,
            ),
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _selectedPiecePanel(ctrl),
                _instructionCard(
                  'Mount Wall Cleats & Hang Your Kumiko Art',
                  [
                    'Exact Outer Frame Dimensions:\n'
                        '  • Width: ${wMm.toStringAsFixed(1)} mm (${(wMm / 10).toStringAsFixed(1)} cm / ${(wMm / 25.4).toStringAsFixed(2)}")\n'
                        '  • Height: ${hMm.toStringAsFixed(1)} mm (${(hMm / 10).toStringAsFixed(1)} cm / ${(hMm / 25.4).toStringAsFixed(2)}")\n'
                        '  • Total Depth: ${ctrl.config.totalDepthMm.toStringAsFixed(0)} mm',
                    'Click the color-coded TL & TR Wall Cleats and 0.4mm Drill Templates at the top of the assembly schema to inspect them in the right panel.',
                    'Use a spirit level to mark the top-left and top-right corners on your wall, then hold the marking templates against those marks to mark screw centers.',
                    'Drill, insert drywall anchors, and screw both wall cleats firmly into the wall.',
                    'Lift the panel evenly and engage ALL rungs of both French cleats (never hang only by the top rung!).',
                  ],
                ),
              ],
            ),
          ),
        );
    }
  }

  Widget _layerPlateSummaryCard(AssemblyLayerFilter filter) {
    final plan = _blowoutPlan;
    if (plan == null) return const SizedBox.shrink();
    final layerPieces = plan.piecesForLayer(filter);
    if (layerPieces.isEmpty) return const SizedBox.shrink();

    final accentColor = switch (filter) {
      AssemblyLayerFilter.inner => AssemblyLayer.inner.accentColor,
      AssemblyLayerFilter.outerFrame => AssemblyLayer.outerFrame.accentColor,
      AssemblyLayerFilter.seamCovers => AssemblyLayer.seamCovers.accentColor,
      AssemblyLayerFilter.rearMount => const Color(0xFFF472B6),
      AssemblyLayerFilter.all => const Color(0xFFD99B5E),
    };

    final countByPlate = <int, int>{};
    for (final p in layerPieces) {
      countByPlate[p.plateId] = (countByPlate[p.plateId] ?? 0) + 1;
    }
    final sortedIds = countByPlate.keys.toList()..sort();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF211E1C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accentColor.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${filter.label} Plates (${layerPieces.length} pieces)',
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
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final pid in sortedIds)
                InkWell(
                  onTap: () {
                    final plate = plan.plateById[pid];
                    if (plate == null) return;
                    final hiIndices = {
                      for (final p in layerPieces)
                        if (p.plateId == pid) p.itemIndex,
                    };
                    _showPlatePreviewDialog(
                      plate: plate,
                      title: '${filter.label} pieces on Plate P$pid',
                      subtitle: plate.name,
                      highlightItemIndices: hiIndices,
                    );
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3A2D23),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: const Color(0xFFD99B5E).withValues(alpha: 0.65),
                      ),
                    ),
                    child: Text(
                      'P$pid (${countByPlate[pid]} pcs)',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFFFD166),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          const Divider(height: 1),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in layerPieces)
                InkWell(
                  onTap: () => setState(() {
                    _selectedPiece = _selectedPiece?.id == p.id ? null : p;
                  }),
                  borderRadius: BorderRadius.circular(6),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _selectedPiece?.id == p.id
                          ? p.highlightColor.withValues(alpha: 0.34)
                          : p.highlightColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _selectedPiece?.id == p.id
                            ? const Color(0xFFFFD166)
                            : p.highlightColor.withValues(alpha: 0.55),
                        width: _selectedPiece?.id == p.id ? 1.5 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: p.highlightColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '${p.shortLabel} · P${p.plateId}',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bgColorPlateTile(
    String colorHex,
    ({
      Color color,
      int fullCount,
      int halfCount,
      int leftHalfCount,
      int rightHalfCount,
    }) info,
  ) {
    final locs = _blowoutPlan?.bgLocationsByColorHex[colorHex] ?? const [];
    return Card(
      color: const Color(0xFF231F1D),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(radius: 10, backgroundColor: info.color),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    nearestFilamentName(info.color),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
                Text(
                  '${info.fullCount} Full • ${info.halfCount} Half',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
            if (locs.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final loc in locs)
                    InkWell(
                      onTap: () {
                        final plate = _blowoutPlan?.plateById[loc.plateId];
                        if (plate != null) {
                          _showPlatePreviewDialog(
                            plate: plate,
                            title:
                                'BG Triangles — ${nearestFilamentName(info.color)}',
                            subtitle: plate.name,
                            highlightItemIndices: loc.itemIndices,
                          );
                        }
                      },
                      borderRadius: BorderRadius.circular(5),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF3A2D23),
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color:
                                const Color(0xFFD99B5E).withValues(alpha: 0.7),
                          ),
                        ),
                        child: Text(
                          'Take from P${loc.plateId} (${loc.count} pcs)',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFFFD166),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _step1PrintChecklist(
    KumikoController ctrl,
    PanelCalculationResult calc,
  ) {
    final completed = ctrl.project.completedPlates;
    final res = _exportResult;

    // When the compiled packed plate plan is ready, show the REAL packed
    // Bambu Studio plates P1..PN with live mini-plate thumbnails!
    if (res != null) {
      // One checklist row per .3mf plate; "Nx" plates are printed N times.
      final plates = res.filePlates;
      final doneCount = plates
          .where((p) => completed.contains('packed_plate_${p.plateId}'))
          .length;

      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Check off each packed Bambu Studio plate (P1–P${plates.length}) as it finishes printing. Every piece in the Assembly Schema links directly to these exact plate numbers!',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.white.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Chip(
                    label: Text(
                      '$doneCount / ${plates.length} Plates Printed',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverList.builder(
            itemCount: plates.length,
            itemBuilder: (context, index) {
              final plate = plates[index];
              return Card(
                color: const Color(0xFF231F1D),
                margin: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  onTap: () => _showPlatePreviewDialog(
                    plate: plate,
                    title: 'Plate P${plate.plateId}',
                    subtitle: plate.name,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 58,
                          height: 58,
                          child: CustomPaint(
                            painter: PlateMiniMapPainter(
                              plate: plate,
                              meshes: res.meshes,
                              bedSizeMm: res.bedSizeMm,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF3A2D23),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            'P${plate.plateId}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFFFFD166),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                plate.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${plate.filamentName} • ${plate.items.length} pcs • '
                                '${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} • '
                                '${plate.settings.infillDensity} ${plate.settings.infillPattern}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white.withValues(alpha: 0.6),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Checkbox(
                          value: completed.contains(
                            'packed_plate_${plate.plateId}',
                          ),
                          onChanged: (_) => ctrl.togglePlateCompleted(
                            'packed_plate_${plate.plateId}',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text(
                  'Official MakerWorld 21-Plate Source Breakdown',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                children: [
                  for (final p in calc.framePlates)
                    ListTile(
                      dense: true,
                      title: Text(
                        '${p.title}  —  ${p.formulaText}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      subtitle: Text(
                        p.printProfileNote,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    if (_isCompiling) {
      return _buildCompilingCard();
    }

    // Fallback when panel is below official modular frame minimum size
    final totalItems =
        calc.framePlates.length +
        calc.bgColorCounts.values.where((g) => !ctrl.config.integratesBackgroundColor(g.color)).length +
        calc.insertGroups.length;
    final doneCount = completed.length;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_compileError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Note: $_compileError',
                style: const TextStyle(color: Color(0xFFFFCDD2), fontSize: 12),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Track every plate as it finishes printing on your Smooth PEI plate. Keep components from each plate grouped together on your workbench!',
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Chip(
                label: Text(
                  '$doneCount / $totalItems Printed',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          for (final p in calc.framePlates)
            Card(
              color: const Color(0xFF231F1D),
              child: CheckboxListTile(
                value: completed.contains(p.plateId),
                onChanged: (_) => ctrl.togglePlateCompleted(p.plateId),
                title: Text(
                  '${p.title}  —  ${p.formulaText}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  '${p.selectionNote.isNotEmpty ? "${p.selectionNote}\n" : ""}${p.printProfileNote}',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _step6InteractiveInsertMap(
    KumikoController ctrl,
    PanelCalculationResult calc,
  ) {
    return _visualSplit(
      canvas: KumikoPanelCanvas(
        grid: ctrl.grid,
        calc: calc,
        cells: ctrl.project.cells,
        highlightPatternId: _filterPatternId,
        highlightColorHex: _filterColorHex,
        interactive: false,
      ),
      instructions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Tap any insert group below to spotlight its exact locations, or click a P# badge to preview its plate!',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              if (_filterPatternId != null || _filterColorHex != null)
                TextButton(
                  onPressed: () => setState(() {
                    _filterPatternId = null;
                    _filterColorHex = null;
                  }),
                  child: const Text('Show All'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (calc.insertGroups.isEmpty)
            const Text(
              'No pattern inserts designed yet — go back to Step 2 (Design) to add patterns!',
              style: TextStyle(color: Colors.white54),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: calc.insertGroups.length,
                itemBuilder: (context, i) {
                  final grp = calc.insertGroups[i];
                  final selected = _filterPatternId == grp.patternId &&
                      _filterColorHex == grp.colorHex;
                  final pat = kKumikoPatternById[grp.patternId];
                  final locs = _blowoutPlan?.insertLocationsByGroupKey[
                          '${grp.patternId}|${grp.colorHex}'] ??
                      const [];

                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      color: selected
                          ? const Color(0xFF3E3024)
                          : const Color(0xFF231F1D),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFFFFD166)
                            : Colors.white10,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                        ListTile(
                          onTap: () {
                            setState(() {
                              if (selected) {
                                _filterPatternId = null;
                                _filterColorHex = null;
                              } else {
                                _filterPatternId = grp.patternId;
                                _filterColorHex = grp.colorHex;
                              }
                            });
                          },
                          leading: pat != null
                              ? KumikoPatternThumbnail(
                                  pattern: pat,
                                  insertColor: grp.color,
                                  size: 40,
                                )
                              : CircleAvatar(backgroundColor: grp.color),
                          title: Text(
                            '${grp.makerWorldLabel} ${grp.patternName}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          subtitle: Text(
                            '${nearestFilamentName(grp.color)} • ${grp.fullCount} Full'
                            '${grp.leftHalfCount > 0 ? ", ${grp.leftHalfCount} Left-Half" : ""}'
                            '${grp.rightHalfCount > 0 ? ", ${grp.rightHalfCount} Right-Half" : ""}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white60,
                            ),
                          ),
                          trailing: Icon(
                            selected ? Icons.visibility : Icons.touch_app,
                            size: 18,
                            color: selected
                                ? const Color(0xFFFFD166)
                                : Colors.white54,
                          ),
                        ),
                        if (locs.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final loc in locs)
                                  InkWell(
                                    onTap: () {
                                      final plate =
                                          _blowoutPlan?.plateById[loc.plateId];
                                      if (plate != null) {
                                        _showPlatePreviewDialog(
                                          plate: plate,
                                          title:
                                              '${grp.makerWorldLabel} ${grp.patternName} on Plate P${loc.plateId}',
                                          subtitle: plate.name,
                                          highlightItemIndices: loc.itemIndices,
                                        );
                                      }
                                    },
                                    borderRadius: BorderRadius.circular(5),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF3A2D23),
                                        borderRadius: BorderRadius.circular(5),
                                        border: Border.all(
                                          color: const Color(0xFFD99B5E)
                                              .withValues(alpha: 0.7),
                                        ),
                                      ),
                                      child: Text(
                                        'Take from P${loc.plateId} (${loc.count} pcs)',
                                        style: const TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFFFFD166),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _visualSplit({
    required Widget canvas,
    required Widget instructions,
    bool rawCanvas = false,
  }) {
    final wide = MediaQuery.of(context).size.width >= 900;
    final framedCanvas = rawCanvas
        ? canvas
        : Container(
            decoration: BoxDecoration(
              color: const Color(0xFF141211),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF332D29)),
            ),
            padding: const EdgeInsets.all(14),
            child: canvas,
          );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 3, child: framedCanvas),
          const SizedBox(width: 20),
          Expanded(flex: 2, child: instructions),
        ],
      );
    }

    return Column(
      children: [
        Expanded(flex: 3, child: framedCanvas),
        const SizedBox(height: 14),
        Expanded(flex: 2, child: instructions),
      ],
    );
  }

  Widget _instructionCard(String heading, List<String> bullets) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF211E1C),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF332D29)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            heading,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          for (final b in bullets)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Icon(
                      Icons.circle,
                      size: 7,
                      color: Color(0xFFD99B5E),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      b,
                      style: const TextStyle(fontSize: 13, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
