import 'package:flutter/material.dart';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../state/kumiko_controller.dart';
import '../widgets/custom_color_button.dart';
import '../widgets/kumiko_panel_canvas.dart';
import '../widgets/kumiko_pattern_thumbnail.dart';

class DesignerScreen extends StatefulWidget {
  final KumikoController controller;
  const DesignerScreen({super.key, required this.controller});

  @override
  State<DesignerScreen> createState() => _DesignerScreenState();
}

class _DesignerScreenState extends State<DesignerScreen> {
  String _searchQuery = '';
  String _selectedCategory = 'All';
  bool _showAllSwatches = false;
  final TransformationController _zoomCtrl = TransformationController();

  static const _categories = [
    'All',
    'Favorites',
    'Asa-no-ha',
    'Kikkō',
    'Floral',
    'Curved',
    'Rindō',
    'Traditional',
  ];

  @override
  void dispose() {
    _zoomCtrl.dispose();
    super.dispose();
  }

  List<KumikoPatternDef> _filteredPatterns() {
    final ctrl = widget.controller;
    final q = _searchQuery.trim().toLowerCase();
    return kKumikoPatterns.where((p) {
      if (_selectedCategory == 'Favorites') {
        if (p.id != 'empty' && !ctrl.favoritePatterns.contains(p.id)) {
          return false;
        }
      } else if (_selectedCategory != 'All') {
        if (p.id != 'empty' && p.category != _selectedCategory) return false;
      }
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) ||
          p.makerWorldLabel.toLowerCase().contains(q) ||
          p.id.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final wide = MediaQuery.of(context).size.width >= 1024;
    final patterns = _filteredPatterns();

    final patternLibraryPane = Container(
      color: const Color(0xFF1D1A18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '3D-Printable Patterns',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '#1–#40',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Search pattern or #...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF282421),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  style: const TextStyle(fontSize: 13),
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final cat in _categories)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(cat, style: const TextStyle(fontSize: 11)),
                            selected: _selectedCategory == cat,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                setState(() => _selectedCategory = cat),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(10),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.92,
              ),
              itemCount: patterns.length,
              itemBuilder: (context, index) {
                final pat = patterns[index];
                final isActive = ctrl.activePatternId == pat.id;
                return InkWell(
                  onTap: () => ctrl.setActivePattern(pat.id),
                  onLongPress: () => ctrl.toggleFavoritePattern(pat.id),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: isActive
                          ? const Color(0xFF3A2D23)
                          : const Color(0xFF26221F),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isActive
                            ? const Color(0xFFD99B5E)
                            : Colors.white10,
                        width: isActive ? 2 : 1,
                      ),
                    ),
                    child: Stack(
                      children: [
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Center(
                                child: KumikoPatternThumbnail(
                                  pattern: pat,
                                  insertColor: ctrl.activeColor,
                                  frameColor: ctrl.config.frameColor,
                                  bgColor: ctrl.config.defaultBgColor,
                                  size: 68,
                                  rotationSteps: ctrl.activeRotation,
                                  mirrored: ctrl.activeMirrored,
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              pat.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        if (pat.makerWorldLabel.isNotEmpty)
                          Positioned(
                            top: 0,
                            left: 0,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                pat.makerWorldLabel,
                                style: const TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white70,
                                ),
                              ),
                            ),
                          ),
                        if (pat.needsGlueWarning)
                          const Positioned(
                            top: 0,
                            right: 0,
                            child: Tooltip(
                              message:
                                  'Delicate pattern: includes thin retention rim or glue tip',
                              child: Icon(
                                Icons.error_outline,
                                size: 15,
                                color: Color(0xFFFF8A65),
                              ),
                            ),
                          )
                        else if (pat.isCreatorFavorite)
                          const Positioned(
                            top: 0,
                            right: 0,
                            child: Tooltip(
                              message: 'Creator favorite pattern',
                              child: Icon(
                                Icons.star,
                                size: 15,
                                color: Color(0xFF4DB6AC),
                              ),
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

    final colorInspectorPane = Container(
      color: const Color(0xFF1D1A18),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    ctrl.toolMode == DesignerToolMode.bgPaint
                        ? 'Background Triangle Color'
                        : 'Insert Filament Color',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: ctrl.toolMode == DesignerToolMode.bgPaint
                        ? ctrl.activeBgColor
                        : ctrl.activeColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white54),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Text(
              'Bambu PLA Matte Presets',
              style: TextStyle(fontSize: 11, color: Colors.white60),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in kBambuMattePresets)
                  _swatchTile(
                    color: preset.color,
                    tooltip: '${preset.name} (${preset.hex})',
                    selected: (ctrl.toolMode == DesignerToolMode.bgPaint
                            ? ctrl.activeBgColor
                            : ctrl.activeColor) ==
                        preset.color,
                    onTap: () {
                      if (ctrl.toolMode == DesignerToolMode.bgPaint) {
                        ctrl.setActiveBgColor(preset.color);
                      } else {
                        ctrl.setActiveColor(preset.color);
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            InkWell(
              onTap: () => setState(() => _showAllSwatches = !_showAllSwatches),
              child: Row(
                children: [
                  Icon(
                    _showAllSwatches ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  const Expanded(
                    child: Text(
                      'Full Wood Palette (116 colors)',
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
            if (_showAllSwatches) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final sw in kKumikoSwatches)
                    _swatchTile(
                      color: sw,
                      tooltip: colorToHex(sw),
                      size: 20,
                      selected: (ctrl.toolMode == DesignerToolMode.bgPaint
                              ? ctrl.activeBgColor
                              : ctrl.activeColor) ==
                          sw,
                      onTap: () {
                        if (ctrl.toolMode == DesignerToolMode.bgPaint) {
                          ctrl.setActiveBgColor(sw);
                        } else {
                          ctrl.setActiveColor(sw);
                        }
                      },
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            CustomColorButton(
              color: ctrl.toolMode == DesignerToolMode.bgPaint
                  ? ctrl.activeBgColor
                  : ctrl.activeColor,
              label: ctrl.toolMode == DesignerToolMode.bgPaint
                  ? 'background triangle'
                  : 'insert filament',
              onChanged: ctrl.toolMode == DesignerToolMode.bgPaint
                  ? ctrl.setActiveBgColor
                  : ctrl.setActiveColor,
            ),
            const Divider(height: 24),
            Text(
              'Design Summary (${ctrl.calc.totalDesignedInserts}/${ctrl.config.totalCellCount})',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: ctrl.calc.designCompletionRatio,
              minHeight: 6,
              borderRadius: BorderRadius.circular(4),
            ),
            const SizedBox(height: 10),
            if (ctrl.calc.insertGroups.isEmpty)
              const Text(
                'Click or drag on triangles to place Kumiko inserts, or pick a Starter Preset from the toolbar.',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              )
            else
              for (final grp in ctrl.calc.insertGroups.take(10))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: grp.color,
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: Colors.white24),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${grp.makerWorldLabel} ${grp.patternName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      Text(
                        '${grp.fullCount}F${grp.halfCount > 0 ? '+${grp.halfCount}H' : ''}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFD99B5E),
                        ),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => ctrl.setWorkflowStep(AppWorkflowStep.export3mf),
              icon: const Icon(Icons.download),
              label: const Text('Export 3MF Plates →'),
            ),
          ],
        ),
      ),
    );

    final workspacePane = Column(
      children: [
        // Studio Toolbar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: const BoxDecoration(
            color: Color(0xFF231F1D),
            border: Border(bottom: BorderSide(color: Color(0xFF332D29))),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                SegmentedButton<DesignerToolMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: DesignerToolMode.paint,
                      tooltip: 'Paint Pattern (Click & Drag • Double-click to clear)',
                      label: Icon(Icons.brush, size: 18),
                    ),
                    ButtonSegment(
                      value: DesignerToolMode.select,
                      tooltip: 'Select Triangles',
                      label: Icon(Icons.select_all, size: 18),
                    ),
                    ButtonSegment(
                      value: DesignerToolMode.bgPaint,
                      tooltip: 'Paint Background Triangle Color',
                      label: Icon(Icons.format_color_fill, size: 18),
                    ),
                    ButtonSegment(
                      value: DesignerToolMode.eyedropper,
                      tooltip: 'Pick Pattern & Color',
                      label: Icon(Icons.colorize, size: 18),
                    ),
                  ],
                  selected: {ctrl.toolMode},
                  onSelectionChanged: (s) => ctrl.setToolMode(s.first),
                ),
                const SizedBox(width: 10),
                DropdownButton<SymmetryMode>(
                  value: ctrl.symmetryMode,
                  underline: const SizedBox.shrink(),
                  isDense: true,
                  items: [
                    for (final m in SymmetryMode.values)
                      DropdownMenuItem(
                        value: m,
                        child: Text(
                          'Sym: ${m.label}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: (m) {
                    if (m != null) ctrl.setSymmetryMode(m);
                  },
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Rotate 120°',
                  icon: const Icon(Icons.rotate_right, size: 20),
                  onPressed: ctrl.rotateSelection120,
                ),
                IconButton(
                  tooltip: 'Mirror Pattern',
                  icon: const Icon(Icons.flip, size: 20),
                  onPressed: ctrl.mirrorSelection,
                ),
                IconButton(
                  tooltip: 'Auto-Flower (6-fold radial orientation)',
                  icon: const Icon(Icons.local_florist, size: 20),
                  onPressed: ctrl.autoFlowerSelection,
                ),
                IconButton(
                  tooltip: 'Fill Empty Triangles with Active Pattern',
                  icon: const Icon(Icons.grid_on, size: 20),
                  onPressed: ctrl.fillEmptyCellsWithActive,
                ),
                if (ctrl.selectedCells.isNotEmpty) ...[
                  IconButton(
                    tooltip: 'Select Same Pattern',
                    icon: const Icon(Icons.filter_none, size: 19),
                    onPressed: ctrl.selectSameAsSelection,
                  ),
                  IconButton(
                    tooltip: 'Clear Selection',
                    icon: const Icon(Icons.deselect, size: 19),
                    onPressed: ctrl.clearSelection,
                  ),
                ],
                const VerticalDivider(width: 16),
                IconButton(
                  tooltip: 'Undo',
                  icon: const Icon(Icons.undo, size: 20),
                  onPressed: ctrl.canUndo ? ctrl.undo : null,
                ),
                IconButton(
                  tooltip: 'Redo',
                  icon: const Icon(Icons.redo, size: 20),
                  onPressed: ctrl.canRedo ? ctrl.redo : null,
                ),
                const VerticalDivider(width: 16),
                IconButton(
                  tooltip: 'Toggle LED Backlight Preview',
                  icon: Icon(
                    Icons.wb_incandescent,
                    size: 20,
                    color: ctrl.backlightPreview
                        ? const Color(0xFFFFD166)
                        : Colors.white60,
                  ),
                  onPressed: ctrl.toggleBacklightPreview,
                ),
                IconButton(
                  tooltip: 'Toggle Subpanel Tiling Overlay',
                  icon: Icon(
                    Icons.dashboard_outlined,
                    size: 20,
                    color: ctrl.showSubpanelOverlay
                        ? const Color(0xFF4DB6AC)
                        : Colors.white60,
                  ),
                  onPressed: ctrl.toggleSubpanelOverlay,
                ),
                PopupMenuButton<String>(
                  tooltip: 'Presets & Actions',
                  icon: const Icon(Icons.auto_fix_high, size: 20),
                  onSelected: (val) {
                    if (val == 'clear') {
                      ctrl.clearAllInserts();
                    } else if (val == 'select_all') {
                      ctrl.selectAllCells();
                    } else {
                      ctrl.applyDesignPreset(val);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'classic_asanoha',
                      child: Text('Preset: Classic Asa-no-ha'),
                    ),
                    PopupMenuItem(
                      value: 'japanese_sunset',
                      child: Text('Preset: Sakura Sunset Medallion'),
                    ),
                    PopupMenuItem(
                      value: 'diagonal_wave',
                      child: Text('Preset: Multi-Pattern Diagonal Wave'),
                    ),
                    PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'select_all',
                      child: Text('Select All Triangles'),
                    ),
                    PopupMenuItem(
                      value: 'clear',
                      child: Text('Clear All Inserts'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        // Interactive Zoomable Panel Canvas
        Expanded(
          child: Container(
            color: const Color(0xFF141211),
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    transformationController: _zoomCtrl,
                    minScale: 0.5,
                    maxScale: 5.0,
                    panEnabled: ctrl.toolMode == DesignerToolMode.eyedropper,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: KumikoPanelCanvas(
                        grid: ctrl.grid,
                        calc: ctrl.calc,
                        cells: ctrl.project.cells,
                        selectedCells: ctrl.selectedCells,
                        backlightPreview: ctrl.backlightPreview,
                        showSubpanelOverlay: ctrl.showSubpanelOverlay,
                        showCornerHoverGuide:
                            ctrl.toolMode == DesignerToolMode.paint,
                        previewPatternId: ctrl.activePatternId,
                        previewColor: ctrl.activeColor,
                        previewMirrored: ctrl.activeMirrored,
                        previewMirrorX:
                            ctrl.symmetryMode == SymmetryMode.horizontal ||
                                ctrl.symmetryMode == SymmetryMode.fourWay,
                        previewMirrorY:
                            ctrl.symmetryMode == SymmetryMode.vertical ||
                                ctrl.symmetryMode == SymmetryMode.fourWay,
                        onCellInteract: (
                          cell, {
                          required clickMm,
                          required isDragContinuation,
                          dragSelectTargetState,
                        }) {
                          ctrl.interactWithCell(
                            cell,
                            clickMm: clickMm,
                            isDragContinuation: isDragContinuation,
                            dragSelectTargetState: dragSelectTargetState,
                          );
                        },
                        onCellSecondaryTap: ctrl.rotateCellAt,
                        onCellDoubleTap: ctrl.clearCellShapeAt,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 12,
                  right: 12,
                  child: Card(
                    color: const Color(0xFF231F1D).withValues(alpha: 0.9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Zoom Out',
                          icon: const Icon(Icons.zoom_out, size: 18),
                          onPressed: () {
                            final m = _zoomCtrl.value.clone()..scaleByDouble(0.85, 0.85, 1, 1);
                            _zoomCtrl.value = m;
                          },
                        ),
                        IconButton(
                          tooltip: 'Reset View',
                          icon: const Icon(Icons.fit_screen, size: 18),
                          onPressed: () =>
                              _zoomCtrl.value = Matrix4.identity(),
                        ),
                        IconButton(
                          tooltip: 'Zoom In',
                          icon: const Icon(Icons.zoom_in, size: 18),
                          onPressed: () {
                            final m = _zoomCtrl.value.clone()..scaleByDouble(1.18, 1.18, 1, 1);
                            _zoomCtrl.value = m;
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 245, child: patternLibraryPane),
          const VerticalDivider(width: 1),
          Expanded(child: workspacePane),
          const VerticalDivider(width: 1),
          SizedBox(width: 255, child: colorInspectorPane),
        ],
      );
    }

    // Compact layout for narrower screens
    return Column(
      children: [
        Expanded(flex: 3, child: workspacePane),
        const Divider(height: 1),
        Expanded(
          flex: 2,
          child: DefaultTabController(
            length: 2,
            child: Column(
              children: [
                const TabBar(
                  tabs: [
                    Tab(text: 'Patterns (#1–#40)'),
                    Tab(text: 'Colors & BOM'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [patternLibraryPane, colorInspectorPane],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _swatchTile({
    required Color color,
    required String tooltip,
    required bool selected,
    required VoidCallback onTap,
    double size = 28,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected ? const Color(0xFFFFC107) : Colors.white24,
              width: selected ? 2.5 : 1,
            ),
          ),
        ),
      ),
    );
  }
}
