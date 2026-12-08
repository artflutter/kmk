import 'package:flutter/material.dart';
import '../data/kumiko_palette.dart';
import '../models/kumiko_project.dart';
import '../state/kumiko_controller.dart';
import '../widgets/custom_color_button.dart';
import '../widgets/kumiko_panel_canvas.dart';

class SetupScreen extends StatefulWidget {
  final KumikoController controller;
  const SetupScreen({super.key, required this.controller});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  late TextEditingController _targetWCtrl;
  late TextEditingController _targetHCtrl;
  bool _showAdvanced = false;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.config;
    _targetWCtrl = TextEditingController(
      text: (cfg.targetWidthMm ?? cfg.totalWidthMm).round().toString(),
    );
    _targetHCtrl = TextEditingController(
      text: (cfg.targetHeightMm ?? cfg.totalHeightMm).round().toString(),
    );
  }

  @override
  void dispose() {
    _targetWCtrl.dispose();
    _targetHCtrl.dispose();
    super.dispose();
  }

  void _applyTargetDims() {
    final cfg = widget.controller.config;
    final tw = double.tryParse(_targetWCtrl.text) ?? cfg.totalWidthMm;
    final th = double.tryParse(_targetHCtrl.text) ?? cfg.totalHeightMm;
    final fitted = PanelConfig.fitTrianglesForDimensions(
      targetWidthMm: tw.clamp(120, 3000),
      targetHeightMm: th.clamp(120, 3000),
      pitchMm: cfg.pitchMm,
      gridThicknessMm: cfg.gridThicknessMm,
      borderThicknessMm: cfg.borderThicknessMm,
    );
    widget.controller.updateConfig(
      cfg.copyWith(
        sizeInputMode: SizeInputMode.dimensions,
        widthTriangles: fitted.widthTriangles,
        heightTriangles: fitted.heightTriangles,
        targetWidthMm: tw.clamp(120, 3000),
        targetHeightMm: th.clamp(120, 3000),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final cfg = ctrl.config;
    final calc = ctrl.calc;
    final wide = MediaQuery.of(context).size.width >= 980;

    final controlsPane = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionHeader(
            '1. Rectangular Panel Dimensions',
            'Choose by triangle count or target wall size — all subpanels, borders, hangers & BG triangles calculate automatically.',
          ),
          const SizedBox(height: 12),
          SegmentedButton<SizeInputMode>(
            segments: const [
              ButtonSegment(
                value: SizeInputMode.triangles,
                label: Text('By Triangles'),
                icon: Icon(Icons.change_history, size: 18),
              ),
              ButtonSegment(
                value: SizeInputMode.dimensions,
                label: Text('By Size (mm)'),
                icon: Icon(Icons.straighten, size: 18),
              ),
            ],
            selected: {cfg.sizeInputMode},
            onSelectionChanged: (s) {
              final mode = s.first;
              if (mode == SizeInputMode.dimensions) {
                _targetWCtrl.text = cfg.totalWidthMm.round().toString();
                _targetHCtrl.text = cfg.totalHeightMm.round().toString();
                _applyTargetDims();
              } else {
                ctrl.updateConfig(cfg.copyWith(sizeInputMode: mode));
              }
            },
          ),
          const SizedBox(height: 16),
          if (cfg.sizeInputMode == SizeInputMode.triangles) ...[
            _sliderRow(
              label: 'Width Triangles (W)',
              value: cfg.widthTriangles.toDouble(),
              min: 2,
              max: 32,
              divisions: 30,
              display:
                  '${cfg.widthTriangles} cols (${cfg.totalWidthMm.toStringAsFixed(1)} mm)',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(widthTriangles: v.round())),
            ),
            const SizedBox(height: 8),
            _sliderRow(
              label: 'Height Triangles (H)',
              value: cfg.heightTriangles.toDouble(),
              min: 2,
              max: 32,
              divisions: 30,
              display:
                  '${cfg.heightTriangles} rows (${cfg.totalHeightMm.toStringAsFixed(1)} mm)',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(heightTriangles: v.round())),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _quickSizeChip('Compact (8×6)', 8, 6),
                _quickSizeChip('Square (8×8)', 8, 8),
                _quickSizeChip('Doc Example (12×14)', 12, 14),
                _quickSizeChip('Manual Hero (16×14)', 16, 14),
                _quickSizeChip('Patreon V2 (18×24)', 18, 24),
              ],
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _targetWCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Target Width (mm)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _applyTargetDims(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _targetHCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Target Height (mm)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _applyTargetDims(),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.tonal(
                  onPressed: _applyTargetDims,
                  child: const Text('Fit'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Make Exact Dimensions'),
              subtitle: const Text(
                'Expand outer border thickness to hit exact mm target',
                style: TextStyle(fontSize: 12),
              ),
              value: cfg.makeExactDimensions,
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(makeExactDimensions: v)),
            ),
          ],

          const Divider(height: 32),
          _sectionHeader(
            '2. 3D Printer Bed Size',
            'Automatically splits the frame into printable subpanels & arranges all plates with safe edge margins.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final preset in PrinterBedPreset.values)
                ChoiceChip(
                  selected: cfg.bedPreset == preset,
                  label: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        preset.label,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        preset.subtitle,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                  onSelected: (_) =>
                      ctrl.updateConfig(cfg.copyWith(bedPreset: preset)),
                ),
            ],
          ),
          if (cfg.bedPreset == PrinterBedPreset.custom) ...[
            const SizedBox(height: 12),
            _sliderRow(
              label: 'Custom Bed Edge (mm)',
              value: cfg.customBedSizeMm,
              min: 150,
              max: 420,
              divisions: 27,
              display: '${cfg.customBedSizeMm.round()} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(customBedSizeMm: v)),
            ),
          ],

          const Divider(height: 32),
          _sectionHeader(
            '3. Frame & Base Colors',
            'Bambu PLA Matte presets from the Kumiko catalog.',
          ),
          const SizedBox(height: 10),
          _colorRow(
            'Grid Frame',
            cfg.frameColor,
            (c) => ctrl.updateConfig(cfg.copyWith(frameColor: c)),
          ),
          const SizedBox(height: 8),
          _colorRow(
            'Outer Border',
            cfg.borderColor,
            (c) => ctrl.updateConfig(cfg.copyWith(borderColor: c)),
          ),
          const SizedBox(height: 8),
          _colorRow(
            'Default BG Triangles',
            cfg.defaultBgColor,
            (c) => ctrl.updateConfig(cfg.copyWith(defaultBgColor: c)),
          ),

          const SizedBox(height: 16),
          InkWell(
            onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(
                    _showAdvanced
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right,
                    size: 20,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Advanced Geometry Parameters (Pitch, Depth, Clearance)',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_showAdvanced) ...[
            const SizedBox(height: 8),
            _sliderRow(
              label: 'Grid Pitch',
              value: cfg.pitchMm,
              min: 30,
              max: 70,
              divisions: 40,
              display: '${cfg.pitchMm.toStringAsFixed(0)} mm (default 50)',
              onChanged: (v) => ctrl.updateConfig(cfg.copyWith(pitchMm: v)),
            ),
            _sliderRow(
              label: 'Grid Thickness (Mitsuke)',
              value: cfg.gridThicknessMm,
              min: 2.0,
              max: 6.0,
              divisions: 16,
              display: '${cfg.gridThicknessMm.toStringAsFixed(2)} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(gridThicknessMm: v)),
            ),
            _sliderRow(
              label: 'Border Thickness',
              value: cfg.borderThicknessMm,
              min: 6.0,
              max: 24.0,
              divisions: 18,
              display: '${cfg.borderThicknessMm.toStringAsFixed(0)} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(borderThicknessMm: v)),
            ),
            _sliderRow(
              label: 'Frame Depth',
              value: cfg.frameDepthMm,
              min: 8.0,
              max: 24.0,
              divisions: 16,
              display: '${cfg.frameDepthMm.toStringAsFixed(0)} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(frameDepthMm: v)),
            ),
            _sliderRow(
              label: 'Background Standoff Depth (LEDs)',
              value: cfg.backgroundDepthMm,
              min: 8.0,
              max: 24.0,
              divisions: 16,
              display: '${cfg.backgroundDepthMm.toStringAsFixed(0)} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(backgroundDepthMm: v)),
            ),
            _sliderRow(
              label: 'Insert Press-Fit Clearance',
              value: cfg.insertClearanceMm,
              min: 0.1,
              max: 0.5,
              divisions: 8,
              display: '${cfg.insertClearanceMm.toStringAsFixed(2)} mm',
              onChanged: (v) =>
                  ctrl.updateConfig(cfg.copyWith(insertClearanceMm: v)),
            ),
          ],
        ],
      ),
    );

    final previewPane = Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Live Reference Panel Preview (Subpanel Overlay ON!)
          Expanded(
            flex: 3,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF141211),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF332D29)),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: KumikoPanelCanvas(
                        grid: ctrl.grid,
                        calc: calc,
                        cells: ctrl.project.cells,
                        showSubpanelOverlay: true,
                        interactive: false,
                      ),
                    ),
                  ),
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Text(
                        '${cfg.totalWidthMm.toStringAsFixed(1)} × ${cfg.totalHeightMm.toStringAsFixed(1)} × ${cfg.totalDepthMm.toStringAsFixed(0)} mm  '
                        '(${(cfg.totalWidthMm / 25.4).toStringAsFixed(1)}" × ${(cfg.totalHeightMm / 25.4).toStringAsFixed(1)}")',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFEBD9C8),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 12,
                    right: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Subpanel Grid: ${calc.nCols} cols × ${calc.nRows} rows (max ${calc.maxSubpanelCols}×${calc.maxSubpanelRows} per bed)',
                        style: const TextStyle(fontSize: 11, color: Colors.white70),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          // Automatic Calculations Card (Replaces the entire manual Google Doc math!)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF211E1C),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF332D29)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.auto_awesome, size: 18, color: Color(0xFFD99B5E)),
                    SizedBox(width: 8),
                    Text(
                      'Auto-Calculated Specifications',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    _statPill(
                      'BG Triangles',
                      '${cfg.fullTriangleCount} Full + ${cfg.halfTriangleCount} Half',
                    ),
                    _statPill(
                      'MakerWorld Profile',
                      '${calc.makerWorldPlan.profile.id == "small_180" ? "180×180" : "256×256"} (${calc.makerWorldPlan.totalFramePlatesToPrint} frame plates)',
                    ),
                    _statPill(
                      'Subpanels',
                      '${calc.nCols}×${calc.nRows} (BR C${calc.lastColWidth}×R${calc.lastRowHeight})',
                    ),
                    _statPill(
                      'Wall Hanger',
                      '${calc.wallHangerVariant} (Auto)',
                    ),
                    _statPill(
                      'LED Perimeter',
                      '${cfg.perimeterMeters.toStringAsFixed(2)} m',
                    ),
                    _statPill(
                      'Est. Filament',
                      '~${calc.totalEstimatedGrams.round()} g',
                    ),
                  ],
                ),
                if (!calc.makerWorldPlan.isSupportedByProfile ||
                    calc.hasUnsupportedBrCorner ||
                    calc.needsSuperGlueForSize ||
                    calc.needsLongLedStrip) ...[
                  const SizedBox(height: 10),
                  if (!calc.makerWorldPlan.isSupportedByProfile)
                    _warningLine(
                      calc.makerWorldPlan.unsupportedReason ??
                          'Panel size is below the official MakerWorld profile minimum.',
                    ),
                  if (calc.hasUnsupportedBrCorner)
                    _warningLine(
                      'BR corner is 1 triangle wide/tall — add a drop of super glue during assembly (Step 1.1).',
                    ),
                  if (calc.needsSuperGlueForSize)
                    _warningLine(
                      'Panel is wider than 3 ft (${(cfg.totalWidthMm / 304.8).toStringAsFixed(1)} ft) — super glue subpanel rows for rigidity.',
                    ),
                  if (calc.needsLongLedStrip)
                    _warningLine(
                      'Perimeter exceeds 5 m — daisy-chain LED strips if backlighting.',
                    ),
                ],
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton.icon(
                    onPressed: () =>
                        ctrl.setWorkflowStep(AppWorkflowStep.design),
                    icon: const Icon(Icons.brush),
                    label: const Text(
                      'Design Your Kumiko Pattern →',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 440, child: controlsPane),
          const VerticalDivider(width: 1),
          Expanded(child: previewPane),
        ],
      );
    }

    return SingleChildScrollView(
      child: Column(
        children: [
          SizedBox(height: 460, child: previewPane),
          controlsPane,
        ],
      ),
    );
  }

  Widget _quickSizeChip(String label, int w, int h) {
    final cfg = widget.controller.config;
    final active = cfg.widthTriangles == w && cfg.heightTriangles == h;
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      backgroundColor: active ? const Color(0xFF4A382B) : null,
      onPressed: () => widget.controller.updateConfig(
        cfg.copyWith(widthTriangles: w, heightTriangles: h),
      ),
    );
  }

  Widget _sectionHeader(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 12,
            color: Colors.white.withValues(alpha: 0.65),
          ),
        ),
      ],
    );
  }

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String display,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                display,
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFD99B5E),
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _colorRow(String label, Color selected, ValueChanged<Color> onPick) {
    return Row(
      children: [
        SizedBox(
          width: 130,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        CustomColorButton(
          color: selected,
          onChanged: onPick,
          label: label,
          compact: true,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final preset in kBambuMattePresets.take(9))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Tooltip(
                      message: '${preset.name} (${preset.hex})',
                      child: InkWell(
                        onTap: () => onPick(preset.color),
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: preset.color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: selected == preset.color
                                  ? const Color(0xFFFFC107)
                                  : Colors.white24,
                              width: selected == preset.color ? 2.5 : 1,
                            ),
                          ),
                        ),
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

  Widget _statPill(String title, String val) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF2B2623),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 10,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
          Text(
            val,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _warningLine(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded,
              size: 16, color: Color(0xFFFFB74D)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12, color: Color(0xFFFFD599)),
            ),
          ),
        ],
      ),
    );
  }
}
